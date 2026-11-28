# Data dictionary

Generated from the dbt model YAML by `docs/generate_data_dictionary.py`. Don't edit by hand.

🔒 = PII, masked by a Snowflake policy unless `NF_PII_READER` is in session.

## Marts

### `bridge_section_instructor`

Section ↔ instructor bridge for co-taught sections. allocation_weight sums to 1.0 per section, so weighted measures allocate without double counting.

| Column | Description |
|---|---|
| `section_instructor_key` | Surrogate key, key_hash(section_id, employee_id). |
| `section_key` | FK to dim_course_section. |
| `employee_key` | Current dim_employee version of the instructor. |
| `section_id` | Section natural key. |
| `employee_id` | Instructor natural key. |
| `instructor_role` | PRIMARY / CO. |
| `allocation_weight` | Share of the section credited to this instructor (0–1). |

### `dim_course_section`

One row per section with course attributes flattened in, plus unknown member (-1). Row access policy: school-scoped roles see only their departments' sections.

| Column | Description |
|---|---|
| `section_key` | Surrogate key, key_hash(section_id). |
| `section_id` | Section natural key (-1 for the unknown member). |
| `section_number` | Zero-padded section number, e.g. 001. |
| `term_id` | Term the section is offered in. |
| `course_id` | Course natural key. |
| `subject_code` | Subject code, e.g. CS. |
| `course_number` | Catalogue number, e.g. 101. |
| `course_code` | Subject + number, e.g. "CS 101". |
| `course_title` | Course title. |
| `credit_hours` | Catalogue credit hours. |
| `course_level` | LOWER / UPPER / GRAD. |
| `department_id` | Owning department natural key (dim_department arrives in Phase 4). |
| `primary_instructor_employee_id` | Primary instructor's employee_id; multi-instructor allocation lives in bridge_section_instructor (Phase 4). |
| `modality` | IN_PERSON / ONLINE / HYBRID. |
| `capacity` | Seat capacity. |

### `dim_date`

Calendar dimension, one row per day 2020-01-01 → 2030-12-31, plus unknown member (-1).

| Column | Description |
|---|---|
| `date_key` | YYYYMMDD integer (not hashed); -1 = unknown. |
| `date_day` | Calendar date. |
| `year` | Calendar year. |
| `quarter` | Calendar quarter (1–4). |
| `month` | Month number (1–12). |
| `month_name` | Full month name. |
| `day_of_month` | Day of month (1–31). |
| `day_of_week` | ISO day of week (1 = Monday … 7 = Sunday). |
| `day_name` | Abbreviated day name. |
| `is_weekend` | True on Saturday and Sunday. |
| `week_start_date` | Monday of the ISO week. |
| `academic_year` | July–June academic year label, e.g. 2025-2026. |

### `dim_department`

Department dimension with the university → school → department hierarchy flattened by a recursive CTE (Oracle CONNECT BY equivalent). Includes unknown member (-1).

| Column | Description |
|---|---|
| `department_key` | Surrogate key, key_hash(department_id). |
| `department_id` | Department natural key. |
| `department_code` | Short code, e.g. CS. |
| `department_name` | Department name. |
| `school_code` | School code (SAS, SOE, SOB, SHS, ADM). |
| `school_name` | School name. |
| `parent_department_id` | Parent department id (null for the university root). |
| `parent_department_name` | Parent department name. |
| `school_office_id` | department_id of the school office this department rolls up to (null for the root). |
| `is_academic` | True for teaching units. |
| `hierarchy_level` | 1 university, 2 school, 3 department. |
| `hierarchy_level_name` | UNIVERSITY / SCHOOL / DEPARTMENT. |
| `hierarchy_path` | Full path, e.g. "Northfield University > School of Engineering - Dean's Office > Computer Science". |

### `dim_employee`

Employee dimension, SCD2 on department and position title, built from the source's own job_history (each assignment = one version). Name, email and employment type are type 1. Salary is deliberately excluded. Includes unknown member (-1).

| Column | Description |
|---|---|
| `employee_key` | Surrogate key per version, key_hash(employee_id, job_history_id). |
| `employee_id` | Employee natural key. |
| `job_history_id` | Source assignment row behind this version. |
| `employee_number` | Public employee number (type 1). |
| `first_name` | First name (type 1). |
| `last_name` | Last name (type 1). |
| `email` 🔒 | Work email (type 1). PII — masked without NF_PII_READER. |
| `employment_type` | FT / PT / ADJUNCT (type 1). |
| `hire_date` | Hire date. |
| `termination_date` | Termination date (null = active). |
| `has_invalid_termination` | Legacy defect flag (termination before hire). |
| `is_active_employee` | Not terminated as of today and no invalid termination. |
| `department_id` | Department for this version (type 2). |
| `department_key` | FK to dim_department (-1 if unknown). |
| `position_id` | Position for this version (type 2). |
| `position_title` | Title for this version (type 2). |
| `job_family` | FACULTY / STAFF / MANAGEMENT. |
| `is_faculty` | True for faculty positions. |
| `change_reason` | Why this version started (HIRE / TRANSFER / PROMOTION / REORG). |
| `valid_from` | Version start date (inclusive). |
| `valid_to` | Version end date (exclusive); 9999-12-31 when current. |
| `is_current` | True for the open assignment. |

### `dim_peer_institution`

Real peer institutions (College Scorecard API) for benchmarking the fictional Northfield.

| Column | Description |
|---|---|
| `peer_key` | Surrogate key, key_hash(unitid). |
| `unitid` | IPEDS unit id. |
| `institution_name` | Institution name. |
| `city` | City. |
| `state` | State. |
| `ownership` | Public / Private nonprofit / Private for-profit. |
| `locale_code` | IPEDS locale code. |
| `school_url` | Website. |
| `undergrad_enrollment` | Undergraduate enrollment. |
| `size_band` | Small (<2k) / Medium (2k-10k) / Large (10k+). |
| `admission_rate` | Overall admission rate (0–1). |
| `completion_rate_150` | Completion within 150% time (0–1). |
| `retention_rate_ft` | Full-time retention rate (0–1). |
| `avg_net_price` | Average net price (USD). |
| `tuition_in_state` | In-state tuition (USD). |
| `tuition_out_of_state` | Out-of-state tuition (USD). |
| `pell_grant_rate` | Pell grant share (0–1). |
| `median_earnings_10yr` | Median earnings 10 years after entry (USD). |
| `extracted_at` | API extraction time. |

### `dim_student`

Student dimension. SCD2 on major (program_*), built from snap_legacy_sis__students; all other attributes are type 1 (current value on every version). First version is back-dated to 1900-01-01. Includes unknown member (-1). Governance: email and birth_date are masked unless NF_PII_READER is in session; rows are filtered by the department that owns the major (rap_department_scope).

| Column | Description |
|---|---|
| `student_key` | Surrogate key per version, key_hash(student_id, dbt_scd_id). |
| `student_id` | Student natural key. |
| `student_number` | Public student number. |
| `first_name` | First name (type 1). |
| `last_name` | Last name (type 1). |
| `preferred_name` | Preferred name (type 1). |
| `email` 🔒 | Email (type 1). PII — masked to *****@domain without NF_PII_READER. |
| `birth_date` 🔒 | Parsed birth date (type 1). PII — truncated to the year without NF_PII_READER. |
| `gender` | F / M / X / U (type 1). |
| `residency` | Residency for tuition (type 1). |
| `admit_term_id` | First admit term. |
| `student_status` | ACTIVE / LOA / WITHDRAWN (type 1). |
| `program_id` | Major for this version (type 2). |
| `program_code` | Major code for this version; UNKNOWN for orphaned program ids. |
| `program_name` | Major name for this version; Unknown for orphaned program ids. |
| `degree_level` | Degree level of the major. |
| `program_department_id` | Department that owns the major. |
| `valid_from` | Version start (inclusive, UTC). |
| `valid_to` | Version end (exclusive); 9999-12-31 for the current version. |
| `is_current` | True for the open version. |

### `dim_term`

One row per academic term, plus unknown member (-1).

| Column | Description |
|---|---|
| `term_key` | Surrogate key, key_hash(term_id); identical on all three platforms. |
| `term_id` | Term natural key (UNKNOWN for the unknown member). |
| `term_name` | Display name. |
| `academic_year` | Academic year label. |
| `term_season` | FALL / SPRING. |
| `start_date` | First day of the term. |
| `end_date` | Last day of the term. |
| `census_date` | Official census date. |
| `term_sequence` | Chronological order, 1 = earliest term. |
| `is_current_term` | True if today falls within the term (evaluated at build time). |

### `fact_admissions_funnel`

Accumulating snapshot: one row per application with a date key per milestone (applied, admitted, deposited, enrolled; -1 until reached) and lag measures in days.

| Column | Description |
|---|---|
| `application_key` | Surrogate key, key_hash(application_id). |
| `term_key` | Intended entry term (FK dim_term). |
| `student_key` | Current dim_student version of the matriculated student (-1 if not enrolled). |
| `applied_date_key` | Application date (YYYYMMDD). |
| `admitted_date_key` | Admit date (YYYYMMDD) or -1. |
| `deposited_date_key` | Deposit date (YYYYMMDD) or -1. |
| `enrolled_date_key` | Term start date for matriculated applicants, else -1. |
| `application_id` | Application natural key (degenerate). |
| `program_id` | Program applied to. |
| `term_id` | Intended entry term. |
| `enrolled_student_id` | Student id if matriculated. |
| `application_status` | Current status. |
| `application_count` | Always 1. |
| `is_admitted` | Reached the admitted milestone. |
| `is_deposited` | Paid the enrollment deposit. |
| `is_enrolled` | Matriculated. |
| `days_to_admit` | Days from application to admission. |
| `days_admit_to_deposit` | Days from admission to deposit. |
| `days_application_to_enroll` | Days from application to the start of the entry term. |

### `fact_enrollment`

Transaction fact, one row per student × section × term. Measures follow shared/MART_SPEC.md so totals reconcile across Snowflake, Databricks and Fabric.

| Column | Description |
|---|---|
| `enrollment_key` | Surrogate key, key_hash(student_id, section_id). |
| `student_key` | dim_student version valid on the enrollment date (else current version, else -1). |
| `section_key` | FK to dim_course_section (-1 if not found). |
| `term_key` | FK to dim_term (-1 if not found). |
| `enroll_date_key` | FK to dim_date, YYYYMMDD of the registration date (-1 if null). |
| `enrollment_id` | Surviving source enrollment_id (degenerate dimension). |
| `student_id` | Student natural key. |
| `section_id` | Section natural key. |
| `term_id` | Term natural key. |
| `enroll_status` | Canonical enrollment status. |
| `grade_letter` | Final letter grade (null if none). |
| `is_counted_for_credit` | True for ENROLLED, COMPLETED and WITHDRAWN (drops carry no credit). |
| `credits_attempted` | Credits attempted (0 for drops). |
| `credits_earned` | Credits earned — COMPLETED with a passing grade. |
| `gpa_credits` | Credits in the GPA denominator — COMPLETED with a GPA-bearing grade. |
| `grade_point_value` | 4.0-scale value of the grade (null if not GPA-bearing). |
| `grade_points` | Quality points = grade_point_value × gpa_credits. Term GPA = sum(grade_points) / sum(gpa_credits). |
| `source_enrollment_count` | Source enrollment_ids collapsed into this row (>1 = re-enrolment). |
| `source_updated_at` | Source change timestamp of the surviving enrollment. |

### `fact_headcount_monthly`

Periodic snapshot: one row per active employee per month end (from 2025-07-31). Employees with termination before hire are excluded. Department as of the month end (SCD2 lookup).

| Column | Description |
|---|---|
| `headcount_key` | Surrogate key, key_hash(employee_id, month_end_date). |
| `month_end_date_key` | FK to dim_date (YYYYMMDD). |
| `employee_key` | dim_employee version valid on the month end. |
| `department_key` | FK to dim_department as of the month end. |
| `employee_id` | Employee natural key. |
| `department_id` | Department natural key as of the month end. |
| `position_id` | Position as of the month end. |
| `is_faculty` | Faculty flag as of the month end. |
| `employment_type` | FT / PT / ADJUNCT. |
| `month_end_date` | Snapshot date (last day of the month). |
| `year_month` | YYYY-MM (reconciliation dimension). |
| `headcount` | Always 1 (sum = headcount). |
| `fte` | Full-time equivalent (FT 1.0, PT 0.5, ADJUNCT 0.25). |

### `fact_tuition_transactions`

One row per tuition charge or payment. signed_amount: charges +, reversals −, payments −; sum(signed_amount) per student = balance owed. Net tuition per term (MART_SPEC) = charges only.

| Column | Description |
|---|---|
| `transaction_key` | Surrogate key, key_hash(transaction_type, transaction_id). |
| `student_key` | dim_student version valid on the transaction date (else current, else -1). |
| `term_key` | FK to dim_term. |
| `transaction_date_key` | FK to dim_date (YYYYMMDD). |
| `transaction_type` | CHARGE / PAYMENT. |
| `transaction_id` | charge_id or payment_id (degenerate). |
| `student_id` | Student natural key. |
| `term_id` | Term natural key. |
| `charge_type` | TUITION / FEE_TECH / FEE_LAB / HOUSING (charges only). |
| `payment_method` | CARD / ACH / AID / CHECK (payments only). |
| `is_reversal` | True for charge reversals. |
| `transaction_date` | Posting date. |
| `amount` | Amount as recorded in the source. |
| `signed_amount` | Ledger sign (charges +, payments −). |

## Intermediate

### `int_enrollments__deduplicated`

Enrollments resolved to one row per student × section: re-enrolment duplicates collapsed (non-DROPPED wins, then latest), term taken from the section, credit hours defaulted from the course, final grade attached.

| Column | Description |
|---|---|
| `enrollment_id` | The surviving source enrollment_id. |
| `student_id` | Student natural key. |
| `section_id` | Section natural key. |
| `term_id` | Term, from the section (falls back to the enrollment's own term_id). |
| `enroll_status` | Canonical status of the surviving enrollment. |
| `enroll_date` | Registration date. |
| `status_date` | Date of the latest status change. |
| `credit_hours` | Enrollment credits, defaulting to the course's credit hours. |
| `grade_letter` | Final letter grade; null for current-term or dropped enrollments. |
| `updated_at` | Source change timestamp of the surviving enrollment. |
| `source_enrollment_count` | How many distinct enrollment_ids the source had for this student × section (>1 = re-enrolment). |

## Staging

### `stg_legacy_fin__tuition_charges`

One row per charge (latest version). Reversals are negative amounts with is_reversal = true.

| Column | Description |
|---|---|
| `charge_id` | Charge natural key. |
| `student_id` | Student charged. |
| `term_id` | Term charged. |
| `charge_type` | TUITION / FEE_TECH / FEE_LAB / HOUSING. |
| `amount` | Charge amount; negative for reversals. |
| `charge_date` | Charge posting date. |
| `is_reversal` | True for reversal rows (e.g. tuition refunded after a drop). |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_fin__tuition_payments`

One row per payment (latest version), payment method normalised.

| Column | Description |
|---|---|
| `payment_id` | Payment natural key. |
| `student_id` | Paying student. |
| `term_id` | Term the payment applies to. |
| `amount` | Payment amount (positive). |
| `payment_method` | CARD / ACH / AID / CHECK. |
| `payment_date` | Payment date. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_hr__departments`

One row per department (latest version), names normalised.

| Column | Description |
|---|---|
| `department_id` | Department natural key (1 = university, 2–6 = school offices, 100+ = departments). |
| `department_code` | Short code, e.g. CS. |
| `department_name` | Department name; all-caps / all-lower legacy values re-cased. |
| `school_code` | SAS / SOE / SOB / SHS / ADM; null for the university root. |
| `school_name` | School display name. |
| `parent_department_id` | Parent in the hierarchy (department → school office → university). |
| `is_academic` | True for teaching departments. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_hr__employees`

One row per employee (latest version). Contains salary (PII) — staging only.

| Column | Description |
|---|---|
| `employee_id` | Employee natural key. |
| `employee_number` | Public employee number, e.g. E005001. |
| `first_name` | First name. |
| `last_name` | Last name. |
| `email` | Work email (PII). |
| `hire_date` | Hire date. |
| `termination_date` | Termination date (null = active). |
| `has_invalid_termination` | True when termination_date precedes hire_date (known legacy defect; excluded from headcount). |
| `department_id` | Current department. |
| `position_id` | Current position. |
| `employment_type` | FT / PT / ADJUNCT (UNKNOWN = new legacy code). |
| `annual_salary` | Annual salary (PII). Never selected into marts. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_hr__job_history`

One row per assignment (department + position) with effective/end dates.

| Column | Description |
|---|---|
| `job_history_id` | Assignment natural key. |
| `employee_id` | Employee. |
| `department_id` | Department for this assignment. |
| `position_id` | Position for this assignment. |
| `effective_date` | First day of the assignment. |
| `end_date` | Last day of the assignment; null = current. |
| `change_reason` | HIRE / TRANSFER / PROMOTION / REORG. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_hr__positions`

One row per position.

| Column | Description |
|---|---|
| `position_id` | Position natural key. |
| `position_code` | Code, e.g. PROF. |
| `position_title` | Title, e.g. Associate Professor. |
| `job_family` | FACULTY / STAFF / MANAGEMENT. |
| `is_faculty` | True for teaching positions. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__applications`

One row per admissions application (latest version). Applicant PII is not carried forward.

| Column | Description |
|---|---|
| `application_id` | Application natural key. |
| `program_id` | Program applied to. |
| `term_id` | Intended entry term. |
| `application_date` | Date applied. |
| `admit_date` | Date admitted (null if not admitted). |
| `deposit_date` | Date the enrollment deposit was paid. |
| `enrolled_student_id` | Student id if the applicant matriculated. |
| `application_status` | APPLIED / ADMITTED / DENIED / DEPOSITED / ENROLLED / WITHDRAWN. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__courses`

One row per catalogue course.

| Column | Description |
|---|---|
| `course_id` | Course natural key. |
| `subject_code` | Subject, e.g. CS, MATH (upper case). |
| `course_number` | Catalogue number, e.g. 101. |
| `course_title` | Course title. |
| `credit_hours` | Credit hours (1, 3 or 4). |
| `department_id` | Owning department. |
| `course_level` | LOWER / UPPER / GRAD. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__enrollments`

One row per enrollment_id (exact duplicates and extract overlap removed). A student can still have two enrollment_ids for one section (drop then re-enrol); see int_enrollments__deduplicated.

| Column | Description |
|---|---|
| `enrollment_id` | Enrollment record key (no PK in the source). |
| `student_id` | Student enrolled. |
| `section_id` | Section enrolled in. |
| `term_id` | Denormalised term from the source; ~2% null (use the section's term). |
| `enroll_status` | Canonical status ENROLLED / DROPPED / WITHDRAWN / COMPLETED (UNKNOWN = new code). |
| `enroll_status_raw` | Status exactly as the legacy system stored it (for lineage/debugging). |
| `enroll_date` | Date the student registered. |
| `status_date` | Date of the latest status change. |
| `credits_attempted` | Credits from the enrollment row; ~3% null (fall back to course credits). |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__grades`

One row per graded enrollment (past terms only).

| Column | Description |
|---|---|
| `enrollment_id` | Enrollment graded. |
| `grade_letter` | Letter grade, upper case and trimmed. |
| `grade_points_legacy` | Legacy-computed grade points (~1% wrong). Not used by marts. |
| `posted_at` | When the grade was posted. |
| `updated_at` | Source change timestamp (grade corrections update it). |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__programs`

One row per degree program (major).

| Column | Description |
|---|---|
| `program_id` | Program natural key. |
| `program_code` | Program code, e.g. CS-BS. |
| `program_name` | Program display name. |
| `degree_level` | BS / BA / MS / MBA (case normalised). |
| `department_id` | Owning department (legacy_hr.departments). |
| `is_active` | True if the program is accepting students. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__section_instructors`

One row per section × instructor with allocation weight (sums to 1 per section).

| Column | Description |
|---|---|
| `section_id` | Section taught. |
| `employee_id` | Instructor (legacy_hr employee). |
| `instructor_role` | PRIMARY / CO. |
| `allocation_pct` | Teaching allocation percentage (source). |
| `allocation_weight` | allocation_pct / 100. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__sections`

One row per section offered in a term.

| Column | Description |
|---|---|
| `section_id` | Section natural key. |
| `course_id` | Course taught. |
| `term_id` | Term offered. |
| `section_number` | Section number zero-padded to 3 characters (1 → 001). |
| `primary_instructor_id` | Primary instructor (legacy_hr.employees); ~2% null. |
| `modality` | IN_PERSON / ONLINE / HYBRID, normalised from many legacy spellings. |
| `capacity` | Seat capacity. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__students`

One row per student, latest version, cleaned: names title-cased, email lower-cased, birth date parsed from free text, gender and residency normalised. Feeds the snap_legacy_sis__students snapshot (SCD2 on program_id).

| Column | Description |
|---|---|
| `student_id` | Student natural key. |
| `student_number` | Public student number (N + 7 digits), upper case, trimmed. |
| `first_name` | Legal first name, title case. |
| `last_name` | Legal last name, title case. |
| `preferred_name` | Preferred first name; null if blank. |
| `email` | Student email, lower case. PII (masked in Phase 3). |
| `birth_date` | Parsed from legacy free text; null when unparseable or outside 1930–2015. PII. |
| `gender` | F / M / X / U (unknown or missing → U). |
| `residency` | IN_STATE / OUT_OF_STATE / INTERNATIONAL; drives the tuition rate. |
| `program_id` | Current major. ~0.5% reference a program that no longer exists (999). |
| `admit_term_id` | Term of first admission. |
| `student_status` | ACTIVE / LOA / WITHDRAWN. |
| `created_at` | When the student record was created in the SIS. |
| `updated_at` | Source change timestamp. |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_legacy_sis__terms`

One row per academic term, latest version from RAW, typed.

| Column | Description |
|---|---|
| `term_id` | Term code, e.g. FA2025 (natural key). |
| `term_name` | Display name, e.g. "Fall 2025". |
| `academic_year` | July–June academic year, e.g. 2025-2026. |
| `term_season` | FALL or SPRING. |
| `start_date` | First day of classes. |
| `end_date` | Last day of the term. |
| `census_date` | Official enrollment census date (start + 20 days). |
| `updated_at` | Source change timestamp (watermark column). |
| `_loaded_at` | When the row was copied into RAW. |

### `stg_scorecard__institutions`

One row per institution (latest extract), typed.

| Column | Description |
|---|---|
| `unitid` | IPEDS unit id (Scorecard `id`). |
| `institution_name` | Institution name. |
| `city` | City. |
| `state` | Two-letter state code. |
| `ownership_code` | 1 public, 2 private nonprofit, 3 private for-profit. |
| `ownership` | Ownership label. |
| `locale_code` | IPEDS urban-centric locale code. |
| `school_url` | Website. |
| `undergrad_enrollment` | Undergraduate enrollment (latest year). |
| `admission_rate` | Overall admission rate (0–1). |
| `completion_rate_150` | Completion within 150% of normal time, 4-year institutions (0–1). |
| `retention_rate_ft` | Full-time first-year retention rate (0–1). |
| `avg_net_price` | Average annual net price (USD). |
| `tuition_in_state` | In-state tuition (USD). |
| `tuition_out_of_state` | Out-of-state tuition (USD). |
| `pell_grant_rate` | Share of undergraduates receiving Pell grants (0–1). |
| `median_earnings_10yr` | Median earnings 10 years after entry (USD). |
| `extracted_at` | When the API was called. |
| `_loaded_at` | When the row was copied into RAW. |
