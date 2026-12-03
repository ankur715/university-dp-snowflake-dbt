-- Northfield: end-of-project teardown (run in Snowsight as ACCOUNTADMIN).
-- Stops all compute and removes the Phase 6 Fivetran trial objects. Keeps the data platform
-- (NF_RAW, NF_ANALYTICS, NF_GOVERNANCE, roles, service users) so the project can be resumed or
-- demoed, and storage at this size costs cents per month.
-- Dropped objects stay recoverable for 1 day (Time Travel): `undrop database nf_fivetran;`

use role accountadmin;

-- 1. Phase 6 Fivetran trial: its landing database, role and service user
drop database if exists nf_fivetran;
drop user if exists svc_nf_fivetran;
drop role if exists nf_fivetran_loader;

-- 2. Compute: suspend and stop anything (dbt, loads, Snowsight) from waking the warehouse
alter warehouse nf_wh set auto_resume = false;   -- the suspend is the last statement below

-- 3. Background work: the monitoring alert is already suspended; confirm nothing else runs
alter alert if exists nf_governance.monitoring.alert_raw_stale suspend;
show tasks in account;           -- expect none
show alerts in account;          -- expect state = suspended

-- 4. Optional: freeze the service users too (reversible with disabled = false)
-- alter user svc_nf_loader set disabled = true;
-- alter user svc_nf_dbt    set disabled = true;

-- Last, because it errors (harmlessly) if NF_WH is already suspended, which is likely
alter warehouse nf_wh suspend;

-- ── Resume later ────────────────────────────────────────────────────────────────
-- alter warehouse nf_wh set auto_resume = true;
-- alter user svc_nf_loader set disabled = false;  alter user svc_nf_dbt set disabled = false;
-- gh variable set DBT_CI_ENABLED --body true; gh workflow enable elt-incremental; gh workflow enable legacy-nightly
-- Fivetran: re-run 05_fivetran.sql and `alter role fivetran_reader login` in Neon.

-- ── Delete everything instead (irreversible after Time Travel) ──────────────────
-- drop database if exists nf_analytics;  drop database if exists nf_raw;  drop database if exists nf_governance;
-- drop warehouse if exists nf_wh;        drop resource monitor if exists nf_monthly_cap;
-- drop user if exists svc_nf_loader;     drop user if exists svc_nf_dbt;
-- drop role if exists nf_reporter_soe;   drop role if exists nf_all_schools;  drop role if exists nf_pii_reader;
-- drop role if exists nf_reporter;       drop role if exists nf_transformer;  drop role if exists nf_loader;
