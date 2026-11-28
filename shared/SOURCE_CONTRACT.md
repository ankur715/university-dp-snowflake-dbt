# Source contract — Northfield University legacy source (Neon Postgres)

**Owner:** `university-dp-snowflake-dbt` (this repo). **Consumers:** this repo,
`university-dp-databricks`, `university-dp-fabric`. All three read the same Neon database, read-only.

- DDL (authoritative): [`data_generator/ddl/legacy_schema.sql`](../data_generator/ddl/legacy_schema.sql)
- Initial load: `python -m data_generator.generate --reset` (seed 42, 2,000 students)
- Daily mutations: `python -m data_generator.daily_changes`
- Contract version: **1.1** (Phase 2). Breaking changes bump the major version and are listed in
  the changelog at the bottom.

## Connection
| Item | Value |
|---|---|
| Engine | PostgreSQL (Neon, free tier) |
| Database | `neondb` (default) |
| Schemas | `legacy_sis`, `legacy_hr`, `legacy_fin` |
| Access | Read-only role recommended per consumer (see "Consumer access"); connection string in each repo's secrets as `NEON_DATABASE_URL` |
| Timezone | **UTC everywhere.** `timestamptz` values are written in UTC; the generator and `daily_changes.py` use the UTC calendar date as "today" and connect with `timezone=UTC`. Consumers should set their session/platform timezone to UTC (the reference Snowflake account is UTC) |

## Global rules (all tables)
1. **Every table has `updated_at timestamptz not null`.** It is set on insert and on every update.
   It is the only supported change-detection column.
2. **No hard deletes.** Records are retired by status (`enroll_status = DROPPED`,
   `termination_date`, `is_active = 'N'`). Consumers do not need delete detection.
3. **No foreign keys**, including across schemas. Orphans exist on purpose (see each table).
4. **Late-arriving rows exist.** `daily_changes.py` inserts some rows *today* with `updated_at`
   stamped 1–3 days in the past. An extractor using `updated_at > last_high_watermark` will miss
   them. Use a lookback window (this repo: 72 h) and dedupe on the primary key downstream.
5. **`legacy_sis.enrollments` has no primary key** and contains exact duplicate rows. Treat
   `enrollment_id` as the record key after deduplication.
6. Text columns are not normalised: casing, leading/trailing spaces and spellings vary.
7. Emails use reserved `.example` domains. All people are fictional (Faker).

## Volumes after initial load (seed 42)
| Table | Rows | Table | Rows |
|---|---:|---|---:|
| legacy_sis.students | 2,000 | legacy_hr.departments | 29 |
| legacy_sis.programs | 27 | legacy_hr.positions | 12 |
| legacy_sis.terms | 6 | legacy_hr.employees | ~360 |
| legacy_sis.courses | 176 | legacy_hr.job_history | ~420 |
| legacy_sis.sections | ~710 | legacy_fin.cost_centers | ~32 |
| legacy_sis.section_instructors | ~770 | legacy_fin.gl_transactions | ~4,100 |
| legacy_sis.enrollments | ~17,700 | legacy_fin.tuition_charges | ~13,100 |
| legacy_sis.grades | ~10,300 | legacy_fin.tuition_payments | ~9,100 |
| legacy_sis.applications | ~5,100 | | |

Exact counts depend on the run date (rows dated in the future are not generated).

---

## legacy_sis

### terms — PK `term_id`
| Column | Type | Notes |
|---|---|---|
| term_id | varchar(6) | `FA2024`, `SP2025`, `FA2025`, `SP2026`, `FA2026`, `SP2027` |
| term_name | varchar(30) | `Fall 2025` |
| academic_year | varchar(9) | `2025-2026` (July–June) |
| term_season | varchar(10) | `FALL` / `SPRING` |
| start_date, end_date, census_date | date | census = start + 20 days |
| updated_at | timestamptz | |

Enrollments exist only for **FA2025, SP2026, FA2026**. FA2024/SP2025 are admit terms only;
SP2027 has applications only.

### programs — PK `program_id` (majors)
| Column | Type | Notes |
|---|---|---|
| program_id | integer | |
| program_code | varchar(12) | `CS-BS`, `MFIN-MBA` |
| program_name | varchar(100) | |
| degree_level | varchar(10) | BS / BA / MS / MBA — **inconsistent casing** |
| department_id | integer | → legacy_hr.departments |
| is_active | char(1) | Y / N |
| updated_at | timestamptz | |

### students — PK `student_id`
| Column | Type | Notes |
|---|---|---|
| student_id | integer | |
| student_number | varchar(10) | `N0100001`; ~3% lower case or space-padded |
| first_name, last_name | varchar(50) | ~8% bad casing / padding |
| preferred_name | varchar(50) | |
| email | varchar(120) | ~3% null; mixed case |
| birth_dt | **varchar(20)** | Free text. ISO `YYYY-MM-DD` (most), `MM/DD/YYYY`, `DD-MON-YYYY`, `YYYYMMDD`, plus garbage: `0000-00-00`, `''`, `N/A`, `YYYY-02-30`, `1900-01-01`; ~2% null |
| gender | varchar(10) | `F`, `M`, `X`, `U`, lower-case variants, `Female`/`Male`, null |
| residency | varchar(20) | `IN_STATE` / `OUT_OF_STATE` / `INTERNATIONAL`; bad casing; ~1% null |
| program_id | integer | **current major — overwritten on change** (no history in source). ~0.5% orphan (`999`) |
| admit_term_id | varchar(6) | |
| student_status | varchar(20) | ACTIVE / LOA / WITHDRAWN, bad casing |
| created_at | timestamptz | |
| updated_at | timestamptz | |

### courses — PK `course_id`
| Column | Type | Notes |
|---|---|---|
| course_id | integer | |
| subject_code | varchar(6) | `CS`, `MATH`; ~3% bad casing |
| course_number | varchar(6) | `101`…`560` |
| course_title | varchar(100) | |
| credit_hours | numeric(3,1) | 1.0, 3.0 or 4.0 |
| department_id | integer | |
| course_level | varchar(10) | LOWER / UPPER / GRAD |
| updated_at | timestamptz | |

### sections — PK `section_id`
| Column | Type | Notes |
|---|---|---|
| section_id | integer | |
| course_id | integer | |
| term_id | varchar(6) | |
| section_number | varchar(4) | `001` mostly; ~10% unpadded (`1`, `01`) |
| primary_instructor_id | integer | → legacy_hr.employees; ~2% null |
| modality | varchar(12) | IN_PERSON / ONLINE / HYBRID in many spellings (`In-Person`, `in person`, `INPERSON`, `online`, …) |
| capacity | integer | |
| updated_at | timestamptz | |

### section_instructors — PK (`section_id`, `employee_id`)
| Column | Type | Notes |
|---|---|---|
| section_id, employee_id | integer | |
| instructor_role | varchar(12) | PRIMARY / CO |
| allocation_pct | numeric(5,2) | 100, or 60/40 for co-taught (~10%); sums to 100 per section |
| updated_at | timestamptz | |

### enrollments — **no PK**; record key `enrollment_id` after dedupe
| Column | Type | Notes |
|---|---|---|
| enrollment_id | integer | ~1% of rows are **exact duplicates** (legacy double-post) |
| student_id | integer | |
| section_id | integer | |
| term_id | varchar(6) | denormalised copy of `sections.term_id`; **~2% null** — derive from section |
| enroll_status | varchar(12) | Canonical ← spellings: ENROLLED ← `ENROLLED`,`Enrolled`,`enrolled`,`ENR`; DROPPED ← `DROPPED`,`Dropped`,`DRP`; WITHDRAWN ← `WITHDRAWN`,`Withdrawn`,`W`; COMPLETED ← `COMPLETED`,`Completed`,`CMP` |
| enroll_date | date | |
| status_date | date | date of the latest status change |
| credits_attempted | numeric(3,1) | ~3% null — fall back to `courses.credit_hours` |
| updated_at | timestamptz | |

**Logical duplicates:** ~0.7% of student + section pairs have two `enrollment_id`s (dropped, then
re-enrolled). The active row is the one to keep (see MART_SPEC grain rules).

### grades — PK `enrollment_id`
| Column | Type | Notes |
|---|---|---|
| enrollment_id | integer | only for past-term COMPLETED/WITHDRAWN enrollments |
| grade_letter | varchar(3) | A … F, `W`, `I`; ~5% lower case, ~3% leading space |
| grade_points | numeric(3,2) | legacy-computed 4.0-scale value; **~1% wrong — do not trust**; derive from letter |
| posted_at | timestamptz | |
| updated_at | timestamptz | grade corrections update this |

### applications — PK `application_id`
| Column | Type | Notes |
|---|---|---|
| application_id | integer | |
| applicant_email | varchar(120) | ~2% null |
| first_name, last_name | varchar(50) | |
| program_id | integer | |
| term_id | varchar(6) | intended entry term |
| application_date, admit_date, deposit_date | date | milestone dates; null until reached |
| enrolled_student_id | integer | → students, set when the applicant matriculated |
| application_status | varchar(12) | APPLIED / ADMITTED / DENIED / DEPOSITED / ENROLLED / WITHDRAWN (~5% bad casing) |
| updated_at | timestamptz | |

## legacy_hr

### departments — PK `department_id`
| Column | Type | Notes |
|---|---|---|
| department_id | integer | `1` university root; `2–6` school offices; `100+` departments |
| department_code | varchar(10) | |
| department_name | varchar(100) | ~5% bad casing |
| school_code, school_name | varchar | SAS, SOE, SOB, SHS, ADM; null on root |
| parent_department_id | integer | department → school office → root |
| is_academic | char(1) | Y / N |
| updated_at | timestamptz | |

### positions — PK `position_id`
`position_id`, `position_code`, `position_title`, `job_family` (FACULTY / STAFF / MANAGEMENT),
`is_faculty` (Y/N), `updated_at`.

### employees — PK `employee_id`
| Column | Type | Notes |
|---|---|---|
| employee_id | integer | |
| employee_number | varchar(12) | `E005001` |
| first_name, last_name, email | varchar | bad casing; ~2% null email |
| hire_date | date | |
| termination_date | date | ~4% set; **a few are before `hire_date`** |
| department_id | integer | current department (overwritten on transfer) |
| position_id | integer | current position |
| employment_type | varchar(20) | FT / PT / Adjunct, bad casing |
| annual_salary | numeric(12,2) | **sensitive — mask downstream** |
| updated_at | timestamptz | |

### job_history — PK `job_history_id`
`job_history_id`, `employee_id`, `department_id`, `position_id`, `effective_date`, `end_date`
(null = current), `change_reason` (HIRE / TRANSFER / PROMOTION / REORG), `updated_at`.
Transfers close the open row (`end_date = transfer_date - 1`) and insert a new open row.

## legacy_fin

### cost_centers — PK `cost_center_id`
`cost_center_id`, `cost_center_code` (`CC-CS`, `CC-CS-R`), `cost_center_name`, `department_id`,
`is_active`, `updated_at`.

### gl_transactions — PK `gl_txn_id`
| Column | Type | Notes |
|---|---|---|
| gl_txn_id | bigint | |
| cost_center_id | integer | |
| account_code | varchar(10) | 4100 tuition revenue; 6100 payroll; 64xx–68xx operating |
| account_type | varchar(10) | REVENUE / EXPENSE |
| txn_date | date | Jul 2025 → today |
| amount | numeric(14,2) | revenue positive, expense negative |
| description | varchar(200) | |
| journal_source | varchar(10) | AP / PAYROLL / TUITION |
| updated_at | timestamptz | |

### tuition_charges — PK `charge_id`
| Column | Type | Notes |
|---|---|---|
| charge_id | integer | |
| student_id | integer | |
| term_id | varchar(6) | |
| charge_type | varchar(12) | TUITION / FEE_TECH / FEE_LAB / HOUSING |
| amount | numeric(12,2) | reversals (drops) are **negative** with `is_reversal = 'Y'` |
| charge_date | date | |
| is_reversal | char(1) | |
| updated_at | timestamptz | |

### tuition_payments — PK `payment_id`
| Column | Type | Notes |
|---|---|---|
| payment_id | integer | |
| student_id | integer | |
| term_id | varchar(6) | |
| amount | numeric(12,2) | positive |
| payment_method | varchar(10) | CARD / ACH / AID / `check`, bad casing |
| payment_date | date | |
| updated_at | timestamptz | ~5 late-arriving rows per day |

## Change patterns (`daily_changes.py`, default `--scale 1`)
| Pattern | Table(s) | Daily volume | Downstream effect |
|---|---|---:|---|
| Major change | students.program_id | 20 | New SCD2 version in `dim_student` |
| Profile edit (type 1) | students.preferred_name / email | 15 | Overwrite, no new version |
| Department transfer | employees + job_history | 3 | New SCD2 version in `dim_employee` |
| Add (current term) | enrollments insert | 40 | New fact rows |
| Drop | enrollments update → DROPPED | 25 | Status change on existing fact row |
| Re-enrol after drop | enrollments insert (new id, same pair) | ~4 | Grain dedupe |
| Double-post | enrollments exact duplicate | ~2 | Row dedupe |
| Late-arriving | enrollments, tuition_payments | 8 + 5 | Missed without lookback |
| Grade correction | grades update | 5 | Fact measures change for a past term |
| New payment | tuition_payments insert | 60 | New fact rows |
| Funnel progress | applications update/insert | ~45 | Accumulating snapshot milestones |

Enrollment and payment activity only runs while a term is in session (start − 30 days → end).

## legacy_rpt — the legacy reporting mart (reconciliation baseline)
Built nightly by `legacy/jobs/nightly.sh` (full refresh, same database). This is the "old
system" output that every platform reconciles against. Sibling repos can read it to run the
same legacy-vs-new comparison as `migration/reconcile.py`.

| Table | Grain | Legacy behaviour to know |
|---|---|---|
| rpt_enrollment | one row per **enrollment_id** (exact duplicates removed) | drop + re-enrol pairs stay as two rows (rule R1); `quality_points` uses `grades.grade_points` (rule R2) |
| rpt_term_summary | one row per term | `enrollment_rows`, `student_headcount` (students with credits > 0), credits attempted/earned, `gpa_credits`, `quality_points`, `term_gpa` |
| rpt_student_current | one row per student | current major only, no history |
| job_runs | one row per job run | `status` RUNNING / SUCCESS / FAILED, `business_date`, `rows_written` |

Expected legacy-vs-new differences (measured each run, see MART_SPEC "Reconciliation"):
**R1** `rpt_enrollment` rows − `fact_enrollment` rows = number of extra enrollment_ids in
drop + re-enrol pairs. **R2** grade points differ by Σ(legacy grade_points − scale value) ×
GPA credits. Every other compared metric must match exactly.

## Consumer access (recommended, run once in Neon SQL editor by the owner)
```sql
create role sibling_reader login password '<generate>';
grant usage on schema legacy_sis, legacy_hr, legacy_fin, legacy_rpt to sibling_reader;
grant select on all tables in schema legacy_sis, legacy_hr, legacy_fin, legacy_rpt to sibling_reader;
alter default privileges in schema legacy_sis, legacy_hr, legacy_fin, legacy_rpt grant select on tables to sibling_reader;
```
Note: `generate.py --reset` drops and recreates the schemas, so re-run the grants after a reset.

## Changelog
| Version | Date | Change |
|---|---|---|
| 1.0 | 2026-11-27 | Initial contract (Phase 1) |
| 1.1 | 2026-11-28 | UTC rule made explicit; added `legacy_rpt` reconciliation baseline (Phase 2). Non-breaking |
