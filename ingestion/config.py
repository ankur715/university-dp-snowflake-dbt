"""Configuration, connections and the source-table registry for custom ELT (Ingestion A)."""
from __future__ import annotations

import logging
import os
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

log = logging.getLogger(__name__)

LANDING_DIR = Path(os.environ.get("LANDING_DIR", Path(__file__).resolve().parent.parent / "landing"))
DEFAULT_LOOKBACK_HOURS = int(os.environ.get("EXTRACT_LOOKBACK_HOURS", "72"))
RAW_DATABASE = os.environ.get("SNOWFLAKE_DATABASE", "NF_RAW")
META_SCHEMA = "META"
STAGE = f"{RAW_DATABASE}.{META_SCHEMA}.LANDING"
FILE_FORMAT = f"{RAW_DATABASE}.{META_SCHEMA}.FF_CSV_HEADER_GZ"
NULL_MARKER = r"\N"


@dataclass(frozen=True)
class SourceTable:
    schema: str
    table: str
    primary_key: tuple[str, ...]
    watermark_column: str = "updated_at"

    @property
    def fqn(self) -> str:
        return f"{self.schema}.{self.table}"


# Mirrors shared/SOURCE_CONTRACT.md. enrollments has no PK in the source; enrollment_id is the
# record key after dedupe.
SOURCE_TABLES: list[SourceTable] = [
    SourceTable("legacy_sis", "terms", ("term_id",)),
    SourceTable("legacy_sis", "programs", ("program_id",)),
    SourceTable("legacy_sis", "students", ("student_id",)),
    SourceTable("legacy_sis", "courses", ("course_id",)),
    SourceTable("legacy_sis", "sections", ("section_id",)),
    SourceTable("legacy_sis", "section_instructors", ("section_id", "employee_id")),
    SourceTable("legacy_sis", "enrollments", ("enrollment_id",)),
    SourceTable("legacy_sis", "grades", ("enrollment_id",)),
    SourceTable("legacy_sis", "applications", ("application_id",)),
    SourceTable("legacy_hr", "departments", ("department_id",)),
    SourceTable("legacy_hr", "positions", ("position_id",)),
    SourceTable("legacy_hr", "employees", ("employee_id",)),
    SourceTable("legacy_hr", "job_history", ("job_history_id",)),
    SourceTable("legacy_fin", "cost_centers", ("cost_center_id",)),
    SourceTable("legacy_fin", "gl_transactions", ("gl_txn_id",)),
    SourceTable("legacy_fin", "tuition_charges", ("charge_id",)),
    SourceTable("legacy_fin", "tuition_payments", ("payment_id",)),
]


def setup_logging() -> None:
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO"),
        format="%(asctime)sZ %(levelname)s %(name)s - %(message)s",
        datefmt="%Y-%m-%dT%H:%M:%S",
    )
    logging.Formatter.converter = time.gmtime  # UTC everywhere, matching the bash jobs
    logging.getLogger("snowflake.connector").setLevel(logging.WARNING)


def load_env() -> None:
    try:
        from dotenv import load_dotenv
    except ImportError:  # pragma: no cover
        return
    load_dotenv(override=False)


def require_env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise SystemExit(f"{name} is not set (see .env.example)")
    return value


def select_tables(names: list[str] | None) -> list[SourceTable]:
    if not names:
        return SOURCE_TABLES
    wanted = {n.lower() for n in names}
    picked = [t for t in SOURCE_TABLES if t.fqn in wanted or t.table in wanted]
    unknown = wanted - {t.fqn for t in picked} - {t.table for t in picked}
    if unknown:
        raise SystemExit(f"unknown table(s): {', '.join(sorted(unknown))}")
    return picked


# ---------------------------------------------------------------------------------------------
# Connections
# ---------------------------------------------------------------------------------------------
def pg_connect() -> Any:
    import psycopg

    return psycopg.connect(require_env("NEON_DATABASE_URL"), application_name="northfield-elt",
                           autocommit=False, options="-c timezone=UTC")


def _private_key_der() -> bytes:
    """Load the service user's PKCS#8 key from a file or from the env (GitHub secret)."""
    from cryptography.hazmat.primitives import serialization

    pem_text = os.environ.get("SNOWFLAKE_PRIVATE_KEY")
    path = os.environ.get("SNOWFLAKE_PRIVATE_KEY_PATH")
    if pem_text:
        pem = pem_text.replace("\\n", "\n").encode()
    elif path:
        pem = Path(path).expanduser().read_bytes()
    else:
        raise SystemExit("set SNOWFLAKE_PRIVATE_KEY_PATH or SNOWFLAKE_PRIVATE_KEY")
    passphrase = os.environ.get("SNOWFLAKE_PRIVATE_KEY_PASSPHRASE")
    key = serialization.load_pem_private_key(pem, password=passphrase.encode() if passphrase else None)
    return key.private_bytes(
        encoding=serialization.Encoding.DER,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )


def sf_connect() -> Any:
    import snowflake.connector

    return snowflake.connector.connect(
        account=require_env("SNOWFLAKE_ACCOUNT"),
        user=require_env("SNOWFLAKE_USER"),
        private_key=_private_key_der(),
        role=os.environ.get("SNOWFLAKE_ROLE", "NF_LOADER"),
        warehouse=os.environ.get("SNOWFLAKE_WAREHOUSE", "NF_WH"),
        database=RAW_DATABASE,
        schema=META_SCHEMA,
        application="northfield-elt",
        session_parameters={"QUERY_TAG": "northfield-elt", "TIMEZONE": "UTC"},
    )
