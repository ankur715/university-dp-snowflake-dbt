"""Phase 6: expose Fivetran's typed tables in the same shape as our VARCHAR RAW tables.

Fivetran lands Neon `legacy_sis.students` as NF_FIVETRAN.<PREFIX>_LEGACY_SIS.STUDENTS with native
types (NUMBER, DATE, TIMESTAMP_TZ) plus `_fivetran_synced` / `_fivetran_deleted`. Our staging
models expect what ingestion/load_snowflake.py lands: every business column VARCHAR, plus
`_loaded_at` and `_source_file`. This script creates one view per table in
NF_FIVETRAN.COMPAT_LEGACY_{SIS,HR,FIN} that

  * casts every source column to VARCHAR in the extractor's text format (timestamps as ISO 8601
    UTC with microseconds, like extract_postgres.to_text), so the staging parsing is unchanged;
  * maps `_fivetran_synced` -> `_loaded_at` and a constant `_source_file`;
  * drops rows Fivetran marked deleted (none expected: the source never hard-deletes).

Then the unchanged dbt project runs on Fivetran data with only environment variables:

    DBT_RAW_DATABASE=NF_FIVETRAN DBT_RAW_SIS_SCHEMA=COMPAT_LEGACY_SIS \
    DBT_RAW_HR_SCHEMA=COMPAT_LEGACY_HR DBT_RAW_FIN_SCHEMA=COMPAT_LEGACY_FIN \
    DBT_CI_SCHEMA=fivetran_cmp dbt build --target ci

Usage (as SVC_NF_DBT / NF_TRANSFORMER, which owns schemas it creates in NF_FIVETRAN):
    python -m migration.fivetran_compat [--prefix NEON]
"""
from __future__ import annotations

import argparse
import logging
import os
import re

from ingestion.config import load_env, setup_logging, sf_connect

log = logging.getLogger("fivetran_compat")
DB = "NF_FIVETRAN"
DOMAINS = ("LEGACY_SIS", "LEGACY_HR", "LEGACY_FIN")
IDENT = re.compile(r"^[A-Z_][A-Z0-9_]*$")
TS_FORMAT = 'YYYY-MM-DD"T"HH24:MI:SS.FF6TZH:TZM'


def ident(name: str) -> str:
    if not IDENT.match(name):
        raise ValueError(f"unsafe identifier: {name!r}")
    return name


def cast_expr(column: str, data_type: str) -> str:
    col = ident(column)
    if data_type in ("TIMESTAMP_TZ", "TIMESTAMP_LTZ"):
        return f"to_varchar(convert_timezone('UTC', {col}), '{TS_FORMAT}') as {col}"
    if data_type == "TIMESTAMP_NTZ":
        return f"to_varchar({col}, 'YYYY-MM-DD\"T\"HH24:MI:SS.FF6') as {col}"
    if data_type == "DATE":
        return f"to_varchar({col}, 'YYYY-MM-DD') as {col}"
    return f"{col}::varchar as {col}"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--prefix", default="NEON", help="Fivetran destination schema prefix")
    args = parser.parse_args()
    load_env()
    setup_logging()
    # always the dbt service user (not the loader from .env): NF_TRANSFORMER reads NF_FIVETRAN
    os.environ["SNOWFLAKE_USER"] = os.environ.get("DBT_SNOWFLAKE_USER", "SVC_NF_DBT")
    os.environ["SNOWFLAKE_ROLE"] = "NF_TRANSFORMER"
    os.environ["SNOWFLAKE_PRIVATE_KEY_PATH"] = os.path.expanduser(
        os.environ.get("DBT_SNOWFLAKE_PRIVATE_KEY_PATH", "~/.snowflake/svc_nf_dbt.p8"))
    os.environ.pop("SNOWFLAKE_PRIVATE_KEY", None)

    with sf_connect() as conn, conn.cursor() as cur:
        for domain in DOMAINS:
            src_schema = ident(f"{args.prefix.upper()}_{domain}")
            compat = ident(f"COMPAT_{domain}")
            cur.execute(
                f"select table_name, column_name, data_type from {DB}.information_schema.columns "
                f"where table_schema = %s order by table_name, ordinal_position",
                (src_schema,),
            )
            tables: dict[str, list[tuple[str, str]]] = {}
            for table, column, data_type in cur.fetchall():
                tables.setdefault(table, []).append((column, data_type))
            if not tables:
                log.warning("%s.%s not found (has the Fivetran sync run?)", DB, src_schema)
                continue
            cur.execute(f"create schema if not exists {DB}.{compat} "
                        f"comment = 'Phase 6: Fivetran tables in the VARCHAR RAW shape'")
            for table, cols in tables.items():
                names = {c for c, _ in cols}
                business = [cast_expr(c, t) for c, t in cols if not c.startswith("_FIVETRAN_")]
                where = "where not coalesce(_fivetran_deleted, false)" \
                    if "_FIVETRAN_DELETED" in names else ""
                cur.execute(
                    f"create or replace view {DB}.{compat}.{ident(table)} as\n"
                    f"select\n    " + ",\n    ".join(business) + ",\n"
                    f"    'fivetran:{src_schema}.{table}' as _source_file,\n"
                    f"    _fivetran_synced::timestamp_ltz as _loaded_at\n"
                    f"from {DB}.{src_schema}.{ident(table)}\n{where}"
                )
                cur.execute(f"select count(*) from {DB}.{compat}.{ident(table)}")
                log.info("%s.%s.%s -> %s rows", DB, compat, table, cur.fetchone()[0])


if __name__ == "__main__":
    main()
