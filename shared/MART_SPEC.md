# Mart specification — Northfield University warehouse

All three repos (Snowflake + dbt, Databricks, Fabric) build these marts from the same source
([SOURCE_CONTRACT.md](SOURCE_CONTRACT.md)) and export the same reconciliation metrics, so results can
be compared platform to platform. Spec version **1.0**.

Status in this repo: ✅ built (Phase 1) · ⏳ planned (phase noted).

## Conventions (all marts)
- **Star schema.** Facts hold surrogate keys to dimensions plus degenerate natural keys.
- **Surrogate keys** are `BIGINT`: the first 15 hex characters of
  `MD5(concat_ws('|', <natural key parts cast to string, null → '~'>))`, read as a hex number.
  SCD2 dimensions add a version discriminator to the hash. Same algorithm on every platform:
  - Snowflake: `to_number(upper(substr(md5(x), 1, 15)), 'XXXXXXXXXXXXXXX')`
  - Databricks: `cast(conv(substr(md5(x), 1, 15), 16, 10) as bigint)`
  - Fabric (T-SQL): `convert(bigint, convert(varbinary(8), '0' + substring(convert(varchar(32), hashbytes('MD5', x), 2), 1, 15), 2))`
    (hash a `varchar`, not `nvarchar`: `HASHBYTES` over UTF-16 gives a different digest)
  Type-1 dimension keys (term, section, date) therefore match across platforms; SCD2 keys don't
  have to, because version timestamps differ by platform.
- **Unknown member:** every dimension has one row with key `-1` (numeric natural keys `-1`, text
  natural keys `'UNKNOWN'`, descriptive text `'Unknown'`, validity `1900-01-01` → `9999-12-31`).
  Facts never hold null foreign keys.
- **Natural keys** are kept as attributes (`student_id`, `section_id`, `term_id`, …).
- **SCD2 columns:** `valid_from`, `valid_to` (`9999-12-31 00:00:00` when open, exclusive upper
  bound), `is_current`. The first version of each entity gets `valid_from = 1900-01-01` so facts that
  predate the first capture still resolve (the source keeps no history).
- **UTC everywhere**: timestamps stored in UTC, and anything relative to "today"
  (`is_current_term`, `is_current`) uses the UTC date. Set the platform session timezone to UTC
  (Snowflake `TIMEZONE`, Spark `spark.sql.session.timeZone`; Fabric Warehouse is always UTC) so
  the three repos agree at the day boundary. Money `NUMBER(12,2)` / `DECIMAL(12,2)`. Credits `NUMBER(4,1)`.
- Text attributes are trimmed; codes upper case; names title case.

## Shared reference: grade scale
Use this table verbatim (seed in each repo). The source's `grades.grade_points` is **not** used.

| grade_letter | grade_point_value | counts_in_gpa | is_passing |
|---|---:|---|---|
| A | 4.0 | true | true |
| A- | 3.7 | true | true |
| B+ | 3.3 | true | true |
| B | 3.0 | true | true |
| B- | 2.7 | true | true |
| C+ | 2.3 | true | true |
| C | 2.0 | true | true |
| C- | 1.7 | true | true |
| D+ | 1.3 | true | true |
| D | 1.0 | true | true |
| F | 0.0 | true | false |
| P | null | false | true |
| NP | null | false | false |
| W | null | false | false |
| I | null | false | false |

## Enrollment status canonicalisation
`ENROLLED` ← ENROLLED/ENR · `DROPPED` ← DROPPED/DRP · `WITHDRAWN` ← WITHDRAWN/W ·
`COMPLETED` ← COMPLETED/CMP (case-insensitive, trimmed). Anything else → `UNKNOWN`.

---

## Dimensions

### dim_date ✅
Grain: one row per calendar day, 2020-01-01 → 2030-12-31, plus `-1`.
| Column | Notes |
|---|---|
| date_key | `YYYYMMDD` integer (not hashed) |
| date_day | date |
| year, quarter, month, month_name, day_of_month, day_of_week (ISO 1=Mon), day_name, is_weekend | |
| week_start_date | Monday |
| academic_year | `2025-2026` for 2025-07-01 … 2026-06-30 |

### dim_term ✅
Grain: one row per term. Key = hash(`term_id`).
`term_key, term_id, term_name, academic_year, term_season, start_date, end_date, census_date,
term_sequence` (1 = earliest), `is_current_term`.

### dim_student ✅ (SCD2 on major)
Grain: one row per student per **major version**. Key = hash(`student_id`, version id).
- Type 2 (versioned): `program_id, program_code, program_name, degree_level, program_department_id`
- Type 1 (overwritten, current value on every version): `student_number, first_name, last_name,
  preferred_name, email, birth_date, gender, residency, admit_term_id, student_status`
- `valid_from, valid_to, is_current`
- Cleaning: `birth_date` parsed from free text (ISO, `MM/DD/YYYY`, `DD-MON-YYYY`, `YYYYMMDD`);
  invalid or outside 1930-01-01 … 2015-12-31 → null. `gender` → `F/M/X/U` (null → `U`).
  Orphan `program_id` keeps the id with `program_name = 'Unknown'`.

### dim_course_section ✅
Grain: one row per section (course attributes flattened in). Key = hash(`section_id`).
`section_key, section_id, section_number` (zero-padded to 3), `term_id, course_id, subject_code,
course_number, course_code` (`'CS 101'`), `course_title, credit_hours, course_level,
department_id, primary_instructor_employee_id, modality` (IN_PERSON/ONLINE/HYBRID), `capacity`.

### dim_employee ✅ (SCD2 on department and position title)
Grain: one row per employee per **assignment** in `legacy_hr.job_history` (the source keeps its own
history, so no snapshot is needed). `valid_from = effective_date`, `valid_to = end_date + 1 day`
(exclusive; 9999-12-31 when open). Type 1: name, email (masked), employment type. Salary excluded.
### dim_department ✅ (department → school hierarchy flattened)
Recursive CTE over `parent_department_id`: `hierarchy_level` (1 university, 2 school, 3 department),
`hierarchy_path` ("Northfield University > School … > Department"), `school_office_id`.
### bridge_section_instructor ✅
Grain: section × instructor; `allocation_weight` = `allocation_pct / 100`, sums to 1.0 per section.

---

## Facts

### fact_enrollment ✅
**Grain: one row per student × section × term.** (Term is implied by the section.)

Deduplication rules, in order:
1. Exact duplicate source rows → one row per `enrollment_id` (latest `updated_at`).
2. Several `enrollment_id`s for the same student + section → keep the non-DROPPED one if any,
   else the latest `updated_at`, tie-break highest `enrollment_id`.
3. `term_id` = `sections.term_id`, falling back to `enrollments.term_id`.

| Column | Definition |
|---|---|
| enrollment_key | hash(`student_id`, `section_id`) |
| student_key | `dim_student` version valid on `coalesce(enroll_date, term start_date)`; else current version; else `-1` |
| section_key, term_key | `-1` when not found |
| enroll_date_key | `YYYYMMDD` of `enroll_date`, else `-1` |
| enrollment_id, student_id, section_id, term_id | natural keys (degenerate) |
| enroll_status | canonical status |
| grade_letter | trimmed, upper; null if no grade |
| is_counted_for_credit | `enroll_status in (ENROLLED, COMPLETED, WITHDRAWN)` |
| credits_attempted | `coalesce(enrollments.credits_attempted, courses.credit_hours)` if counted, else 0 |
| credits_earned | `credits_attempted` if `COMPLETED` and grade `is_passing`, else 0 |
| gpa_credits | `credits_attempted` if `COMPLETED` and grade `counts_in_gpa`, else 0 |
| grade_point_value | from the grade scale (null if not GPA-bearing) |
| grade_points | quality points = `grade_point_value × gpa_credits` (0 if not GPA-bearing) |

Term GPA = `sum(grade_points) / nullif(sum(gpa_credits), 0)`.

### fact_tuition_transactions ✅
Grain: one row per charge **or** payment. `transaction_type` (CHARGE / PAYMENT),
`signed_amount` (charges +, reversals −, payments −), so `sum(signed_amount)` = balance owed.

### fact_headcount_monthly ✅ (periodic snapshot)
Grain: employee × month-end from **2025-07-31** to the last completed month end, active employees only (hire_date ≤ month end and
(termination_date is null or > month end); bad rows with termination < hire excluded).

### fact_admissions_funnel ✅ (accumulating snapshot)
Grain: one row per application; milestone date keys for applied / admitted / deposited / enrolled,
plus lag-in-days measures between milestones.

---

## Reconciliation metrics (`reconciliation/metrics.csv`)
Every repo exports the same file. Values are computed from the marts, not from staging.

```
platform,metric,dimension,value,computed_at
snowflake,row_count,fact_enrollment,17421,2026-11-27T12:00:00Z
snowflake,total_credits_attempted,FA2025,14562.0,2026-11-27T12:00:00Z
snowflake,headcount,2026-10,331,2026-11-27T12:00:00Z
snowflake,net_tuition,FA2025,9231475.00,2026-11-27T12:00:00Z
```
| metric | dimension | definition |
|---|---|---|
| row_count | mart name | `count(*)` excluding unknown-member rows |
| total_credits_attempted | term_id | `sum(fact_enrollment.credits_attempted)` |
| total_grade_points | term_id | `sum(fact_enrollment.grade_points)` |
| headcount | `YYYY-MM` | `count(*)` in fact_headcount_monthly |
| net_tuition | term_id | `sum(signed_amount)` of charges only, i.e. charges − reversals |

Rules: numbers formatted without thousands separators, `.` decimal; rows sorted by metric,
dimension. Reconcile only after all repos have loaded from the **same** Neon state (pause
`daily_changes` while comparing).
