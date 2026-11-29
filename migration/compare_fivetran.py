"""Phase 6: compare the dbt build on Fivetran data with the same build on our ELT's RAW.

Both sides are the unchanged dbt project, built at the same moment with `--target ci`:
  NF_ANALYTICS.NFRAW_CMP_*      sources = NF_RAW (watermark extract + COPY INTO)
  NF_ANALYTICS.FIVETRAN_CMP_*   sources = NF_FIVETRAN.COMPAT_* (migration/fivetran_compat.py)

For every staging view and mart table it reports the row counts and a full-row set difference
in both directions (`select * exclude (...) minus ...`). Excluded columns are load metadata that
legitimately differ between the two loaders: _loaded_at / _source_file and the snapshot
timestamps (valid_from / valid_to / dbt_*), which record *when* each build ran.

student_key is also build-specific: it hashes dbt_scd_id, which the snapshot derives from its run
time. So instead of comparing the key itself, every student_key is resolved through that side's
own dim_student to (student_id, is_current), which proves both builds point each fact row at the
same student version.

Writes reconciliation/fivetran_comparison.csv and prints a summary; exits 1 on any mismatch.

    python -m migration.compare_fivetran
"""
from __future__ import annotations

import csv
import logging
import os
import sys
from pathlib import Path

from ingestion.config import load_env, setup_logging, sf_connect

log = logging.getLogger("compare_fivetran")
DB = "NF_ANALYTICS"
SIDES = ("NFRAW_CMP", "FIVETRAN_CMP")
LAYERS = ("STAGING", "MARTS")
METADATA = {"_LOADED_AT", "_SOURCE_FILE", "VALID_FROM", "VALID_TO",
            "DBT_SCD_ID", "DBT_UPDATED_AT", "DBT_VALID_FROM", "DBT_VALID_TO"}
OUT = Path(__file__).resolve().parents[1] / "reconciliation" / "fivetran_comparison.csv"


def main() -> int:
    load_env()
    setup_logging()
    os.environ["SNOWFLAKE_USER"] = os.environ.get("DBT_SNOWFLAKE_USER", "SVC_NF_DBT")
    os.environ["SNOWFLAKE_ROLE"] = "NF_TRANSFORMER"
    os.environ["SNOWFLAKE_PRIVATE_KEY_PATH"] = os.path.expanduser(
        os.environ.get("DBT_SNOWFLAKE_PRIVATE_KEY_PATH", "~/.snowflake/svc_nf_dbt.p8"))
    os.environ.pop("SNOWFLAKE_PRIVATE_KEY", None)

    rows: list[dict] = []
    with sf_connect() as conn, conn.cursor() as cur:
        for layer in LAYERS:
            a, b = (f"{side}_{layer}" for side in SIDES)
            cur.execute(
                f"select table_name, column_name from {DB}.information_schema.columns "
                f"where table_schema = %s order by table_name, ordinal_position", (a,))
            tables: dict[str, list[str]] = {}
            for table, column in cur.fetchall():
                tables.setdefault(table, []).append(column)
            for table, cols in tables.items():
                if table.startswith("STG_SCORECARD") or table == "DIM_PEER_INSTITUTION":
                    continue   # API data, read from NF_RAW by both sides
                excl = [c for c in cols if c in METADATA]
                if "STUDENT_KEY" in cols:
                    excl.append("STUDENT_KEY")
                ex = f" exclude ({', '.join(excl)})" if excl else ""

                def rel(schema: str) -> str:
                    if "STUDENT_KEY" not in cols or table == "DIM_STUDENT":
                        return f"{DB}.{schema}.{table}"
                    return (f"(select t.*, d.student_id as resolved_student_id,"
                            f" d.is_current as resolved_is_current"
                            f" from {DB}.{schema}.{table} t left join {DB}.{schema}.dim_student d"
                            f" on d.student_key = t.student_key)")

                fa, fb = rel(a), rel(b)
                cur.execute(
                    f"select (select count(*) from {fa}), (select count(*) from {fb}),"
                    f" (select count(*) from (select *{ex} from {fa} minus select *{ex} from {fb})),"
                    f" (select count(*) from (select *{ex} from {fb} minus select *{ex} from {fa}))")
                n_a, n_b, only_a, only_b = cur.fetchone()
                status = "MATCH" if n_a == n_b and only_a == 0 and only_b == 0 else "MISMATCH"
                rows.append({"layer": layer.lower(), "model": table.lower(), "rows_nf_raw": n_a,
                             "rows_fivetran": n_b, "only_in_nf_raw": only_a,
                             "only_in_fivetran": only_b, "excluded_columns": " ".join(excl).lower(),
                             "status": status})
                log.info("%-8s %-40s %7s %7s  -%s +%s  %s", layer.lower(), table.lower(),
                         n_a, n_b, only_a, only_b, status)

    OUT.parent.mkdir(exist_ok=True)
    with OUT.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    bad = [r for r in rows if r["status"] != "MATCH"]
    log.info("%d models compared: %d MATCH, %d MISMATCH -> %s",
             len(rows), len(rows) - len(bad), len(bad), OUT)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
