"""Initial load of the Northfield University legacy source into Neon Postgres.

Builds HR, SIS and Finance data (≈2k students, 3 enrollment terms) with deliberate legacy mess:
nulls, duplicates, inconsistent casing, free-text dates, orphan keys. Deterministic for a seed.

Usage:
    python -m data_generator.generate --dry-run            # write CSVs to data_generator/out/
    python -m data_generator.generate --reset              # drop + recreate schemas in Neon, load

`--reset` is destructive (drops legacy_sis / legacy_hr / legacy_fin). It is required to load,
so a second accidental run can't double-insert.
"""
from __future__ import annotations

import argparse
import logging
import random
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from faker import Faker

from data_generator.common import (
    DDL_PATH, DEPARTMENTS, ENROLLMENT_TERMS, GRADE_SCALE, GRADE_WEIGHTS, MODALITY_SPELLINGS,
    PAYMENT_METHODS, POSITIONS, SCHOOLS, STAFF_EMAIL_DOMAIN, STATUS_SPELLINGS,
    STUDENT_EMAIL_DOMAIN, TERM_BY_ID, TERMS, TableRows, copy_rows, load_env, messy_birth_dt,
    messy_case, money, pg_connect, pick_spelling, setup_logging, ts_on, write_csv,
)

log = logging.getLogger("generate")

COURSE_TEMPLATES = [
    ("Introduction to {x}", 101, "LOWER", 3.0),
    ("Foundations of {x}", 120, "LOWER", 3.0),
    ("{x} Laboratory", 151, "LOWER", 1.0),
    ("{x} Methods", 210, "LOWER", 3.0),
    ("Applied {x}", 250, "LOWER", 4.0),
    ("Intermediate {x}", 301, "UPPER", 3.0),
    ("Topics in {x}", 340, "UPPER", 3.0),
    ("Advanced {x}", 410, "UPPER", 3.0),
    ("Capstone in {x}", 490, "UPPER", 3.0),
    ("Graduate Seminar in {x}", 510, "GRAD", 3.0),
    ("Research Methods in {x}", 560, "GRAD", 3.0),
]
RATE_PER_CREDIT = {"IN_STATE": 425.0, "OUT_OF_STATE": 1050.0, "INTERNATIONAL": 1150.0}
GRAD_RATE_PER_CREDIT = 1300.0


class Generator:
    def __init__(self, n_students: int, seed: int) -> None:
        self.rng = random.Random(seed)
        self.fake = Faker("en_US")
        self.fake.seed_instance(seed)
        self.n_students = n_students
        self.now = datetime.now(timezone.utc)
        self.today = self.now.date()
        self.t: TableRows = {}

    # -- helpers -------------------------------------------------------------------------------
    def ts(self, d: date) -> datetime:
        return ts_on(min(d, self.today), self.rng, self.now)

    def add(self, table: str, cols: list[str], rows: list[tuple[Any, ...]]) -> None:
        self.t[table] = (cols, rows)

    # -- HR ------------------------------------------------------------------------------------
    def build_hr(self) -> None:
        rng = self.rng
        base_ts = self.ts(date(2024, 6, 1))
        dept_rows: list[tuple[Any, ...]] = []
        self.dept_id: dict[str, int] = {}
        # University root (1), school offices (2..), then departments (100..)
        dept_rows.append((1, "NU", "Northfield University", None, None, None, "N", base_ts))
        school_ids: dict[str, int] = {}
        for i, (code, name) in enumerate(SCHOOLS.items(), start=2):
            school_ids[code] = i
            dept_rows.append((i, code, f"{name} - Dean's Office", code, name, 1,
                              "Y" if code != "ADM" else "N", base_ts))
        for i, d in enumerate(DEPARTMENTS, start=100):
            self.dept_id[d.code] = i
            dept_rows.append((i, d.code, messy_case(d.name, rng, 0.05), d.school_code,
                              d.school_name, school_ids[d.school_code],
                              "Y" if d.is_academic else "N", base_ts))
        self.add("legacy_hr.departments",
                 ["department_id", "department_code", "department_name", "school_code",
                  "school_name", "parent_department_id", "is_academic", "updated_at"], dept_rows)

        self.position_id: dict[str, int] = {}
        pos_rows = []
        for i, (code, title, family, fac) in enumerate(POSITIONS, start=1):
            self.position_id[code] = i
            pos_rows.append((i, code, title, family, "Y" if fac else "N", base_ts))
        self.add("legacy_hr.positions",
                 ["position_id", "position_code", "position_title", "job_family", "is_faculty",
                  "updated_at"], pos_rows)

        faculty_codes = ["PROF", "ASCP", "ASTP", "LECT", "ADJ"]
        staff_codes = ["ADMA", "ANLY", "ADVR", "TECH", "MGR", "DIR"]
        emp_rows, hist_rows = [], []
        self.faculty_by_dept: dict[int, list[int]] = defaultdict(list)
        self.employee_dept: dict[int, int] = {}
        self.salary_by_dept: dict[int, float] = defaultdict(float)
        emp_id, hist_id = 5000, 1
        plan: list[tuple[str, str]] = []
        for d in DEPARTMENTS:
            if d.is_academic:
                plan += [(d.code, rng.choice(faculty_codes)) for _ in range(rng.randint(12, 17))]
                plan += [(d.code, rng.choice(staff_codes)) for _ in range(rng.randint(2, 4))]
            else:
                plan += [(d.code, rng.choice(staff_codes)) for _ in range(rng.randint(10, 16))]
        for dept_code, pos_code in plan:
            emp_id += 1
            first, last = self.fake.first_name(), self.fake.last_name()
            hire = self.fake.date_between(date(2001, 1, 1), date(2026, 6, 30))
            is_fac = POSITIONS[self.position_id[pos_code] - 1][3]
            etype = "Adjunct" if pos_code == "ADJ" else ("FT" if rng.random() < 0.85 else "PT")
            salary = rng.uniform(55_000, 165_000) if is_fac and pos_code != "ADJ" else (
                rng.uniform(18_000, 32_000) if pos_code == "ADJ" else rng.uniform(42_000, 140_000))
            term_dt = None
            if rng.random() < 0.04:
                # a few legacy bad rows: termination before hire
                term_dt = hire - timedelta(days=rng.randint(1, 400)) if rng.random() < 0.3 else \
                    self.fake.date_between(hire, date(2026, 10, 1))
            cur_dept = self.dept_id[dept_code]
            # historical assignment: ~20% transferred in from another department
            if rng.random() < 0.2 and hire < date(2024, 1, 1):
                prev_dept = self.dept_id[rng.choice(DEPARTMENTS).code]
                prev_pos = self.position_id[rng.choice(faculty_codes if is_fac else staff_codes)]
                move = self.fake.date_between(hire + timedelta(days=200), date(2025, 6, 30))
                hist_rows.append((hist_id, emp_id, prev_dept, prev_pos, hire,
                                  move - timedelta(days=1), "HIRE", self.ts(move)))
                hist_id += 1
                hist_rows.append((hist_id, emp_id, cur_dept, self.position_id[pos_code], move,
                                  None, rng.choice(["TRANSFER", "PROMOTION", "REORG"]),
                                  self.ts(move)))
            else:
                hist_rows.append((hist_id, emp_id, cur_dept, self.position_id[pos_code], hire,
                                  None, "HIRE", self.ts(hire)))
            hist_id += 1
            emp_rows.append((
                emp_id, f"E{emp_id:06d}", messy_case(first, rng), messy_case(last, rng),
                None if rng.random() < 0.02 else
                f"{first.lower()}.{last.lower()}{emp_id % 97}@{STAFF_EMAIL_DOMAIN}",
                hire, term_dt, cur_dept, self.position_id[pos_code],
                messy_case(etype, rng, 0.15), money(salary), self.ts(hire),
            ))
            self.employee_dept[emp_id] = cur_dept
            if term_dt is None:
                self.salary_by_dept[cur_dept] += salary
                if is_fac:
                    self.faculty_by_dept[cur_dept].append(emp_id)
        self.add("legacy_hr.employees",
                 ["employee_id", "employee_number", "first_name", "last_name", "email",
                  "hire_date", "termination_date", "department_id", "position_id",
                  "employment_type", "annual_salary", "updated_at"], emp_rows)
        self.add("legacy_hr.job_history",
                 ["job_history_id", "employee_id", "department_id", "position_id",
                  "effective_date", "end_date", "change_reason", "updated_at"], hist_rows)

    # -- SIS reference -------------------------------------------------------------------------
    def build_sis_reference(self) -> None:
        rng = self.rng
        base_ts = self.ts(date(2024, 6, 1))
        self.add("legacy_sis.terms",
                 ["term_id", "term_name", "academic_year", "term_season", "start_date",
                  "end_date", "census_date", "updated_at"],
                 [(t.term_id, t.name, t.academic_year, t.season, t.start, t.end, t.census,
                   base_ts) for t in TERMS])

        prog_rows = []
        self.undergrad_programs: list[int] = []
        self.grad_programs: list[int] = []
        self.program_dept: dict[int, int] = {}
        pid = 200
        for d in (d for d in DEPARTMENTS if d.is_academic):
            for level, prefix in (("BS" if d.school_code in ("SOE", "SHS", "SAS") and
                                   d.code not in ("ENGL", "HIST") else "BA", ""), ("MS", "M")):
                if level == "MS" and rng.random() < 0.45:
                    continue
                pid += 1
                lvl = "MBA" if level == "MS" and d.school_code == "SOB" else level
                prog_rows.append((pid, f"{prefix}{d.code}-{lvl}", f"{d.name} ({lvl})",
                                  messy_case(lvl, rng, 0.2), self.dept_id[d.code], "Y", base_ts))
                (self.grad_programs if level == "MS" else self.undergrad_programs).append(pid)
                self.program_dept[pid] = self.dept_id[d.code]
        self.add("legacy_sis.programs",
                 ["program_id", "program_code", "program_name", "degree_level", "department_id",
                  "is_active", "updated_at"], prog_rows)

        course_rows = []
        self.courses: dict[int, tuple[int, str, float]] = {}  # id -> (dept_id, level, credits)
        cid = 1000
        for d in (d for d in DEPARTMENTS if d.is_academic):
            for title, number, level, credits in COURSE_TEMPLATES:
                cid += 1
                self.courses[cid] = (self.dept_id[d.code], level, credits)
                course_rows.append((cid, messy_case(d.subject, rng, 0.03), str(number),
                                    title.format(x=d.name), credits, self.dept_id[d.code],
                                    level, base_ts))
        self.add("legacy_sis.courses",
                 ["course_id", "subject_code", "course_number", "course_title", "credit_hours",
                  "department_id", "course_level", "updated_at"], course_rows)

        sec_rows, si_rows = [], []
        self.sections_by_term: dict[str, list[int]] = defaultdict(list)
        self.section_info: dict[int, tuple[int, str]] = {}  # section -> (course, term)
        sid = 10000
        for term_id in ENROLLMENT_TERMS:
            term = TERM_BY_ID[term_id]
            for course_id, (dept, level, _) in self.courses.items():
                if rng.random() > (0.55 if level == "GRAD" else 0.75):
                    continue
                for n in range(1, (1 if level == "GRAD" else rng.randint(1, 3)) + 1):
                    sid += 1
                    faculty = self.faculty_by_dept.get(dept) or [None]
                    instr = None if rng.random() < 0.02 else rng.choice(faculty)
                    sec_no = f"{n:03d}" if rng.random() > 0.1 else rng.choice([str(n), f"{n:02d}"])
                    modality = rng.choices(["IN_PERSON", "ONLINE", "HYBRID"], [70, 18, 12])[0]
                    sec_rows.append((sid, course_id, term_id, sec_no, instr,
                                     pick_spelling(modality, MODALITY_SPELLINGS, rng),
                                     rng.choice([20, 25, 30, 35, 40, 60, 120]),
                                     self.ts(term.start - timedelta(days=rng.randint(90, 150)))))
                    self.sections_by_term[term_id].append(sid)
                    self.section_info[sid] = (course_id, term_id)
                    if instr is None:
                        continue
                    others = [f for f in faculty if f not in (None, instr)]
                    if others and rng.random() < 0.10:
                        co = rng.choice(others)
                        si_rows.append((sid, instr, "PRIMARY", money(60), sec_rows[-1][-1]))
                        si_rows.append((sid, co, "CO", money(40), sec_rows[-1][-1]))
                    else:
                        si_rows.append((sid, instr, "PRIMARY", money(100), sec_rows[-1][-1]))
        self.add("legacy_sis.sections",
                 ["section_id", "course_id", "term_id", "section_number", "primary_instructor_id",
                  "modality", "capacity", "updated_at"], sec_rows)
        self.add("legacy_sis.section_instructors",
                 ["section_id", "employee_id", "instructor_role", "allocation_pct", "updated_at"],
                 si_rows)

    # -- Students, enrollments, grades -----------------------------------------------------------
    def build_students(self) -> None:
        rng = self.rng
        stu_rows = []
        self.students: dict[int, dict[str, Any]] = {}
        admit_choices = ["FA2024", "SP2025", "FA2025", "SP2026", "FA2026"]
        admit_weights = [30, 10, 30, 10, 20]
        for i in range(self.n_students):
            sid = 100001 + i
            is_grad = rng.random() < 0.15
            admit = rng.choices(admit_choices, admit_weights)[0]
            if is_grad:
                program = rng.choice(self.grad_programs)
                birth = self.fake.date_between(date(1975, 1, 1), date(2002, 12, 31))
            else:
                program = rng.choice(self.undergrad_programs)
                birth = self.fake.date_between(date(1998, 1, 1), date(2008, 9, 1))
            if rng.random() < 0.005:
                program = 999  # orphan: program row was purged in the legacy system
            residency = rng.choices(["IN_STATE", "OUT_OF_STATE", "INTERNATIONAL"], [62, 28, 10])[0]
            status = rng.choices(["ACTIVE", "LOA", "WITHDRAWN"], [92, 3, 5])[0]
            gender = rng.choices(["F", "M", "X", "U"], [50, 45, 3, 2])[0]
            gender_raw: str | None = gender
            r = rng.random()
            if r < 0.06:
                gender_raw = gender.lower()
            elif r < 0.08:
                gender_raw = {"F": "Female", "M": "Male"}.get(gender, gender)
            elif r < 0.10:
                gender_raw = None
            first, last = self.fake.first_name(), self.fake.last_name()
            created = self.ts(TERM_BY_ID[admit].start - timedelta(days=rng.randint(30, 120)))
            number = f"N{sid:07d}"
            if rng.random() < 0.03:
                number = rng.choice([number.lower(), f" {number}"])
            self.students[sid] = {"program": program, "admit": admit, "residency": residency,
                                  "status": status, "grad": is_grad, "created": created,
                                  "first": first, "last": last}
            stu_rows.append((
                sid, number, messy_case(first, rng), messy_case(last, rng),
                first if rng.random() < 0.9 else self.fake.first_name(),
                None if rng.random() < 0.03 else
                messy_case(f"{first}.{last}{sid % 1000}@{STUDENT_EMAIL_DOMAIN}", rng, 0.3),
                messy_birth_dt(birth, rng), gender_raw,
                messy_case(residency, rng, 0.06) if rng.random() > 0.01 else None,
                program, admit, messy_case(status, rng, 0.1), created,
                created + timedelta(days=rng.randint(0, 200)) if created.date() < self.today
                else created,
            ))
        # updated_at must not be in the future
        stu_rows = [r[:-1] + (min(r[-1], self.now - timedelta(hours=1)),) for r in stu_rows]
        self.add("legacy_sis.students",
                 ["student_id", "student_number", "first_name", "last_name", "preferred_name",
                  "email", "birth_dt", "gender", "residency", "program_id", "admit_term_id",
                  "student_status", "created_at", "updated_at"], stu_rows)

    def build_enrollments(self) -> None:
        rng = self.rng
        enr_rows: list[tuple[Any, ...]] = []
        grade_rows: list[tuple[Any, ...]] = []
        self.student_term_credits: dict[tuple[int, str], float] = defaultdict(float)
        self.student_term_dropped: dict[tuple[int, str], float] = defaultdict(float)
        self.student_term_lab: set[tuple[int, str]] = set()
        eid = 500000
        term_order = {t.term_id: i for i, t in enumerate(TERMS)}
        for stu_id, s in self.students.items():
            for k, term_id in enumerate(ENROLLMENT_TERMS):
                if term_order[term_id] < term_order[s["admit"]]:
                    continue
                if s["status"] == "WITHDRAWN" and term_id == "FA2026":
                    continue
                if s["status"] == "LOA" and term_id == "FA2026":
                    continue
                if rng.random() < 0.06:  # stop-out for a term
                    continue
                term = TERM_BY_ID[term_id]
                is_current = term.start <= self.today <= term.end
                is_past = term.end < self.today
                pool = [x for x in self.sections_by_term[term_id]
                        if (self.courses[self.section_info[x][0]][1] == "GRAD") == s["grad"]]
                home_dept = self.program_dept.get(s["program"])
                home = [x for x in pool if self.courses[self.section_info[x][0]][0] == home_dept]
                n = rng.randint(2, 3) if s["grad"] else rng.choices([3, 4, 5], [25, 50, 25])[0]
                chosen: dict[int, int] = {}  # course -> section
                for _ in range(n * 4):
                    if len(chosen) >= n or not pool:
                        break
                    sec = rng.choice(home if home and rng.random() < 0.5 else pool)
                    chosen.setdefault(self.section_info[sec][0], sec)
                for course_id, sec in chosen.items():
                    eid += 1
                    credits = self.courses[course_id][2]
                    enroll_date = term.start - timedelta(days=rng.randint(5, 75))
                    if is_past:
                        status = rng.choices(["COMPLETED", "DROPPED", "WITHDRAWN"], [90, 6, 4])[0]
                    elif is_current:
                        status = rng.choices(["ENROLLED", "DROPPED"], [94, 6])[0]
                    else:
                        status = "ENROLLED"
                    if status == "DROPPED":
                        status_date = term.start + timedelta(days=rng.randint(0, 18))
                    elif status == "WITHDRAWN":
                        status_date = term.start + timedelta(days=rng.randint(25, 70))
                    elif status == "COMPLETED":
                        status_date = term.end
                    else:
                        status_date = enroll_date
                    status_date = min(status_date, self.today)
                    row = (eid, stu_id, sec,
                           None if rng.random() < 0.02 else term_id,
                           pick_spelling(status, STATUS_SPELLINGS, rng),
                           enroll_date, status_date,
                           None if rng.random() < 0.03 else credits,
                           self.ts(status_date))
                    # re-enrolment after a drop: old row DROPPED, new enrollment_id active
                    if status != "DROPPED" and rng.random() < 0.007:
                        drop_date = enroll_date + timedelta(days=rng.randint(1, 4))
                        enr_rows.append((eid, stu_id, sec, term_id,
                                         pick_spelling("DROPPED", STATUS_SPELLINGS, rng),
                                         enroll_date, drop_date, credits, self.ts(drop_date)))
                        eid += 1
                        row = (eid,) + row[1:]
                    enr_rows.append(row)
                    if rng.random() < 0.01:  # double-posted by the legacy app: exact duplicate
                        enr_rows.append(row)
                    key = (stu_id, term_id)
                    if status in ("ENROLLED", "COMPLETED", "WITHDRAWN"):
                        self.student_term_credits[key] += credits
                    else:
                        self.student_term_dropped[key] += credits
                    if credits == 1.0:
                        self.student_term_lab.add(key)
                    # grades for past terms
                    if is_past and status in ("COMPLETED", "WITHDRAWN"):
                        letter = "W" if status == "WITHDRAWN" else rng.choices(
                            [g for g, _ in GRADE_WEIGHTS], [w for _, w in GRADE_WEIGHTS])[0]
                        pts = GRADE_SCALE[letter]
                        if pts is not None and rng.random() < 0.01:
                            pts = round(min(4.0, pts + rng.choice([-0.3, 0.3, 1.0])), 2)
                        raw_letter = letter
                        r = rng.random()
                        if r < 0.05:
                            raw_letter = letter.lower()
                        elif r < 0.08:
                            raw_letter = f" {letter}"
                        posted = term.end + timedelta(days=rng.randint(2, 10))
                        grade_rows.append((row[0], raw_letter, pts, self.ts(posted),
                                           self.ts(posted)))
        self.add("legacy_sis.enrollments",
                 ["enrollment_id", "student_id", "section_id", "term_id", "enroll_status",
                  "enroll_date", "status_date", "credits_attempted", "updated_at"], enr_rows)
        self.add("legacy_sis.grades",
                 ["enrollment_id", "grade_letter", "grade_points", "posted_at", "updated_at"],
                 grade_rows)

    def build_applications(self) -> None:
        rng = self.rng
        rows = []
        app_id = 700000
        all_programs = self.undergrad_programs + self.grad_programs

        def dates(term_start: date) -> tuple[date, date, date]:
            applied = term_start - timedelta(days=rng.randint(120, 300))
            admitted = applied + timedelta(days=rng.randint(20, 60))
            deposited = admitted + timedelta(days=rng.randint(10, 45))
            return applied, admitted, deposited

        # matriculated applicants (one per student admitted in a term we hold data for)
        enrolled_by_term: dict[str, int] = defaultdict(int)
        for stu_id, s in self.students.items():
            if s["admit"] not in ("FA2025", "SP2026", "FA2026"):
                continue
            term = TERM_BY_ID[s["admit"]]
            applied, admitted, deposited = dates(term.start)
            app_id += 1
            enrolled_by_term[s["admit"]] += 1
            rows.append((app_id,
                         f"{s['first'].lower()}.{s['last'].lower()}{stu_id % 1000}@example.com",
                         s["first"], s["last"], s["program"] if s["program"] != 999 else None,
                         s["admit"], applied, admitted, deposited, stu_id, "ENROLLED",
                         self.ts(term.census)))
        # non-matriculating applicants; SP2027 is still in progress
        for term_id in ("FA2025", "SP2026", "FA2026", "SP2027"):
            term = TERM_BY_ID[term_id]
            n_extra = int(enrolled_by_term[term_id] * 2.9) if term_id != "SP2027" else 520
            for _ in range(n_extra):
                app_id += 1
                applied, admitted, deposited = dates(term.start)
                if term_id == "SP2027":
                    applied = min(applied, self.today - timedelta(days=rng.randint(1, 60)))
                    status = rng.choices(["APPLIED", "ADMITTED", "DENIED", "DEPOSITED"],
                                         [45, 30, 15, 10])[0]
                else:
                    status = rng.choices(["DENIED", "ADMITTED", "DEPOSITED", "WITHDRAWN"],
                                         [42, 40, 6, 12])[0]
                adm = admitted if status in ("ADMITTED", "DEPOSITED") else None
                dep = deposited if status == "DEPOSITED" else None
                if adm and adm > self.today:
                    adm, dep, status = None, None, "APPLIED"
                if dep and dep > self.today:
                    dep, status = None, "ADMITTED"
                last_event = dep or adm or applied
                rows.append((app_id, None if rng.random() < 0.02 else self.fake.safe_email(),
                             self.fake.first_name(), self.fake.last_name(),
                             rng.choice(all_programs), term_id, applied, adm, dep, None,
                             messy_case(status, rng, 0.05), self.ts(last_event)))
        self.add("legacy_sis.applications",
                 ["application_id", "applicant_email", "first_name", "last_name", "program_id",
                  "term_id", "application_date", "admit_date", "deposit_date",
                  "enrolled_student_id", "application_status", "updated_at"], rows)

    # -- Finance -------------------------------------------------------------------------------
    def build_finance(self) -> None:
        rng = self.rng
        base_ts = self.ts(date(2024, 6, 1))
        cc_rows = []
        cc_by_dept: dict[int, int] = {}
        cc = 3000
        for d in DEPARTMENTS:
            cc += 1
            dept_id = self.dept_id[d.code]
            cc_by_dept[dept_id] = cc
            cc_rows.append((cc, f"CC-{d.code}", f"{d.name} Operating", dept_id, "Y", base_ts))
            if d.is_academic and rng.random() < 0.4:
                cc += 1
                cc_rows.append((cc, f"CC-{d.code}-R", f"{d.name} Research", dept_id,
                                "Y" if rng.random() < 0.8 else "N", base_ts))
        self.add("legacy_fin.cost_centers",
                 ["cost_center_id", "cost_center_code", "cost_center_name", "department_id",
                  "is_active", "updated_at"], cc_rows)

        charge_rows, pay_rows = [], []
        charge_id, pay_id = 900000, 950000
        tuition_by_dept_month: dict[tuple[int, date], float] = defaultdict(float)
        for (stu_id, term_id), credits in self.student_term_credits.items():
            s = self.students[stu_id]
            term = TERM_BY_ID[term_id]
            charge_date = term.start - timedelta(days=rng.randint(15, 30))
            rate = GRAD_RATE_PER_CREDIT if s["grad"] else RATE_PER_CREDIT[s["residency"]]
            dropped = self.student_term_dropped.get((stu_id, term_id), 0.0)
            lines = [("TUITION", (credits + dropped) * rate, "N", charge_date),
                     ("FEE_TECH", 175.0, "N", charge_date)]
            if (stu_id, term_id) in self.student_term_lab:
                lines.append(("FEE_LAB", 85.0, "N", charge_date))
            if not s["grad"] and rng.random() < 0.3:
                lines.append(("HOUSING", 4200.0, "N", charge_date))
            if dropped:
                rev_date = min(term.start + timedelta(days=rng.randint(5, 20)), self.today)
                lines.append(("TUITION", -dropped * rate, "Y", rev_date))
            total = 0.0
            for ctype, amt, rev, cdate in lines:
                charge_id += 1
                total += amt
                charge_rows.append((charge_id, stu_id, term_id, ctype, money(amt), cdate, rev,
                                    self.ts(cdate)))
            dept = self.program_dept.get(s["program"], self.dept_id["REG"])
            tuition_by_dept_month[(dept, charge_date.replace(day=1))] += total
            coverage = rng.uniform(0.3, 0.7) if rng.random() < 0.05 else rng.uniform(0.85, 1.0)
            to_pay = total * coverage
            n_pay = rng.randint(1, 3)
            for k in range(n_pay):
                pdate = charge_date + timedelta(days=rng.randint(0, 100))
                if pdate > self.today:
                    continue
                pay_id += 1
                pay_rows.append((pay_id, stu_id, term_id, money(to_pay / n_pay),
                                 rng.choice(PAYMENT_METHODS), pdate, self.ts(pdate)))
        self.add("legacy_fin.tuition_charges",
                 ["charge_id", "student_id", "term_id", "charge_type", "amount", "charge_date",
                  "is_reversal", "updated_at"], charge_rows)
        self.add("legacy_fin.tuition_payments",
                 ["payment_id", "student_id", "term_id", "amount", "payment_method",
                  "payment_date", "updated_at"], pay_rows)

        gl_rows = []
        gl_id = 10_000_000
        month = date(2025, 7, 1)
        while month <= self.today.replace(day=1):
            for dept_id, cc_id in cc_by_dept.items():
                payroll = self.salary_by_dept.get(dept_id, 0.0) / 12
                if payroll:
                    gl_id += 1
                    d = month + timedelta(days=24)
                    gl_rows.append((gl_id, cc_id, "6100", "EXPENSE", d, money(-payroll),
                                    "Monthly payroll", "PAYROLL", self.ts(d)))
                for _ in range(rng.randint(4, 14)):
                    gl_id += 1
                    d = month + timedelta(days=rng.randint(0, 27))
                    if d > self.today:
                        continue
                    acct, desc = rng.choice([("6400", "Supplies"), ("6500", "Software"),
                                             ("6600", "Travel"), ("6700", "Equipment"),
                                             ("6800", "Contract services")])
                    gl_rows.append((gl_id, cc_id, acct, "EXPENSE", d,
                                    money(-rng.uniform(40, 9000)), desc, "AP", self.ts(d)))
                rev = tuition_by_dept_month.get((dept_id, month))
                if rev:
                    gl_id += 1
                    gl_rows.append((gl_id, cc_id, "4100", "REVENUE", month, money(rev),
                                    "Tuition revenue", "TUITION", self.ts(month)))
            month = (month + timedelta(days=32)).replace(day=1)
        self.add("legacy_fin.gl_transactions",
                 ["gl_txn_id", "cost_center_id", "account_code", "account_type", "txn_date",
                  "amount", "description", "journal_source", "updated_at"], gl_rows)

    def build(self) -> TableRows:
        self.build_hr()
        self.build_sis_reference()
        self.build_students()
        self.build_enrollments()
        self.build_applications()
        self.build_finance()
        return self.t


def load_to_neon(tables: TableRows) -> None:
    with pg_connect() as conn, conn.cursor() as cur:
        log.info("recreating legacy schemas from %s", DDL_PATH.name)
        cur.execute(DDL_PATH.read_text())
        for name, (cols, rows) in tables.items():
            n = copy_rows(cur, name, cols, rows)
            log.info("loaded %-32s %7d rows", name, n)
        cur.execute("analyze")
        conn.commit()


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--students", type=int, default=2000)
    p.add_argument("--seed", type=int, default=42)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true", help="write CSVs locally, no database")
    mode.add_argument("--reset", action="store_true", help="DROP and reload the Neon schemas")
    p.add_argument("--out-dir", type=Path, default=Path(__file__).parent / "out")
    args = p.parse_args()

    tables = Generator(args.students, args.seed).build()
    total = sum(len(rows) for _, rows in tables.values())
    log.info("generated %d tables, %d rows", len(tables), total)
    if args.dry_run:
        write_csv(tables, args.out_dir)
    else:
        load_to_neon(tables)


if __name__ == "__main__":
    main()
