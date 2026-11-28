"""Incremental extract from the Neon legacy source to gzip'd CSV files + a run manifest.

Watermark logic per table:
    lower_bound = high_watermark (from NF_RAW.META.WATERMARKS) - lookback window
    select * from <table> where updated_at > lower_bound order by updated_at
The lookback (default 72 h) re-reads recent rows so late-arriving rows — committed today but
stamped with an older updated_at — are still caught. The overlap creates duplicates in RAW on
purpose; dbt staging keeps the latest row per primary key, so the end result is idempotent.

Watermarks are only *read* here. load_snowflake.py advances them after a successful COPY, so a
failed load is simply re-extracted next run.

Usage:
    python -m ingestion.extract_postgres                       # all tables, incremental
    python -m ingestion.extract_postgres --tables students enrollments
    python -m ingestion.extract_postgres --full-refresh        # ignore watermarks
    python -m ingestion.extract_postgres --no-snowflake --full-refresh   # extract only (no SF creds)
"""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import logging
import re
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from typing import Any

from ingestion.config import (
    DEFAULT_LOOKBACK_HOURS, LANDING_DIR, META_SCHEMA, NULL_MARKER, RAW_DATABASE, SourceTable,
    load_env, pg_connect, select_tables, setup_logging, sf_connect,
)

log = logging.getLogger("extract_postgres")
IDENT = re.compile(r"^[a-z_][a-z0-9_]*$")
FETCH_SIZE = 5000


def read_watermarks() -> dict[str, datetime]:
    with sf_connect() as conn, conn.cursor() as cur:
        cur.execute(
            f"select lower(source_schema), lower(source_table), high_watermark "
            f"from {RAW_DATABASE}.{META_SCHEMA}.watermarks"
        )
        return {f"{s}.{t}": hwm for s, t, hwm in cur.fetchall()}


def source_columns(conn: Any, t: SourceTable) -> list[str]:
    with conn.cursor() as cur:
        cur.execute(
            "select column_name from information_schema.columns "
            "where table_schema = %s and table_name = %s order by ordinal_position",
            (t.schema, t.table),
        )
        cols = [r[0] for r in cur.fetchall()]
    if not cols:
        raise RuntimeError(f"{t.fqn} not found in source")
    bad = [c for c in cols if not IDENT.match(c)]
    if bad:
        raise RuntimeError(f"{t.fqn}: unexpected column names {bad}")
    if t.watermark_column not in cols:
        raise RuntimeError(f"{t.fqn}: watermark column {t.watermark_column} missing")
    return cols


def to_text(v: Any) -> str:
    """Serialise a Postgres value for CSV. NULL -> \\N; '' stays ''."""
    if v is None:
        return NULL_MARKER
    if isinstance(v, datetime):
        return v.astimezone(timezone.utc).isoformat() if v.tzinfo else v.isoformat()
    if isinstance(v, date):
        return v.isoformat()
    if isinstance(v, Decimal):
        return format(v, "f")
    if isinstance(v, bool):
        return "true" if v else "false"
    return str(v)


def extract_table(conn: Any, t: SourceTable, lower_bound: datetime | None, run_id: str,
                  run_dir: Path) -> dict[str, Any]:
    from psycopg import sql

    cols = source_columns(conn, t)
    query = sql.SQL("select {cols} from {tbl}").format(
        cols=sql.SQL(", ").join(sql.Identifier(c) for c in cols),
        tbl=sql.Identifier(t.schema, t.table),
    )
    params: tuple[Any, ...] = ()
    if lower_bound is not None:
        query += sql.SQL(" where {wm} > %s").format(wm=sql.Identifier(t.watermark_column))
        params = (lower_bound,)
    query += sql.SQL(" order by {wm}").format(wm=sql.Identifier(t.watermark_column))

    file_name = f"{t.schema}__{t.table}__{run_id}.csv.gz"
    path = run_dir / file_name
    wm_idx = cols.index(t.watermark_column)
    rows, max_wm = 0, None
    # Server-side (named) cursor streams rows in batches: constant memory on the runner.
    with conn.cursor(name=f"extract_{t.table}") as cur, \
            gzip.open(path, "wt", newline="", encoding="utf-8") as fh:
        cur.itersize = FETCH_SIZE
        cur.execute(query, params)
        writer = csv.writer(fh, quoting=csv.QUOTE_MINIMAL)
        writer.writerow(cols)
        for rec in cur:
            writer.writerow([to_text(v) for v in rec])
            rows += 1
            wm = rec[wm_idx]
            if wm is not None and (max_wm is None or wm > max_wm):
                max_wm = wm
    conn.commit()  # end the read transaction that held the named cursor
    if rows == 0:
        path.unlink()
    log.info("%-32s %7d rows  window (%s, %s]", t.fqn, rows,
             lower_bound.isoformat() if lower_bound else "-inf",
             max_wm.isoformat() if max_wm else "-")
    return {
        "schema": t.schema,
        "table": t.table,
        "primary_key": list(t.primary_key),
        "columns": cols,
        "file": file_name if rows else None,
        "rows": rows,
        "window_start": lower_bound.isoformat() if lower_bound else None,
        "window_end": max_wm.isoformat() if max_wm else None,
    }


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--tables", nargs="*", help="schema.table or table names (default: all)")
    p.add_argument("--full-refresh", action="store_true", help="ignore watermarks")
    p.add_argument("--lookback-hours", type=int, default=DEFAULT_LOOKBACK_HOURS)
    p.add_argument("--no-snowflake", action="store_true",
                   help="don't read watermarks from Snowflake (implies --full-refresh)")
    args = p.parse_args()

    tables = select_tables(args.tables)
    run_id = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = LANDING_DIR / run_id
    run_dir.mkdir(parents=True, exist_ok=True)

    watermarks: dict[str, datetime] = {}
    if not (args.full_refresh or args.no_snowflake):
        watermarks = read_watermarks()
        log.info("read %d watermarks", len(watermarks))
    lookback = timedelta(hours=args.lookback_hours)

    entries = []
    with pg_connect() as conn:
        with conn.cursor() as cur:
            cur.execute("set time zone 'UTC'")
            cur.execute("set default_transaction_read_only = on")
        conn.commit()
        for t in tables:
            hwm = watermarks.get(t.fqn)
            entries.append(extract_table(conn, t, hwm - lookback if hwm else None, run_id,
                                         run_dir))

    manifest = {
        "run_id": run_id,
        "extracted_at": datetime.now(timezone.utc).isoformat(),
        "mode": "full" if not watermarks else "incremental",
        "lookback_hours": args.lookback_hours,
        "tables": entries,
    }
    (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=2))
    log.info("run %s: %d rows across %d tables -> %s", run_id,
             sum(e["rows"] for e in entries), len(entries), run_dir)


if __name__ == "__main__":
    main()
