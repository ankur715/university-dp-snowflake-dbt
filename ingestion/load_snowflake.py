"""Load an extract run into Snowflake RAW: PUT -> COPY INTO -> advance watermark -> log.

Per table, in order:
  1. ensure NF_RAW.<SCHEMA>.<TABLE> exists (all VARCHAR + _SOURCE_FILE, _LOADED_AT) and add any
     new source columns (schema drift) with ALTER TABLE ... ADD COLUMN
  2. PUT the gzip'd CSV to the internal stage @NF_RAW.META.LANDING/<schema>/<table>/
  3. COPY INTO with MATCH_BY_COLUMN_NAME and PURGE = TRUE
  4. check rows_loaded == rows extracted
  5. MERGE the new high watermark (monotonic: greatest(old, new))
  6. append to META.LOAD_LOG

Idempotency: COPY's 64-day load metadata skips a file that was already loaded, and RAW is
append-only with dedupe in dbt, so re-running a run directory is safe.

Usage:
    python -m ingestion.load_snowflake                 # newest run in landing/
    python -m ingestion.load_snowflake --run-dir landing/20261127T020000Z
"""
from __future__ import annotations

import argparse
import json
import logging
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from ingestion.config import (
    FILE_FORMAT, LANDING_DIR, META_SCHEMA, RAW_DATABASE, STAGE, load_env, setup_logging,
    sf_connect,
)

log = logging.getLogger("load_snowflake")
IDENT = re.compile(r"^[a-z_][a-z0-9_]*$")
METADATA_COLUMNS = {"_source_file": "varchar", "_loaded_at": "timestamp_ltz"}


def latest_run_dir() -> Path:
    runs = sorted(p for p in LANDING_DIR.glob("*") if (p / "manifest.json").exists())
    if not runs:
        raise SystemExit(f"no extract runs found in {LANDING_DIR}")
    return runs[-1]


def q(ident: str) -> str:
    """Validate and upper-case an identifier (unquoted Snowflake identifiers are upper case)."""
    if not IDENT.match(ident):
        raise ValueError(f"unsafe identifier: {ident!r}")
    return ident.upper()


def ensure_raw_table(cur: Any, schema: str, table: str, columns: list[str]) -> None:
    fqn = f"{RAW_DATABASE}.{q(schema)}.{q(table)}"
    col_ddl = ",\n    ".join(f"{q(c)} varchar" for c in columns)
    meta_ddl = ",\n    ".join(f"{q(c)} {t}" for c, t in METADATA_COLUMNS.items())
    cur.execute(
        f"create table if not exists {fqn} (\n    {col_ddl},\n    {meta_ddl}\n) "
        f"comment = 'Append-only landing of {schema}.{table}; dedupe in dbt staging'"
    )
    cur.execute(
        f"select lower(column_name) from {RAW_DATABASE}.information_schema.columns "
        f"where table_schema = %s and table_name = %s",
        (q(schema), q(table)),
    )
    existing = {r[0] for r in cur.fetchall()}
    for c in columns:
        if c not in existing:
            log.warning("schema drift: adding column %s to %s", c, fqn)
            cur.execute(f"alter table {fqn} add column {q(c)} varchar")


def copy_file(cur: Any, schema: str, table: str, local_path: Path) -> tuple[str, int]:
    fqn = f"{RAW_DATABASE}.{q(schema)}.{q(table)}"
    stage_path = f"@{STAGE}/{schema}/{table}/"
    cur.execute(f"put 'file://{local_path.resolve().as_posix()}' '{stage_path}' "
                f"auto_compress = false overwrite = true")
    cur.execute(
        f"""
        copy into {fqn}
        from '{stage_path}'
        files = ('{local_path.name}')
        file_format = (format_name = '{FILE_FORMAT}')
        match_by_column_name = case_insensitive
        include_metadata = (_source_file = metadata$filename, _loaded_at = metadata$start_scan_time)
        on_error = abort_statement
        purge = true
        """
    )
    result = cur.fetchall()
    cols = [d[0].lower() for d in cur.description]
    if "rows_loaded" not in cols:
        # "Copy executed with 0 files processed." -> already loaded earlier (load metadata)
        return "ALREADY_LOADED", 0
    row = dict(zip(cols, result[0]))
    status = str(row.get("status", "")).upper()
    if status == "LOAD_SKIPPED":
        # Same file (name + checksum) loaded earlier: COPY load metadata protects against
        # duplicates. PURGE only removes files it loads, so clean up the re-PUT copy ourselves.
        cur.execute(f"remove '{stage_path}{local_path.name}'")
        return "ALREADY_LOADED", 0
    if status not in ("LOADED", "PARTIALLY_LOADED"):
        raise RuntimeError(f"COPY status {row.get('status')}: {row.get('first_error')}")
    return "LOADED", int(row["rows_loaded"])


def advance_watermark(cur: Any, schema: str, table: str, hwm: str, run_id: str) -> None:
    cur.execute(
        f"""
        merge into {RAW_DATABASE}.{META_SCHEMA}.watermarks t
        using (select %s as source_schema, %s as source_table,
                      to_timestamp_tz(%s) as high_watermark, %s as run_id) s
        on t.source_schema = s.source_schema and t.source_table = s.source_table
        when matched then update set
            high_watermark = greatest(t.high_watermark, s.high_watermark),
            last_run_id = s.run_id,
            updated_at = current_timestamp()
        when not matched then insert (source_schema, source_table, high_watermark, last_run_id)
            values (s.source_schema, s.source_table, s.high_watermark, s.run_id)
        """,
        (schema, table, hwm, run_id),
    )


def log_load(cur: Any, run_id: str, e: dict[str, Any], status: str, loaded: int,
             started: datetime, error: str | None = None) -> None:
    cur.execute(
        f"""
        insert into {RAW_DATABASE}.{META_SCHEMA}.load_log
            (run_id, source_schema, source_table, file_name, rows_extracted, rows_loaded,
             window_start, window_end, status, error_message, started_at)
        select %s, %s, %s, %s, %s, %s, to_timestamp_tz(%s), to_timestamp_tz(%s), %s, %s,
               to_timestamp_ltz(%s)
        """,
        (run_id, e["schema"], e["table"], e["file"], e["rows"], loaded, e["window_start"],
         e["window_end"], status, (error or "")[:4000] or None, started.isoformat()),
    )


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--run-dir", type=Path, help="extract run directory (default: newest)")
    args = p.parse_args()

    run_dir = args.run_dir or latest_run_dir()
    manifest = json.loads((run_dir / "manifest.json").read_text())
    run_id = manifest["run_id"]
    log.info("loading run %s (%s) from %s", run_id, manifest["mode"], run_dir)

    failures = 0
    with sf_connect() as conn, conn.cursor() as cur:
        for e in manifest["tables"]:
            started = datetime.now(timezone.utc)
            name = f"{e['schema']}.{e['table']}"
            if e["rows"] == 0:
                log_load(cur, run_id, e, "SKIPPED_EMPTY", 0, started)
                log.info("%-32s skipped (no changes)", name)
                continue
            try:
                ensure_raw_table(cur, e["schema"], e["table"], e["columns"])
                status, loaded = copy_file(cur, e["schema"], e["table"], run_dir / e["file"])
                if status == "LOADED" and loaded != e["rows"]:
                    raise RuntimeError(f"row count mismatch: extracted {e['rows']}, "
                                       f"loaded {loaded}")
                advance_watermark(cur, e["schema"], e["table"], e["window_end"], run_id)
                log_load(cur, run_id, e, status, loaded, started)
                log.info("%-32s %-14s %7d rows  hwm=%s", name, status, loaded, e["window_end"])
            except Exception as exc:  # keep going; failed tables re-extract next run
                failures += 1
                log.exception("%s failed", name)
                try:
                    log_load(cur, run_id, e, "FAILED", 0, started, str(exc))
                except Exception:  # pragma: no cover - logging must not mask the real error
                    log.exception("could not write load_log for %s", name)
    if failures:
        log.error("%d table(s) failed", failures)
        sys.exit(1)
    log.info("run %s loaded", run_id)


if __name__ == "__main__":
    main()
