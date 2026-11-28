-- =============================================================================================
-- 02_masking.sql — column masking, row access policy, governance roles (Enterprise edition).
-- Run after 01_rbac.sql. Idempotent (CREATE ... IF NOT EXISTS / OR REPLACE where safe).
--
-- Design
--   * Policies live in their own database NF_GOVERNANCE (not in dbt-owned NF_ANALYTICS), owned by
--     SYSADMIN, so dbt can't drop or alter them. dbt only gets APPLY and re-attaches them after
--     every rebuild (macro apply_governance_policies, run as a post-hook on marts).
--   * Access is driven by roles, not users:
--       NF_PII_READER    sees raw email / birth date / salary   (granted to NF_TRANSFORMER)
--       NF_ALL_SCHOOLS   sees every row                          (granted to NF_REPORTER, NF_TRANSFORMER)
--       NF_REPORTER_SOE  example school-scoped analyst role: School of Engineering rows only,
--                        PII masked. In production one role per AD group (docs/security.md).
--   * IS_ROLE_IN_SESSION respects the role hierarchy. Note: it also counts SECONDARY roles. A user
--     with DEFAULT_SECONDARY_ROLES = ('ALL') who also holds NF_PII_READER sees unmasked data even
--     with a reporter primary role. That's intended for a person who holds both; to test a role
--     on its own, run USE SECONDARY ROLES NONE.
-- =============================================================================================

-- ---------------------------------------------------------------------------------------------
-- Roles
-- ---------------------------------------------------------------------------------------------
use role useradmin;
create role if not exists nf_pii_reader   comment = 'Unmasked PII (email, birth date, salary)';
create role if not exists nf_all_schools  comment = 'Row access: all schools/departments';
create role if not exists nf_reporter_soe comment = 'Analyst scoped to School of Engineering; PII masked';

use role securityadmin;
grant role nf_pii_reader   to role nf_transformer;
grant role nf_all_schools  to role nf_transformer;
grant role nf_all_schools  to role nf_reporter;
grant role nf_reporter_soe to role nf_transformer;   -- lets the dbt service user test the scope
grant role nf_pii_reader   to role sysadmin;
grant role nf_all_schools  to role sysadmin;
grant usage on warehouse nf_wh to role nf_reporter_soe;
grant usage on database nf_analytics to role nf_reporter_soe;

-- ---------------------------------------------------------------------------------------------
-- Governance database + scope mapping table
-- ---------------------------------------------------------------------------------------------
use role sysadmin;
create database if not exists nf_governance
    data_retention_time_in_days = 1
    comment = 'Northfield DP: masking / row access policies, network rules, monitoring';
create schema if not exists nf_governance.policies;

-- Which role may see which department's rows (in production fed from the IdP / AD groups).
create table if not exists nf_governance.policies.role_department_scope (
    role_name     varchar not null,
    department_id number  not null,
    comment       varchar
);

-- Seed: NF_REPORTER_SOE -> every School of Engineering department (from the HR source in RAW).
delete from nf_governance.policies.role_department_scope where role_name = 'NF_REPORTER_SOE';
insert into nf_governance.policies.role_department_scope (role_name, department_id, comment)
select distinct 'NF_REPORTER_SOE', try_to_number(department_id), 'SOE department ' || department_code
from nf_raw.legacy_hr.departments
where upper(trim(school_code)) = 'SOE';

-- ---------------------------------------------------------------------------------------------
-- Masking policies
-- ---------------------------------------------------------------------------------------------
create masking policy if not exists nf_governance.policies.mp_email as (val varchar)
returns varchar ->
    case
        when is_role_in_session('NF_PII_READER') then val
        when val is null then null
        else regexp_replace(val, '^[^@]+', '*****')          -- keep the domain for analysis
    end
    comment = 'Email: full for NF_PII_READER, otherwise *****@domain';

create masking policy if not exists nf_governance.policies.mp_birth_date as (val date)
returns date ->
    case
        when is_role_in_session('NF_PII_READER') then val
        else date_trunc('year', val)                          -- age bands still work
    end
    comment = 'Birth date: full for NF_PII_READER, otherwise January 1 of the birth year';

create masking policy if not exists nf_governance.policies.mp_pii_text as (val varchar)
returns varchar ->
    case when is_role_in_session('NF_PII_READER') then val else '***MASKED***' end
    comment = 'RAW free-text PII (all-VARCHAR landing tables)';

create masking policy if not exists nf_governance.policies.mp_salary_text as (val varchar)
returns varchar ->
    case when is_role_in_session('NF_PII_READER') then val else null end
    comment = 'Salary in RAW (VARCHAR): NULL unless NF_PII_READER';

-- ---------------------------------------------------------------------------------------------
-- Row access policy (attached by dbt to dim_student.program_department_id and
-- dim_course_section.department_id; facts are filtered through their joins)
-- ---------------------------------------------------------------------------------------------
create row access policy if not exists nf_governance.policies.rap_department_scope
as (dept_id number) returns boolean ->
    is_role_in_session('NF_ALL_SCHOOLS')
    or exists (
        select 1
        from nf_governance.policies.role_department_scope s
        where s.department_id = dept_id
          and is_role_in_session(s.role_name)
    )
    comment = 'All rows for NF_ALL_SCHOOLS; otherwise only departments mapped to an active role';

-- ---------------------------------------------------------------------------------------------
-- Let dbt (NF_TRANSFORMER) attach the policies to the tables it rebuilds
-- ---------------------------------------------------------------------------------------------
use role securityadmin;
grant usage on database nf_governance to role nf_transformer;
grant usage on schema nf_governance.policies to role nf_transformer;
grant apply on masking policy nf_governance.policies.mp_email      to role nf_transformer;
grant apply on masking policy nf_governance.policies.mp_birth_date to role nf_transformer;
grant apply on row access policy nf_governance.policies.rap_department_scope to role nf_transformer;

-- ---------------------------------------------------------------------------------------------
-- RAW PII: tables are append-only and never replaced, so policies are attached once, here.
-- (ACCOUNTADMIN holds APPLY MASKING POLICY on the account; the tables are owned by NF_LOADER.)
-- ---------------------------------------------------------------------------------------------
use role accountadmin;
alter table nf_raw.legacy_sis.students modify column email    set masking policy nf_governance.policies.mp_pii_text force;
alter table nf_raw.legacy_sis.students modify column birth_dt set masking policy nf_governance.policies.mp_pii_text force;
alter table nf_raw.legacy_hr.employees modify column email         set masking policy nf_governance.policies.mp_pii_text force;
alter table nf_raw.legacy_hr.employees modify column annual_salary set masking policy nf_governance.policies.mp_salary_text force;

-- Verify
select * from table(nf_governance.information_schema.policy_references(
    ref_entity_name => 'nf_raw.legacy_hr.employees', ref_entity_domain => 'table'));
