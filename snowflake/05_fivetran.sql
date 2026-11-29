-- =============================================================================================
-- 05_fivetran.sql — Phase 6: Fivetran as an alternative ingestion path (build-vs-buy comparison).
-- Fivetran lands the SAME Neon source into its own database, never touching NF_RAW, so both
-- pipelines can run side by side and be compared table for table.
--
--   NF_FIVETRAN                     owned by SYSADMIN; Fivetran creates one schema per source schema
--   NF_FIVETRAN_LOADER (role)       write-only landing for Fivetran (like NF_LOADER for our ELT)
--   SVC_NF_FIVETRAN (TYPE=SERVICE)  key-pair only; Fivetran holds the private key
--   NF_TRANSFORMER                  reads everything Fivetran lands; may create compat views
-- Warehouse: the shared NF_WH, so Fivetran's compute counts against the NF_MONTHLY_CAP monitor.
-- =============================================================================================
use role sysadmin;
create database if not exists nf_fivetran
    data_retention_time_in_days = 1
    comment = 'Northfield DP: Fivetran landing (Phase 6 comparison)';

use role useradmin;
create role if not exists nf_fivetran_loader comment = 'Fivetran: writes NF_FIVETRAN';
create user if not exists svc_nf_fivetran
    type = service
    default_role = nf_fivetran_loader
    default_warehouse = nf_wh
    comment = 'Fivetran destination (Phase 6)';
alter user svc_nf_fivetran set rsa_public_key = '<PASTE_SVC_NF_FIVETRAN_PUBLIC_KEY_BODY>';

use role securityadmin;
grant role nf_fivetran_loader to role sysadmin;
grant role nf_fivetran_loader to user svc_nf_fivetran;
grant usage on warehouse nf_wh to role nf_fivetran_loader;
-- Fivetran creates and owns its schemas (e.g. NEON_LEGACY_SIS) inside this database
grant usage, create schema, monitor on database nf_fivetran to role nf_fivetran_loader;

-- dbt reads Fivetran's landing and builds compat views in its own schemas there
grant usage, create schema on database nf_fivetran to role nf_transformer;
grant usage on future schemas in database nf_fivetran to role nf_transformer;
grant select on future tables in database nf_fivetran to role nf_transformer;
grant select on future views in database nf_fivetran to role nf_transformer;

show grants to role nf_fivetran_loader;
