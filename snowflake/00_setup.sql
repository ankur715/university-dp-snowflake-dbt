-- =============================================================================================
-- 00_setup.sql — warehouse, cost guardrails, databases, landing objects
-- Run once in a Snowsight worksheet, top to bottom. Idempotent (IF NOT EXISTS / OR REPLACE only
-- where safe). Requires ACCOUNTADMIN for the resource monitor; everything else runs as SYSADMIN.
-- =============================================================================================

-- ---------------------------------------------------------------------------------------------
-- 1. Cost guardrails: monthly credit cap. Notify at 50/80%, hard-suspend at 100%.
--    10 credits/month is far above what this project needs (a nightly run is ~0.01 credit).
-- ---------------------------------------------------------------------------------------------
use role accountadmin;

-- Platform-wide timezone rule: everything is UTC (source, RAW, marts, "today").
-- New Snowflake accounts default to America/Los_Angeles; pin it so CURRENT_DATE() in dbt and the
-- watermark comparisons never shift. No-op if the account is already UTC.
alter account set timezone = 'UTC';

create resource monitor if not exists nf_monthly_cap
    with credit_quota = 10
    frequency = monthly
    start_timestamp = immediately
    triggers
        on 50 percent do notify
        on 80 percent do notify
        on 100 percent do suspend_immediate;

-- ---------------------------------------------------------------------------------------------
-- 2. One X-Small warehouse for loading, dbt and ad-hoc work.
--    AUTO_SUSPEND = 60 s (billing is per second after the first minute).
--    STATEMENT_TIMEOUT stops a runaway query from burning credits.
-- ---------------------------------------------------------------------------------------------
use role sysadmin;

create warehouse if not exists nf_wh
    warehouse_size = 'XSMALL'
    auto_suspend = 60
    auto_resume = true
    initially_suspended = true
    statement_timeout_in_seconds = 900
    comment = 'Northfield DP: loads, dbt, ad hoc';

use role accountadmin;
alter warehouse nf_wh set resource_monitor = nf_monthly_cap;

-- ---------------------------------------------------------------------------------------------
-- 3. Databases
--    NF_RAW        landing zone, schemas mirror the source (append-only, VARCHAR columns)
--    NF_ANALYTICS  owned by dbt (staging / intermediate / marts / snapshots schemas)
--    Time Travel kept at 1 day to keep storage near zero (Standard edition default anyway).
-- ---------------------------------------------------------------------------------------------
use role sysadmin;

create database if not exists nf_raw
    data_retention_time_in_days = 1
    comment = 'Northfield DP: raw landing from the legacy source';
create schema if not exists nf_raw.legacy_sis;
create schema if not exists nf_raw.legacy_hr;
create schema if not exists nf_raw.legacy_fin;
create schema if not exists nf_raw.scorecard comment = 'College Scorecard API (ingestion/extract_api.py)';
create schema if not exists nf_raw.meta comment = 'Ingestion control: watermarks, load log, stage';

create database if not exists nf_analytics
    data_retention_time_in_days = 1
    comment = 'Northfield DP: dbt-managed models';

-- ---------------------------------------------------------------------------------------------
-- 4. Landing objects used by ingestion/load_snowflake.py
--    CSV with a header row, gzip'd by the extractor. PARSE_HEADER lets COPY match by column
--    name, so a new source column doesn't break the load (schema drift handled in Python).
--    '\N' = SQL NULL, '' stays an empty string (we want to see legacy blanks in RAW).
-- ---------------------------------------------------------------------------------------------
create file format if not exists nf_raw.meta.ff_csv_header_gz
    type = csv
    compression = gzip
    parse_header = true
    field_optionally_enclosed_by = '"'
    null_if = ('\\N')
    empty_field_as_null = false
    error_on_column_count_mismatch = false
    trim_space = false
    encoding = 'UTF8';

-- Internal stage, server-side encrypted (AES-256). Files are purged after a successful COPY.
create stage if not exists nf_raw.meta.landing
    file_format = nf_raw.meta.ff_csv_header_gz
    encryption = (type = 'SNOWFLAKE_SSE')
    comment = 'Extract files from ingestion/extract_postgres.py';

-- High watermark per source table. Advanced only after the COPY for that table succeeds.
create table if not exists nf_raw.meta.watermarks (
    source_schema   varchar not null,
    source_table    varchar not null,
    high_watermark  timestamp_tz not null,
    last_run_id     varchar,
    updated_at      timestamp_ltz default current_timestamp(),
    constraint pk_watermarks primary key (source_schema, source_table)
);

-- One row per table per run (extended into the Phase 3 run-log table).
create table if not exists nf_raw.meta.load_log (
    run_id          varchar not null,
    source_schema   varchar not null,
    source_table    varchar not null,
    file_name       varchar,
    rows_extracted  number,
    rows_loaded     number,
    window_start    timestamp_tz,
    window_end      timestamp_tz,
    status          varchar,          -- LOADED / SKIPPED_EMPTY / ALREADY_LOADED / FAILED
    error_message   varchar,
    started_at      timestamp_ltz,
    finished_at     timestamp_ltz default current_timestamp()
);

-- RAW tables themselves are created by the loader on first load (columns come from the source
-- extract, all VARCHAR, plus _source_file and _loaded_at). See load_snowflake.ensure_raw_table.

-- Sanity check
show warehouses like 'NF_WH';
show resource monitors like 'NF_MONTHLY_CAP';
