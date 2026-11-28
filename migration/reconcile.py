"""Parallel-run reconciliation: legacy reporting mart (Neon legacy_rpt) vs Snowflake marts.

For each metric it compares the legacy value with the new value and classifies the result:
    MATCH      identical (within 0.005)
    EXPLAINED  different, but by exactly the amount a documented rule predicts. The expected
               difference is *measured* from the source, not assumed, so an unexplained drift
               on top of a known one still fails.
    MISMATCH   anything else -> exit code 1 (blocks cutover sign-off)

Outputs (reconciliation/):
    metrics.csv                 the shared cross-platform format from shared/MART_SPEC.md
    legacy_vs_snowflake.csv     one row per comparison
    legacy_vs_snowflake.md      the same as a Markdown table (for the README / sign-off)

Run it right after a load + dbt build, with no source changes in between: both sides must
describe the same source state.

Usage:
    python -m migration.reconcile --marts-schema dbt_dev_marts     # dev build
    python -m migration.reconcile                                  # prod (schema MARTS)
"""
from __future__ import annotations

import argparse
import csv
import logging
import os
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path
from typing import Any

from ingestion.config import load_env, pg_connect, setup_logging, sf_connect

log = logging.getLogger("reconcile")
OUT_DIR = Path(__file__).resolve().parent.parent / "reconciliation"
TOLERANCE = Decimal("0.005")

# Mirrors dbt/seeds/grade_scale.csv (GPA-bearing letters only).
GRADE_SCALE_VALUES = ("('A',4.0),('A-',3.7),('B+',3.3),('B',3.0),('B-',2.7),('C+',2.3),"
                      "('C',2.0),('C-',1.7),('D+',1.3),('D',1.0),('F',0.0)")


@dataclass
class Comparison:
    metric: str
    dimension: str
    legacy: Decimal
    snowflake: Decimal
    expected_diff: Decimal = Decimal(0)
    rule: str = ""

    @property
    def diff(self) -> Decimal:
        return self.legacy - self.snowflake

    @property
    def status(self) -> str:
        if abs(self.diff) <= TOLERANCE:
            return "MATCH"
        if self.expected_diff and abs(self.diff - self.expected_diff) <= TOLERANCE:
            return "EXPLAINED"
        return "MISMATCH"


def d(value: Any) -> Decimal:
    return Decimal(0) if value is None else Decimal(str(value))


def fmt(value: Decimal) -> str:
    return str(int(value)) if value == value.to_integral_value() else f"{value:.2f}"


# ---------------------------------------------------------------------------------------------
# Legacy side (Neon)
# ---------------------------------------------------------------------------------------------
def legacy_metrics(pg: Any) -> dict[str, Any]:
    with pg.cursor() as cur:
        cur.execute("select count(*) from legacy_rpt.rpt_enrollment")
        fact_rows = cur.fetchone()[0]
        cur.execute("select count(*) from legacy_rpt.rpt_student_current")
        students = cur.fetchone()[0]
        cur.execute("""
            select term_id, enrollment_rows, student_headcount, credits_attempted,
                   credits_earned, gpa_credits, quality_points
            from legacy_rpt.rpt_term_summary""")
        terms = {r[0]: r[1:] for r in cur.fetchall()}
        cur.execute("select max(ended_at) from legacy_rpt.job_runs where status = 'SUCCESS'")
        last_run = cur.fetchone()[0]
    return {"fact_rows": fact_rows, "students": students, "terms": terms, "last_run": last_run}


def expected_differences(pg: Any) -> dict[str, Any]:
    """Measure, from the source and the legacy mart, how big each documented difference is."""
    with pg.cursor() as cur:
        # Rule R1: legacy keeps both enrollment_ids of a drop + re-enrol pair (one per row);
        # the new grain is one row per student x section.
        cur.execute("""
            select count(*) - count(distinct (student_id, section_id))
            from (select distinct enrollment_id, student_id, section_id
                  from legacy_sis.enrollments) e""")
        reenrol_extra_rows = cur.fetchone()[0]
        cur.execute("""
            select coalesce(e.term_id, s.term_id) as term_id,
                   count(*) - count(distinct (e.student_id, e.section_id))
            from (select distinct enrollment_id, student_id, section_id, term_id
                  from legacy_sis.enrollments) e
            left join legacy_sis.sections s using (section_id)
            group by 1""")
        reenrol_by_term = {r[0]: r[1] for r in cur.fetchall()}
        # Rule R2: legacy quality points use grades.grade_points (legacy-computed, ~1% wrong);
        # the new mart derives the value from the letter via the conformed grade scale.
        cur.execute(f"""
            select r.term_id,
                   sum((r.grade_points_legacy - gs.v) * r.gpa_credits)
            from legacy_rpt.rpt_enrollment r
            join (values {GRADE_SCALE_VALUES}) as gs(letter, v) on gs.letter = r.grade_letter
            where r.gpa_credits > 0
            group by r.term_id""")
        grade_point_delta = {r[0]: d(r[1]) for r in cur.fetchall()}
    return {"reenrol_extra_rows": reenrol_extra_rows, "reenrol_by_term": reenrol_by_term,
            "grade_point_delta": grade_point_delta}


# ---------------------------------------------------------------------------------------------
# New side (Snowflake marts)
# ---------------------------------------------------------------------------------------------
def snowflake_metrics(sf: Any, schema: str) -> dict[str, Any]:
    m = f"NF_ANALYTICS.{schema}"
    with sf.cursor() as cur:
        counts = {}
        for name, key in (("fact_enrollment", None), ("dim_student", "student_key"),
                          ("dim_term", "term_key"), ("dim_course_section", "section_key"),
                          ("dim_department", "department_key"), ("dim_employee", "employee_key"),
                          ("bridge_section_instructor", None), ("fact_headcount_monthly", None),
                          ("fact_tuition_transactions", None), ("fact_admissions_funnel", None)):
            where = f" where {key} <> -1" if key else ""
            counts[name] = cur.execute(f"select count(*) from {m}.{name}{where}").fetchone()[0]
        current_students = cur.execute(
            f"select count_if(is_current) from {m}.dim_student where student_key <> -1").fetchone()[0]
        rows = cur.execute(f"""
            select term_id, count(*), count(distinct iff(credits_attempted > 0, student_id, null)),
                   sum(credits_attempted), sum(credits_earned), sum(gpa_credits), sum(grade_points)
            from {m}.fact_enrollment group by term_id""").fetchall()
        headcount = cur.execute(f"""
            select year_month, count(*) from {m}.fact_headcount_monthly group by 1""").fetchall()
        net_tuition = cur.execute(f"""
            select term_id, sum(signed_amount) from {m}.fact_tuition_transactions
            where transaction_type = 'CHARGE' group by 1""").fetchall()
    return {"counts": counts, "current_students": current_students,
            "terms": {r[0]: r[1:] for r in rows},
            "headcount": dict(headcount), "net_tuition": dict(net_tuition)}


# ---------------------------------------------------------------------------------------------
def build_comparisons(leg: dict[str, Any], new: dict[str, Any], exp: dict[str, Any]) -> list[Comparison]:
    r1 = "R1: legacy keeps both enrollment_ids of a drop+re-enrol pair; new grain is student x section"
    r2 = "R2: legacy uses grades.grade_points (~1% wrong); new derives points from the letter"
    out = [
        Comparison("row_count", "fact_enrollment", d(leg["fact_rows"]),
                   d(new["counts"]["fact_enrollment"]), d(exp["reenrol_extra_rows"]), r1),
        Comparison("row_count", "dim_student_current", d(leg["students"]),
                   d(new["current_students"])),
    ]
    for term in sorted(set(leg["terms"]) | set(new["terms"])):
        lt = leg["terms"].get(term, (0,) * 6)
        nt = new["terms"].get(term, (0,) * 6)
        out += [
            Comparison("enrollment_rows", term, d(lt[0]), d(nt[0]),
                       d(exp["reenrol_by_term"].get(term, 0)), r1),
            Comparison("student_headcount", term, d(lt[1]), d(nt[1])),
            Comparison("total_credits_attempted", term, d(lt[2]), d(nt[2])),
            Comparison("total_credits_earned", term, d(lt[3]), d(nt[3])),
            Comparison("total_gpa_credits", term, d(lt[4]), d(nt[4])),
            Comparison("total_grade_points", term, d(lt[5]), d(nt[5]),
                       exp["grade_point_delta"].get(term, Decimal(0)), r2),
        ]
    return out


def write_outputs(comparisons: list[Comparison], new: dict[str, Any], computed_at: str) -> None:
    OUT_DIR.mkdir(exist_ok=True)
    # 1) shared cross-platform metrics (MART_SPEC format), Snowflake values
    rows = [("row_count", k, d(v)) for k, v in sorted(new["counts"].items())]
    for term, t in sorted(new["terms"].items()):
        rows += [("total_credits_attempted", term, d(t[2])), ("total_grade_points", term, d(t[5])),
                 ("total_credits_earned", term, d(t[3])), ("student_headcount", term, d(t[1]))]
    rows += [("headcount", ym, d(v)) for ym, v in new.get("headcount", {}).items()]
    rows += [("net_tuition", term, d(v)) for term, v in new.get("net_tuition", {}).items()]
    rows.sort(key=lambda r: (r[0], r[1]))
    with (OUT_DIR / "metrics.csv").open("w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["platform", "metric", "dimension", "value", "computed_at"])
        for metric, dim, value in rows:
            w.writerow(["snowflake", metric, dim, fmt(value), computed_at])
    # 2) legacy vs new
    header = ["metric", "dimension", "legacy", "snowflake", "diff", "expected_diff", "status", "explanation"]
    table = [[c.metric, c.dimension, fmt(c.legacy), fmt(c.snowflake), fmt(c.diff),
              fmt(c.expected_diff), c.status, c.rule if c.status == "EXPLAINED" else ""]
             for c in comparisons]
    with (OUT_DIR / "legacy_vs_snowflake.csv").open("w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(header)
        w.writerows(table)
    counts = {s: sum(1 for c in comparisons if c.status == s) for s in ("MATCH", "EXPLAINED", "MISMATCH")}
    md = [f"# Legacy vs Snowflake reconciliation\n",
          f"Computed {computed_at}. **{counts['MATCH']} match, {counts['EXPLAINED']} explained, "
          f"{counts['MISMATCH']} mismatch.**\n",
          "| " + " | ".join(header[:-1]) + " |", "|" + "---|" * (len(header) - 1)]
    md += ["| " + " | ".join(r[:-1]) + " |" for r in table]
    rules = sorted({c.rule for c in comparisons if c.status == "EXPLAINED"})
    if rules:
        md += ["", "**Explained differences** (expected size measured from the source each run):", ""]
        md += [f"- {r}" for r in rules]
    (OUT_DIR / "legacy_vs_snowflake.md").write_text("\n".join(md) + "\n")


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--marts-schema", default=os.environ.get("RECON_MARTS_SCHEMA", "MARTS"))
    args = p.parse_args()

    # Read the marts as the dbt service user (NF_TRANSFORMER can read NF_ANALYTICS).
    os.environ["SNOWFLAKE_USER"] = os.environ.get("RECON_SNOWFLAKE_USER", "SVC_NF_DBT")
    os.environ["SNOWFLAKE_ROLE"] = os.environ.get("RECON_SNOWFLAKE_ROLE", "NF_TRANSFORMER")
    os.environ["SNOWFLAKE_PRIVATE_KEY_PATH"] = os.environ.get(
        "RECON_SNOWFLAKE_PRIVATE_KEY_PATH", "~/.snowflake/svc_nf_dbt.p8")
    os.environ.pop("SNOWFLAKE_PRIVATE_KEY", None)
    os.environ.pop("SNOWFLAKE_PRIVATE_KEY_PASSPHRASE", None)

    computed_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with pg_connect() as pg:
        leg = legacy_metrics(pg)
        exp = expected_differences(pg)
    with sf_connect() as sf:
        new = snowflake_metrics(sf, args.marts_schema.upper())
    log.info("legacy mart last refreshed %s; comparing with NF_ANALYTICS.%s",
             leg["last_run"], args.marts_schema.upper())

    comparisons = build_comparisons(leg, new, exp)
    write_outputs(comparisons, new, computed_at)
    width = max(len(f"{c.metric}/{c.dimension}") for c in comparisons)
    for c in comparisons:
        log.info("%-*s legacy=%-10s snowflake=%-10s diff=%-8s %s", width, f"{c.metric}/{c.dimension}",
                 fmt(c.legacy), fmt(c.snowflake), fmt(c.diff), c.status)
    bad = [c for c in comparisons if c.status == "MISMATCH"]
    log.info("wrote %s", ", ".join(str(p.relative_to(OUT_DIR.parent)) for p in sorted(OUT_DIR.glob("*"))))
    if bad:
        log.error("%d MISMATCH(es): cutover blocked", len(bad))
        sys.exit(1)
    log.info("reconciliation passed: %d comparisons", len(comparisons))


if __name__ == "__main__":
    main()
