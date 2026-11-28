-- Northfield University legacy source (Neon Postgres).
-- Mimics an on-prem Oracle/SQL Server estate: loose typing, missing constraints, cross-schema
-- references without foreign keys. Every table carries updated_at (the incremental watermark).
--
-- Keep in sync with shared/SOURCE_CONTRACT.md — sibling repos depend on it.
--
-- Dialect notes:
--   timestamptz        Oracle: TIMESTAMP WITH TIME ZONE      SQL Server: DATETIMEOFFSET
--   varchar(n)         Oracle: VARCHAR2(n)                   SQL Server: VARCHAR(n)/NVARCHAR(n)
--   numeric(p,s)       Oracle: NUMBER(p,s)                   SQL Server: DECIMAL(p,s)
--   char(1) 'Y'/'N'    the classic Oracle boolean (Oracle had no BOOLEAN column type before 23ai)

drop schema if exists legacy_sis cascade;
drop schema if exists legacy_hr cascade;
drop schema if exists legacy_fin cascade;

create schema legacy_hr;
create schema legacy_sis;
create schema legacy_fin;

-- =============================================================================================
-- HR
-- =============================================================================================
create table legacy_hr.departments (
    department_id        integer primary key,
    department_code      varchar(10) not null,
    department_name      varchar(100),
    school_code          varchar(10),
    school_name          varchar(100),
    parent_department_id integer,               -- self reference, no FK (school-level rollup)
    is_academic          char(1),               -- 'Y' / 'N'
    updated_at           timestamptz not null
);

create table legacy_hr.positions (
    position_id    integer primary key,
    position_code  varchar(10),
    position_title varchar(100),
    job_family     varchar(30),
    is_faculty     char(1),
    updated_at     timestamptz not null
);

create table legacy_hr.employees (
    employee_id      integer primary key,
    employee_number  varchar(12),
    first_name       varchar(50),
    last_name        varchar(50),
    email            varchar(120),
    hire_date        date,
    termination_date date,                      -- a few are earlier than hire_date (bad data)
    department_id    integer,                   -- current department (overwritten on transfer)
    position_id      integer,                   -- current position (overwritten on promotion)
    employment_type  varchar(20),               -- 'FT' / 'PT' / 'Adjunct', inconsistent casing
    annual_salary    numeric(12,2),             -- sensitive
    updated_at       timestamptz not null
);

create table legacy_hr.job_history (
    job_history_id integer primary key,
    employee_id    integer,
    department_id  integer,
    position_id    integer,
    effective_date date,
    end_date       date,                        -- null = current assignment
    change_reason  varchar(40),
    updated_at     timestamptz not null
);

-- =============================================================================================
-- SIS
-- =============================================================================================
create table legacy_sis.terms (
    term_id       varchar(6) primary key,       -- e.g. FA2025, SP2026
    term_name     varchar(30),
    academic_year varchar(9),                   -- e.g. 2025-2026
    term_season   varchar(10),
    start_date    date,
    end_date      date,
    census_date   date,
    updated_at    timestamptz not null
);

create table legacy_sis.programs (
    program_id    integer primary key,
    program_code  varchar(12),
    program_name  varchar(100),
    degree_level  varchar(10),                  -- BS / BA / MS / MBA, inconsistent casing
    department_id integer,                      -- -> legacy_hr.departments (no FK)
    is_active     char(1),
    updated_at    timestamptz not null
);

create table legacy_sis.students (
    student_id     integer primary key,
    student_number varchar(10),                 -- 'N' + 7 digits, sometimes lower case / padded
    first_name     varchar(50),
    last_name      varchar(50),
    preferred_name varchar(50),
    email          varchar(120),
    birth_dt       varchar(20),                 -- free text! mixed formats + invalid values
    gender         varchar(10),                 -- M/F/X/U, m/f, 'Male', null
    residency      varchar(20),                 -- IN_STATE / OUT_OF_STATE / INTERNATIONAL (messy)
    program_id     integer,                     -- current major (overwritten on change; ~0.5% orphan)
    admit_term_id  varchar(6),
    student_status varchar(20),
    created_at     timestamptz,
    updated_at     timestamptz not null
);

create table legacy_sis.courses (
    course_id     integer primary key,
    subject_code  varchar(6),
    course_number varchar(6),
    course_title  varchar(100),
    credit_hours  numeric(3,1),
    department_id integer,
    course_level  varchar(10),                  -- LOWER / UPPER / GRAD
    updated_at    timestamptz not null
);

create table legacy_sis.sections (
    section_id            integer primary key,
    course_id             integer,
    term_id               varchar(6),
    section_number        varchar(4),           -- '001', '1', '01' (unpadded in places)
    primary_instructor_id integer,              -- -> legacy_hr.employees; sometimes null
    modality              varchar(12),          -- In-Person / ONLINE / hybrid ...
    capacity              integer,
    updated_at            timestamptz not null
);

create table legacy_sis.section_instructors (
    section_id      integer not null,
    employee_id     integer not null,
    instructor_role varchar(12),                -- PRIMARY / CO
    allocation_pct  numeric(5,2),               -- sums to 100 per section
    updated_at      timestamptz not null,
    primary key (section_id, employee_id)
);

-- NOTE: no primary key on purpose. The legacy registration app double-posts some rows
-- (exact duplicates), and re-enrolment after a drop creates a second enrollment_id for the
-- same student + section.
create table legacy_sis.enrollments (
    enrollment_id     integer not null,
    student_id        integer,
    section_id        integer,
    term_id           varchar(6),               -- denormalised copy of sections.term_id; ~2% null
    enroll_status     varchar(12),              -- ENROLLED/Enrolled/ENR, DROPPED/DRP, WITHDRAWN/W, COMPLETED/CMP
    enroll_date       date,
    status_date       date,
    credits_attempted numeric(3,1),             -- sometimes null (fall back to course credit_hours)
    updated_at        timestamptz not null
);
create index ix_enrollments_updated_at on legacy_sis.enrollments (updated_at);

create table legacy_sis.grades (
    enrollment_id integer primary key,
    grade_letter  varchar(3),                   -- 'A-', 'b+', ' B ' ...
    grade_points  numeric(3,2),                 -- legacy-computed, ~1% wrong; do not trust
    posted_at     timestamptz,
    updated_at    timestamptz not null
);

create table legacy_sis.applications (
    application_id      integer primary key,
    applicant_email     varchar(120),
    first_name          varchar(50),
    last_name           varchar(50),
    program_id          integer,
    term_id             varchar(6),             -- intended entry term
    application_date    date,
    admit_date          date,
    deposit_date        date,
    enrolled_student_id integer,                -- set when the applicant matriculates
    application_status  varchar(12),            -- APPLIED / ADMITTED / DENIED / DEPOSITED / ENROLLED / WITHDRAWN
    updated_at          timestamptz not null
);

-- =============================================================================================
-- FINANCE
-- =============================================================================================
create table legacy_fin.cost_centers (
    cost_center_id   integer primary key,
    cost_center_code varchar(12),
    cost_center_name varchar(100),
    department_id    integer,
    is_active        char(1),
    updated_at       timestamptz not null
);

create table legacy_fin.gl_transactions (
    gl_txn_id      bigint primary key,
    cost_center_id integer,
    account_code   varchar(10),
    account_type   varchar(10),                 -- REVENUE / EXPENSE
    txn_date       date,
    amount         numeric(14,2),               -- revenue positive, expense negative
    description    varchar(200),
    journal_source varchar(10),                 -- AP / AR / PAYROLL / TUITION
    updated_at     timestamptz not null
);

create table legacy_fin.tuition_charges (
    charge_id   integer primary key,
    student_id  integer,
    term_id     varchar(6),
    charge_type varchar(12),                    -- TUITION / FEE_TECH / FEE_LAB / HOUSING
    amount      numeric(12,2),                  -- reversals are negative
    charge_date date,
    is_reversal char(1),
    updated_at  timestamptz not null
);

create table legacy_fin.tuition_payments (
    payment_id     integer primary key,
    student_id     integer,
    term_id        varchar(6),
    amount         numeric(12,2),
    payment_method varchar(10),                 -- CARD / ACH / AID / check (messy)
    payment_date   date,
    updated_at     timestamptz not null
);

-- Watermark-friendly indexes (the extractor filters on updated_at)
create index ix_students_updated_at   on legacy_sis.students (updated_at);
create index ix_grades_updated_at     on legacy_sis.grades (updated_at);
create index ix_charges_updated_at    on legacy_fin.tuition_charges (updated_at);
create index ix_payments_updated_at   on legacy_fin.tuition_payments (updated_at);
create index ix_gl_updated_at         on legacy_fin.gl_transactions (updated_at);
create index ix_employees_updated_at  on legacy_hr.employees (updated_at);
