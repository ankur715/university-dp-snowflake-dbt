"""Shared reference data, "mess" helpers and I/O for the Northfield University source generator.

Everything here is fictional. Email domains use the reserved `.example` TLD (RFC 2606).
"""
from __future__ import annotations

import csv
import logging
import os
import time
import random
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from typing import Any, Iterable, Sequence

log = logging.getLogger(__name__)

DDL_PATH = Path(__file__).parent / "ddl" / "legacy_schema.sql"
STUDENT_EMAIL_DOMAIN = "students.northfield.example"
STAFF_EMAIL_DOMAIN = "northfield.example"


def setup_logging() -> None:
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO"),
        format="%(asctime)sZ %(levelname)s %(name)s - %(message)s",
        datefmt="%Y-%m-%dT%H:%M:%S",
    )
    logging.Formatter.converter = time.gmtime  # UTC everywhere, matching the bash jobs


def load_env() -> None:
    """Load .env if python-dotenv is installed; env vars always win."""
    try:
        from dotenv import load_dotenv
    except ImportError:  # pragma: no cover - optional locally
        return
    load_dotenv(override=False)


# ---------------------------------------------------------------------------------------------
# Reference data
# ---------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Dept:
    code: str
    name: str
    school_code: str
    school_name: str
    is_academic: bool
    subject: str | None = None  # course subject code for academic departments


SCHOOLS: dict[str, str] = {
    "SAS": "School of Arts and Sciences",
    "SOE": "School of Engineering",
    "SOB": "School of Business",
    "SHS": "School of Health Sciences",
    "ADM": "Administration",
}

DEPARTMENTS: list[Dept] = [
    Dept("BIO", "Biology", "SAS", SCHOOLS["SAS"], True, "BIO"),
    Dept("CHEM", "Chemistry", "SAS", SCHOOLS["SAS"], True, "CHEM"),
    Dept("MATH", "Mathematics", "SAS", SCHOOLS["SAS"], True, "MATH"),
    Dept("PHYS", "Physics", "SAS", SCHOOLS["SAS"], True, "PHYS"),
    Dept("ENGL", "English", "SAS", SCHOOLS["SAS"], True, "ENGL"),
    Dept("HIST", "History", "SAS", SCHOOLS["SAS"], True, "HIST"),
    Dept("PSYC", "Psychology", "SAS", SCHOOLS["SAS"], True, "PSYC"),
    Dept("CS", "Computer Science", "SOE", SCHOOLS["SOE"], True, "CS"),
    Dept("ECE", "Electrical and Computer Engineering", "SOE", SCHOOLS["SOE"], True, "ECE"),
    Dept("ME", "Mechanical Engineering", "SOE", SCHOOLS["SOE"], True, "ME"),
    Dept("ACCT", "Accounting", "SOB", SCHOOLS["SOB"], True, "ACCT"),
    Dept("FIN", "Finance", "SOB", SCHOOLS["SOB"], True, "FIN"),
    Dept("MKTG", "Marketing", "SOB", SCHOOLS["SOB"], True, "MKTG"),
    Dept("MGMT", "Management", "SOB", SCHOOLS["SOB"], True, "MGMT"),
    Dept("NURS", "Nursing", "SHS", SCHOOLS["SHS"], True, "NURS"),
    Dept("PH", "Public Health", "SHS", SCHOOLS["SHS"], True, "PH"),
    Dept("REG", "Office of the Registrar", "ADM", SCHOOLS["ADM"], False),
    Dept("FAID", "Financial Aid", "ADM", SCHOOLS["ADM"], False),
    Dept("BUR", "Bursar", "ADM", SCHOOLS["ADM"], False),
    Dept("ITS", "Information Technology Services", "ADM", SCHOOLS["ADM"], False),
    Dept("FAC", "Facilities", "ADM", SCHOOLS["ADM"], False),
    Dept("HRS", "Human Resources", "ADM", SCHOOLS["ADM"], False),
    Dept("ADMS", "Undergraduate Admissions", "ADM", SCHOOLS["ADM"], False),
]

# (position_code, title, job_family, is_faculty)
POSITIONS: list[tuple[str, str, str, bool]] = [
    ("PROF", "Professor", "FACULTY", True),
    ("ASCP", "Associate Professor", "FACULTY", True),
    ("ASTP", "Assistant Professor", "FACULTY", True),
    ("LECT", "Lecturer", "FACULTY", True),
    ("ADJ", "Adjunct Instructor", "FACULTY", True),
    ("ADMA", "Administrative Assistant", "STAFF", False),
    ("ANLY", "Analyst", "STAFF", False),
    ("ADVR", "Academic Advisor", "STAFF", False),
    ("TECH", "Technician", "STAFF", False),
    ("MGR", "Manager", "MANAGEMENT", False),
    ("DIR", "Director", "MANAGEMENT", False),
    ("DEAN", "Dean", "MANAGEMENT", False),
]


@dataclass(frozen=True)
class Term:
    term_id: str
    name: str
    academic_year: str
    season: str
    start: date
    end: date

    @property
    def census(self) -> date:
        return self.start + timedelta(days=20)


# FA2024 / SP2025 exist only as admit terms; FA2025–FA2026 carry enrollments; SP2027 is the
# upcoming term (applications only).
TERMS: list[Term] = [
    Term("FA2024", "Fall 2024", "2024-2025", "FALL", date(2024, 8, 26), date(2024, 12, 13)),
    Term("SP2025", "Spring 2025", "2024-2025", "SPRING", date(2025, 1, 13), date(2025, 5, 2)),
    Term("FA2025", "Fall 2025", "2025-2026", "FALL", date(2025, 8, 25), date(2025, 12, 12)),
    Term("SP2026", "Spring 2026", "2025-2026", "SPRING", date(2026, 1, 12), date(2026, 5, 1)),
    Term("FA2026", "Fall 2026", "2026-2027", "FALL", date(2026, 8, 24), date(2026, 12, 11)),
    Term("SP2027", "Spring 2027", "2026-2027", "SPRING", date(2027, 1, 11), date(2027, 4, 30)),
]
ENROLLMENT_TERMS = ["FA2025", "SP2026", "FA2026"]
TERM_BY_ID = {t.term_id: t for t in TERMS}

# Letter → 4.0-scale value. None = not GPA-bearing. Mirrors dbt/seeds/grade_scale.csv.
GRADE_SCALE: dict[str, float | None] = {
    "A": 4.0, "A-": 3.7, "B+": 3.3, "B": 3.0, "B-": 2.7, "C+": 2.3, "C": 2.0, "C-": 1.7,
    "D+": 1.3, "D": 1.0, "F": 0.0, "W": None, "I": None,
}
GRADE_WEIGHTS: list[tuple[str, float]] = [
    ("A", 18), ("A-", 14), ("B+", 13), ("B", 14), ("B-", 9), ("C+", 8), ("C", 8),
    ("C-", 4), ("D+", 2), ("D", 2), ("F", 4), ("I", 1),
]

# Messy legacy encodings of the same enrollment status
STATUS_SPELLINGS: dict[str, list[str]] = {
    "ENROLLED": ["ENROLLED", "ENROLLED", "ENROLLED", "Enrolled", "enrolled", "ENR"],
    "DROPPED": ["DROPPED", "DROPPED", "Dropped", "DRP"],
    "WITHDRAWN": ["WITHDRAWN", "WITHDRAWN", "Withdrawn", "W"],
    "COMPLETED": ["COMPLETED", "COMPLETED", "COMPLETED", "Completed", "CMP"],
}
MODALITY_SPELLINGS = {
    "IN_PERSON": ["IN_PERSON", "In-Person", "in person", "INPERSON"],
    "ONLINE": ["ONLINE", "Online", "online"],
    "HYBRID": ["HYBRID", "Hybrid", "hybrid"],
}
PAYMENT_METHODS = ["CARD", "CARD", "ACH", "ACH", "AID", "AID", "AID", "check", "Card", "ach"]


# ---------------------------------------------------------------------------------------------
# Mess helpers
# ---------------------------------------------------------------------------------------------
def messy_case(value: str | None, rng: random.Random, p: float = 0.08) -> str | None:
    """Return the value, or (with probability p) a badly cased / padded variant."""
    if value is None or rng.random() > p:
        return value
    return rng.choice([value.upper(), value.lower(), f" {value} ", f"{value}  ", value.title()])


def messy_birth_dt(d: date, rng: random.Random) -> str | None:
    """Free-text legacy birth date: mostly ISO, some US/Oracle formats, some garbage."""
    r = rng.random()
    if r < 0.02:
        return None
    if r < 0.035:
        return rng.choice(["0000-00-00", "", "N/A", f"{d.year}-02-30", "1900-01-01"])
    if r < 0.15:
        return d.strftime("%m/%d/%Y")
    if r < 0.20:
        return d.strftime("%d-%b-%Y").upper()
    if r < 0.22:
        return d.strftime("%Y%m%d")
    return d.isoformat()


def pick_spelling(canonical: str, spellings: dict[str, list[str]], rng: random.Random) -> str:
    return rng.choice(spellings[canonical])


def money(x: float) -> Decimal:
    return Decimal(f"{x:.2f}")


def ts_on(d: date, rng: random.Random, now: datetime) -> datetime:
    """A random business-hours timestamp on day d (UTC), never in the future."""
    t = datetime.combine(d, time(rng.randint(12, 23), rng.randint(0, 59), rng.randint(0, 59)),
                         tzinfo=timezone.utc)
    return min(t, now - timedelta(minutes=rng.randint(1, 600)))


def clamp_date(d: date, today: date) -> date:
    return min(d, today)


# ---------------------------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------------------------
TableRows = dict[str, tuple[Sequence[str], list[tuple[Any, ...]]]]


def write_csv(tables: TableRows, out_dir: Path) -> None:
    """Dry-run output: one CSV per table (None written as empty)."""
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, (cols, rows) in tables.items():
        path = out_dir / f"{name}.csv"
        with path.open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(cols)
            for row in rows:
                w.writerow(["" if v is None else v for v in row])
        log.info("wrote %-32s %7d rows -> %s", name, len(rows), path)


def copy_rows(cur: Any, table: str, cols: Sequence[str], rows: Iterable[tuple[Any, ...]]) -> int:
    """Bulk load with Postgres COPY (psycopg 3). Returns row count."""
    n = 0
    with cur.copy(f"copy {table} ({', '.join(cols)}) from stdin") as cp:
        for row in rows:
            cp.write_row(row)
            n += 1
    return n


def pg_connect() -> Any:
    import psycopg  # imported lazily so --dry-run works without psycopg installed

    url = os.environ.get("NEON_DATABASE_URL")
    if not url:
        raise SystemExit("NEON_DATABASE_URL is not set (see .env.example)")
    # Pin the session to UTC so now(), current_date and date casts match Snowflake (account TZ = UTC)
    return psycopg.connect(url, application_name="northfield-generator",
                           options="-c timezone=UTC")
