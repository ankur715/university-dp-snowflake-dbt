"""Mutate the Neon legacy source the way a day of real activity would.

Gives incremental loads and SCD2 something to capture:
  * major changes                 (students.program_id   -> SCD2 in dim_student)
  * type-1 profile edits          (preferred_name / email -> overwrite, no new version)
  * department transfers          (employees + job_history -> SCD2 in dim_employee, Phase 4)
  * current-term adds / drops / re-enrolments / double-posted duplicates
  * grade corrections on past terms
  * new payments and drop reversals
  * admissions funnel progress for the upcoming term
  * LATE-ARRIVING rows: inserted now but stamped updated_at = now - 1..3 days, which a naive
    `updated_at > last_watermark` extractor would miss (see ingestion lookback window)

Usage:
    python -m data_generator.daily_changes              # apply in one transaction
    python -m data_generator.daily_changes --dry-run    # run everything, then roll back
"""
from __future__ import annotations

import argparse
import logging
import random
from datetime import date, datetime, timedelta, timezone
from typing import Any

from data_generator.common import (
    PAYMENT_METHODS, STATUS_SPELLINGS, load_env, messy_case, money,
    pg_connect, pick_spelling, setup_logging,
)

log = logging.getLogger("daily_changes")


def next_id(cur: Any, table: str, col: str) -> int:
    cur.execute(f"select coalesce(max({col}), 0) + 1 from {table}")
    return int(cur.fetchone()[0])


def current_term(cur: Any, today: date) -> tuple[str, date] | None:
    cur.execute(
        """
        select term_id, start_date from legacy_sis.terms
        where %s between start_date - 30 and end_date
          and exists (select 1 from legacy_sis.sections s where s.term_id = terms.term_id)
        order by start_date desc limit 1
        """,
        (today,),
    )
    row = cur.fetchone()
    return (row[0], row[1]) if row else None


def change_majors(cur: Any, rng: random.Random, n: int) -> int:
    cur.execute("select program_id, upper(trim(degree_level)) from legacy_sis.programs")
    by_level: dict[str, list[int]] = {}
    for pid, lvl in cur.fetchall():
        by_level.setdefault("GRAD" if lvl in ("MS", "MBA") else "UG", []).append(pid)
    cur.execute(
        """
        select s.student_id, s.program_id, upper(trim(p.degree_level))
        from legacy_sis.students s join legacy_sis.programs p using (program_id)
        where upper(trim(s.student_status)) = 'ACTIVE'
        order by random() limit %s
        """,
        (n,),
    )
    changed = 0
    for student_id, old_pid, lvl in cur.fetchall():
        pool = [p for p in by_level["GRAD" if lvl in ("MS", "MBA") else "UG"] if p != old_pid]
        cur.execute(
            "update legacy_sis.students set program_id = %s, updated_at = now() "
            "where student_id = %s",
            (rng.choice(pool), student_id),
        )
        changed += 1
    return changed


def type1_edits(cur: Any, rng: random.Random, n: int) -> int:
    cur.execute("select student_id, first_name from legacy_sis.students order by random() limit %s",
                (n,))
    rows = cur.fetchall()
    for student_id, first in rows:
        if rng.random() < 0.5:
            cur.execute("update legacy_sis.students set preferred_name = %s, updated_at = now() "
                        "where student_id = %s",
                        (rng.choice(["Alex", "Sam", "Jo", "Max", "Kit", (first or "").strip()]),
                         student_id))
        else:
            cur.execute("update legacy_sis.students set email = lower(email), updated_at = now() "
                        "where student_id = %s", (student_id,))
    return len(rows)


def transfer_employees(cur: Any, rng: random.Random, n: int, today: date) -> int:
    cur.execute("select department_id from legacy_hr.departments where department_id >= 100")
    depts = [r[0] for r in cur.fetchall()]
    cur.execute(
        """
        select employee_id, department_id, position_id from legacy_hr.employees
        where termination_date is null order by random() limit %s
        """,
        (n,),
    )
    rows = cur.fetchall()
    hist_id = next_id(cur, "legacy_hr.job_history", "job_history_id")
    for emp_id, old_dept, pos in rows:
        new_dept = rng.choice([d for d in depts if d != old_dept])
        cur.execute("update legacy_hr.employees set department_id = %s, updated_at = now() "
                    "where employee_id = %s", (new_dept, emp_id))
        cur.execute(
            "update legacy_hr.job_history set end_date = %s, updated_at = now() "
            "where employee_id = %s and end_date is null",
            (today - timedelta(days=1), emp_id),
        )
        cur.execute(
            "insert into legacy_hr.job_history values (%s, %s, %s, %s, %s, null, %s, now())",
            (hist_id, emp_id, new_dept, pos, today, rng.choice(["TRANSFER", "REORG"])),
        )
        hist_id += 1
    return len(rows)


def enrollment_activity(cur: Any, rng: random.Random, term_id: str, today: date,
                        n_add: int, n_drop: int, n_late: int) -> dict[str, int]:
    stats = {"adds": 0, "drops": 0, "reenrolls": 0, "duplicates": 0, "late_arriving": 0}
    eid = next_id(cur, "legacy_sis.enrollments", "enrollment_id")
    cur.execute(
        """
        select st.student_id, sec.section_id, c.credit_hours
        from (select student_id from legacy_sis.students
              where upper(trim(student_status)) = 'ACTIVE' order by random() limit %s) st
        cross join lateral (
            select section_id, course_id from legacy_sis.sections
            where term_id = %s order by random() limit 1) sec
        join legacy_sis.courses c on c.course_id = sec.course_id
        where not exists (select 1 from legacy_sis.enrollments e
                          where e.student_id = st.student_id and e.section_id = sec.section_id)
        """,
        (n_add + n_late, term_id),
    )
    candidates = cur.fetchall()
    for i, (student_id, section_id, credits) in enumerate(candidates):
        late = i >= n_add
        updated_at = (datetime.now(timezone.utc) - timedelta(days=rng.randint(1, 3),
                                                             hours=rng.randint(0, 12))
                      if late else datetime.now(timezone.utc))
        row = (eid, student_id, section_id, term_id,
               pick_spelling("ENROLLED", STATUS_SPELLINGS, rng), today, today, credits, updated_at)
        cur.execute("insert into legacy_sis.enrollments values (%s,%s,%s,%s,%s,%s,%s,%s,%s)", row)
        stats["late_arriving" if late else "adds"] += 1
        if not late and rng.random() < 0.05:  # legacy double-post
            cur.execute("insert into legacy_sis.enrollments values (%s,%s,%s,%s,%s,%s,%s,%s,%s)",
                        row)
            stats["duplicates"] += 1
        eid += 1

    cur.execute(
        """
        select enrollment_id, student_id, section_id, credits_attempted
        from legacy_sis.enrollments
        where term_id = %s and upper(trim(enroll_status)) in ('ENROLLED', 'ENR')
        order by random() limit %s
        """,
        (term_id, n_drop),
    )
    for enrollment_id, student_id, section_id, credits in cur.fetchall():
        cur.execute(
            "update legacy_sis.enrollments set enroll_status = %s, status_date = %s, "
            "updated_at = now() where enrollment_id = %s",
            (pick_spelling("DROPPED", STATUS_SPELLINGS, rng), today, enrollment_id),
        )
        stats["drops"] += 1
        if rng.random() < 0.15:  # changes their mind: new enrollment_id, same section
            cur.execute("insert into legacy_sis.enrollments values "
                        "(%s,%s,%s,%s,%s,%s,%s,%s,now())",
                        (eid, student_id, section_id, term_id, "ENROLLED", today, today, credits))
            eid += 1
            stats["reenrolls"] += 1
    return stats


def grade_corrections(cur: Any, rng: random.Random, n: int) -> int:
    cur.execute(
        "select enrollment_id from legacy_sis.grades where upper(trim(grade_letter)) in "
        "('B', 'B-', 'C+', 'I') order by random() limit %s", (n,))
    rows = cur.fetchall()
    for (enrollment_id,) in rows:
        letter, pts = rng.choice([("B+", 3.3), ("A-", 3.7), ("B", 3.0)])
        cur.execute("update legacy_sis.grades set grade_letter = %s, grade_points = %s, "
                    "updated_at = now() where enrollment_id = %s", (letter, pts, enrollment_id))
    return len(rows)


def payments(cur: Any, rng: random.Random, term_id: str, today: date, n: int, n_late: int) -> int:
    pay_id = next_id(cur, "legacy_fin.tuition_payments", "payment_id")
    cur.execute(
        """
        select student_id, sum(amount) from legacy_fin.tuition_charges
        where term_id = %s group by student_id order by random() limit %s
        """,
        (term_id, n + n_late),
    )
    rows = cur.fetchall()
    for i, (student_id, owed) in enumerate(rows):
        late = i >= n
        ts = datetime.now(timezone.utc) - timedelta(days=rng.randint(1, 3)) if late else \
            datetime.now(timezone.utc)
        amt = money(float(owed) * rng.uniform(0.05, 0.25))
        cur.execute("insert into legacy_fin.tuition_payments values (%s,%s,%s,%s,%s,%s,%s)",
                    (pay_id, student_id, term_id, amt, rng.choice(PAYMENT_METHODS),
                     ts.date(), ts))
        pay_id += 1
    return len(rows)


def admissions(cur: Any, rng: random.Random, today: date, n_new: int) -> dict[str, int]:
    cur.execute("select term_id from legacy_sis.terms where start_date > %s "
                "order by start_date limit 1", (today,))
    row = cur.fetchone()
    if not row:
        return {}
    term_id = row[0]
    out = {}
    cur.execute(
        """
        with picked as (
            select application_id from legacy_sis.applications
            where term_id = %s and upper(trim(application_status)) = 'APPLIED'
            order by random() limit 25)
        update legacy_sis.applications a
        set application_status = case when random() < 0.7 then 'ADMITTED' else 'DENIED' end,
            admit_date = %s, updated_at = now()
        from picked where a.application_id = picked.application_id
        """,
        (term_id, today),
    )
    out["decisions"] = cur.rowcount
    # DENIED rows got admit_date too; clear it
    cur.execute("update legacy_sis.applications set admit_date = null "
                "where application_status = 'DENIED' and admit_date = %s", (today,))
    cur.execute(
        """
        with picked as (
            select application_id from legacy_sis.applications
            where term_id = %s and upper(trim(application_status)) = 'ADMITTED'
              and admit_date < %s
            order by random() limit 10)
        update legacy_sis.applications a
        set application_status = 'DEPOSITED', deposit_date = %s, updated_at = now()
        from picked where a.application_id = picked.application_id
        """,
        (term_id, today, today),
    )
    out["deposits"] = cur.rowcount
    app_id = next_id(cur, "legacy_sis.applications", "application_id")
    cur.execute("select program_id from legacy_sis.programs")
    programs = [r[0] for r in cur.fetchall()]
    for _ in range(n_new):
        first = rng.choice(["Ava", "Liam", "Noah", "Mia", "Zoe", "Eli", "Ivy", "Leo"])
        last = rng.choice(["Rivera", "Chen", "Okafor", "Smith", "Novak", "Haddad", "Kim"])
        cur.execute(
            "insert into legacy_sis.applications values "
            "(%s,%s,%s,%s,%s,%s,%s,null,null,null,%s,now())",
            (app_id, f"{first}.{last}{app_id % 1000}@example.com".lower(),
             messy_case(first, rng), messy_case(last, rng), rng.choice(programs), term_id, today,
             "APPLIED"),
        )
        app_id += 1
    out["new_applications"] = n_new
    return out


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--dry-run", action="store_true", help="apply, report, then roll back")
    p.add_argument("--seed", type=int, default=None)
    p.add_argument("--scale", type=float, default=1.0, help="multiply all change volumes")
    args = p.parse_args()

    rng = random.Random(args.seed)
    s = args.scale
    today = datetime.now(timezone.utc).date()  # UTC business date, same clock as Snowflake
    with pg_connect() as conn, conn.cursor() as cur:
        stats: dict[str, Any] = {
            "major_changes": change_majors(cur, rng, int(20 * s)),
            "type1_edits": type1_edits(cur, rng, int(15 * s)),
            "employee_transfers": transfer_employees(cur, rng, int(3 * s), today),
            "grade_corrections": grade_corrections(cur, rng, int(5 * s)),
        }
        term = current_term(cur, today)
        if term:
            stats.update(enrollment_activity(cur, rng, term[0], today, int(40 * s), int(25 * s),
                                             int(8 * s)))
            stats["payments"] = payments(cur, rng, term[0], today, int(60 * s), int(5 * s))
        else:
            log.info("no term in session today; skipping enrollment and payment activity")
        stats.update(admissions(cur, rng, today, int(12 * s)))
        if args.dry_run:
            conn.rollback()
            log.info("DRY RUN - rolled back: %s", stats)
        else:
            conn.commit()
            log.info("committed: %s", stats)


if __name__ == "__main__":
    main()
