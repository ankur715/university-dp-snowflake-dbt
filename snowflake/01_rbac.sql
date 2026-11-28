-- =============================================================================================
-- 01_rbac.sql — functional roles, service users (key-pair), grants
-- Run after 00_setup.sql. Uses USERADMIN for roles/users and SECURITYADMIN for grants, following
-- Snowflake's separation of duties.
--
-- Role hierarchy (all roll up to SYSADMIN so admins can manage what the roles create):
--
--   SYSADMIN
--     ├── NF_LOADER       write NF_RAW (landing), read/write NF_RAW.META
--     ├── NF_TRANSFORMER  read NF_RAW, create/own everything in NF_ANALYTICS (dbt)
--     │     └── NF_REPORTER   read marts (granted by dbt `grants` config)
--
-- In a university this maps to AD/Entra groups via SCIM (Phase 3 docs/security.md):
--   AD "DW-Engineers" → NF_TRANSFORMER, AD "DW-Analysts" → NF_REPORTER.
-- =============================================================================================

use role useradmin;

create role if not exists nf_loader      comment = 'Ingestion: writes NF_RAW';
create role if not exists nf_transformer comment = 'dbt: reads NF_RAW, owns NF_ANALYTICS';
create role if not exists nf_reporter    comment = 'BI / analysts: reads marts';

-- ---------------------------------------------------------------------------------------------
-- Service users. TYPE = SERVICE: no password, no MFA prompts, key-pair only (Snowflake is
-- retiring single-factor password sign-in for service accounts).
-- Generate keys locally first (see docs/runbook.md), then paste the PUBLIC key body
-- (no BEGIN/END lines, no newlines) below.
-- ---------------------------------------------------------------------------------------------
create user if not exists svc_nf_loader
    type = service
    default_role = nf_loader
    default_warehouse = nf_wh
    default_namespace = nf_raw.meta
    comment = 'GitHub Actions: extract/load';

create user if not exists svc_nf_dbt
    type = service
    default_role = nf_transformer
    default_warehouse = nf_wh
    default_namespace = nf_analytics.public
    comment = 'dbt Cloud jobs + CI';

alter user svc_nf_loader set rsa_public_key = '<PASTE_SVC_NF_LOADER_PUBLIC_KEY_BODY>';
alter user svc_nf_dbt    set rsa_public_key = '<PASTE_SVC_NF_DBT_PUBLIC_KEY_BODY>';

use role securityadmin;

grant role nf_loader      to role sysadmin;
grant role nf_transformer to role sysadmin;
grant role nf_reporter    to role nf_transformer;

grant role nf_loader      to user svc_nf_loader;
grant role nf_transformer to user svc_nf_dbt;

-- Your own (human) user — whoever runs this script — for Snowsight work and verification:
-- (GRANT ROLE ... TO USER doesn't accept IDENTIFIER(), so build the statement dynamically)
set grant_transformer = 'grant role nf_transformer to user "' || current_user() || '"';
set grant_loader      = 'grant role nf_loader to user "' || current_user() || '"';
execute immediate $grant_transformer;
execute immediate $grant_loader;

-- ---------------------------------------------------------------------------------------------
-- Warehouse
-- ---------------------------------------------------------------------------------------------
grant usage on warehouse nf_wh to role nf_loader;
grant usage on warehouse nf_wh to role nf_transformer;
grant usage on warehouse nf_wh to role nf_reporter;

-- ---------------------------------------------------------------------------------------------
-- NF_LOADER: create + append in landing schemas, control tables, stage
-- ---------------------------------------------------------------------------------------------
grant usage on database nf_raw to role nf_loader;
grant usage, create table on schema nf_raw.legacy_sis to role nf_loader;
grant usage, create table on schema nf_raw.legacy_hr  to role nf_loader;
grant usage, create table on schema nf_raw.legacy_fin to role nf_loader;
grant usage, create table on schema nf_raw.scorecard  to role nf_loader;
grant usage on schema nf_raw.meta to role nf_loader;
grant select, insert, update on table nf_raw.meta.watermarks to role nf_loader;
grant select, insert         on table nf_raw.meta.load_log   to role nf_loader;
grant read, write on stage nf_raw.meta.landing to role nf_loader;
grant usage on file format nf_raw.meta.ff_csv_header_gz to role nf_loader;

-- ---------------------------------------------------------------------------------------------
-- NF_TRANSFORMER: read everything in NF_RAW (incl. tables the loader creates later)
-- Future grants at schema level so loader-owned tables are readable the moment they appear.
-- ---------------------------------------------------------------------------------------------
grant usage on database nf_raw to role nf_transformer;
grant usage on schema nf_raw.legacy_sis to role nf_transformer;
grant usage on schema nf_raw.legacy_hr  to role nf_transformer;
grant usage on schema nf_raw.legacy_fin to role nf_transformer;
grant usage on schema nf_raw.scorecard  to role nf_transformer;
grant usage on schema nf_raw.meta       to role nf_transformer;

grant select on all tables    in schema nf_raw.legacy_sis to role nf_transformer;
grant select on all tables    in schema nf_raw.legacy_hr  to role nf_transformer;
grant select on all tables    in schema nf_raw.legacy_fin to role nf_transformer;
grant select on all tables    in schema nf_raw.meta       to role nf_transformer;
grant select on future tables in schema nf_raw.legacy_sis to role nf_transformer;
grant select on future tables in schema nf_raw.legacy_hr  to role nf_transformer;
grant select on future tables in schema nf_raw.legacy_fin to role nf_transformer;
grant select on future tables in schema nf_raw.scorecard  to role nf_transformer;
grant select on future tables in schema nf_raw.meta       to role nf_transformer;

-- dbt creates and owns its schemas in NF_ANALYTICS
grant usage, create schema on database nf_analytics to role nf_transformer;

-- ---------------------------------------------------------------------------------------------
-- NF_REPORTER: usage on NF_ANALYTICS; schema usage + SELECT on marts are granted by dbt
-- (`+grants` in dbt_project.yml and the on-run-end hook), so only built, tested marts are exposed.
-- ---------------------------------------------------------------------------------------------
grant usage on database nf_analytics to role nf_reporter;

-- Verify
show grants to role nf_loader;
show grants to role nf_transformer;
