-- =============================================================================================
-- 00_rpt_schema.sql — the legacy reporting mart (what DataStage + Oracle built every night).
-- Lives next to the source in Neon, schema legacy_rpt. Rebuilt by full refresh: no history,
-- no surrogate keys, no tests — exactly the gaps the Snowflake + dbt platform closes.
-- Idempotent: safe to run before every job.
--
-- Oracle equivalents: schema = Oracle user/schema; bigserial = NUMBER + SEQUENCE (or 12c
-- IDENTITY); timestamptz = TIMESTAMP WITH TIME ZONE; text = CLOB/VARCHAR2(4000).
-- =============================================================================================
create schema if not exists legacy_rpt;

-- Batch control table: one row per job run. Downstream jobs check it for today's SUCCESS.
create table if not exists legacy_rpt.job_runs (
    run_id         bigserial primary key,
    job_name       varchar(60)  not null,
    business_date  date         not null,
    status         varchar(10)  not null,      -- RUNNING / SUCCESS / FAILED
    rows_written   bigint,
    attempt        integer      not null default 1,
    host           varchar(100),
    message        text,
    started_at     timestamptz  not null default now(),
    ended_at       timestamptz
);
create index if not exists ix_job_runs_job_date on legacy_rpt.job_runs (job_name, business_date);

-- Enrollment detail as the legacy report saw it.
create table if not exists legacy_rpt.rpt_enrollment (
    enrollment_id        integer,
    student_id           integer,
    section_id           integer,
    term_id              varchar(6),
    enroll_status        varchar(12),
    credits_attempted    numeric(4,1),
    grade_letter         varchar(3),
    grade_points_legacy  numeric(3,2),
    quality_points       numeric(6,2),
    gpa_credits          numeric(4,1),
    refreshed_at         timestamptz
);

-- Term-level summary that the registrar's office actually consumed.
create table if not exists legacy_rpt.rpt_term_summary (
    term_id            varchar(6),
    enrollment_rows    bigint,
    student_headcount  bigint,
    credits_attempted  numeric(10,1),
    credits_earned     numeric(10,1),
    gpa_credits        numeric(10,1),
    quality_points     numeric(12,2),
    term_gpa           numeric(4,2),
    refreshed_at       timestamptz
);

-- Current student/major snapshot. The legacy mart kept NO major history (overwritten nightly).
create table if not exists legacy_rpt.rpt_student_current (
    student_id      integer,
    student_number  varchar(10),
    student_status  varchar(20),
    program_id      integer,
    program_code    varchar(12),
    program_name    varchar(100),
    refreshed_at    timestamptz
);
