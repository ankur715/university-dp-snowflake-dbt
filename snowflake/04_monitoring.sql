-- =============================================================================================
-- 04_monitoring.sql — observability views + a (suspended) freshness alert.
--   NF_GOVERNANCE.MONITORING.V_LOAD_HEALTH            last load per RAW table, hours since, status
--   NF_GOVERNANCE.MONITORING.V_LOAD_FAILURES_7D       failed loads, newest first
--   NF_GOVERNANCE.MONITORING.V_WAREHOUSE_CREDITS_DAILY credits per day for NF_WH (ACCOUNT_USAGE, ~3h lag)
--   NF_GOVERNANCE.MONITORING.V_SLOWEST_QUERIES_7D     top 20 queries by elapsed time on NF_WH
--   NF_GOVERNANCE.MONITORING.ALERT_EVENTS             written by ALERT_RAW_STALE when it fires
-- dbt writes its own run log to <db>.<observability schema>.DBT_RUN_LOG (on-run-end hook).
-- =============================================================================================
use role accountadmin;
grant imported privileges on database snowflake to role sysadmin;   -- ACCOUNT_USAGE views
grant execute alert on account to role sysadmin;
grant execute managed alert on account to role sysadmin;            -- serverless alerts

use role sysadmin;
create schema if not exists nf_governance.monitoring;

create or replace view nf_governance.monitoring.v_load_health as
with ranked as (
    select
        source_schema, source_table, status, rows_loaded, finished_at,
        row_number() over (partition by source_schema, source_table order by finished_at desc) as rn,
        max(iff(status in ('LOADED', 'ALREADY_LOADED', 'SKIPPED_EMPTY'), finished_at, null))
            over (partition by source_schema, source_table)                                   as last_ok_at
    from nf_raw.meta.load_log
)
select
    source_schema,
    source_table,
    status                                                    as last_status,
    finished_at                                               as last_attempt_at,
    last_ok_at,
    round(datediff('minute', last_ok_at, current_timestamp()) / 60, 1) as hours_since_ok,
    case
        when last_ok_at is null then 'NEVER_LOADED'
        when datediff('hour', last_ok_at, current_timestamp()) >= 50 then 'ERROR'   -- = dbt error_after
        when datediff('hour', last_ok_at, current_timestamp()) >= 26 then 'WARN'    -- = dbt warn_after
        else 'OK'
    end                                                       as freshness_state
from ranked
where rn = 1;

create or replace view nf_governance.monitoring.v_load_failures_7d as
select run_id, source_schema, source_table, file_name, rows_extracted, error_message, finished_at
from nf_raw.meta.load_log
where status = 'FAILED'
  and finished_at >= dateadd('day', -7, current_timestamp())
order by finished_at desc;

create or replace view nf_governance.monitoring.v_warehouse_credits_daily as
select
    to_date(start_time)                 as usage_date,
    warehouse_name,
    round(sum(credits_used), 4)         as credits_used,
    round(sum(credits_used_compute), 4) as credits_compute,
    round(sum(credits_used_cloud_services), 4) as credits_cloud_services
from snowflake.account_usage.warehouse_metering_history
where warehouse_name = 'NF_WH'
  and start_time >= dateadd('day', -30, current_timestamp())
group by 1, 2
order by 1 desc;

create or replace view nf_governance.monitoring.v_slowest_queries_7d as
select
    query_id, user_name, role_name, query_type,
    round(total_elapsed_time / 1000, 1) as elapsed_s,
    bytes_scanned, rows_produced, start_time,
    left(query_text, 200)               as query_text_200
from snowflake.account_usage.query_history
where warehouse_name = 'NF_WH'
  and start_time >= dateadd('day', -7, current_timestamp())
order by total_elapsed_time desc
limit 20;

-- ---------------------------------------------------------------------------------------------
-- Alert: fires when any RAW table is stale past the warn threshold. Serverless (no warehouse),
-- hourly. Left SUSPENDED (no cost); ALTER ALERT ... RESUME to enable. The action writes an
-- event row; swap in SYSTEM$SEND_EMAIL once a notification integration with a verified
-- recipient exists.
-- ---------------------------------------------------------------------------------------------
create table if not exists nf_governance.monitoring.alert_events (
    alert_name  varchar,
    fired_at    timestamp_ltz default current_timestamp(),
    detail      varchar
);

create or replace alert nf_governance.monitoring.alert_raw_stale
    schedule = '60 minute'
    if (exists (
        select 1 from nf_governance.monitoring.v_load_health
        where freshness_state in ('WARN', 'ERROR', 'NEVER_LOADED')
    ))
    then
        insert into nf_governance.monitoring.alert_events (alert_name, detail)
        select 'ALERT_RAW_STALE',
               listagg(source_schema || '.' || source_table || '=' || freshness_state, ', ')
        from nf_governance.monitoring.v_load_health
        where freshness_state in ('WARN', 'ERROR', 'NEVER_LOADED');
-- alter alert nf_governance.monitoring.alert_raw_stale resume;

-- Read access for engineers
use role securityadmin;
grant usage on schema nf_governance.monitoring to role nf_transformer;
grant select on all views in schema nf_governance.monitoring to role nf_transformer;
grant select on future views in schema nf_governance.monitoring to role nf_transformer;
grant select on table nf_governance.monitoring.alert_events to role nf_transformer;

use role sysadmin;
select * from nf_governance.monitoring.v_load_health order by source_schema, source_table;
