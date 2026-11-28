-- Grain: one row per student × section × term. Measures defined in shared/MART_SPEC.md.
-- Materialised as a table: ~18k rows rebuild in seconds on X-Small. Switch to incremental
-- (merge on enrollment_key, filter on updated_at) once volumes justify the extra complexity.
with

enrollments as (
    select * from {{ ref('int_enrollments__deduplicated') }}
),

dim_student as (
    select student_key, student_id, valid_from, valid_to, is_current
    from {{ ref('dim_student') }}
    where student_key <> {{ var('unknown_key') }}
),

dim_section as (
    select section_key, section_id
    from {{ ref('dim_course_section') }}
    where section_key <> {{ var('unknown_key') }}
),

dim_term as (
    select term_key, term_id, start_date
    from {{ ref('dim_term') }}
    where term_key <> {{ var('unknown_key') }}
),

grade_scale as (
    select * from {{ ref('grade_scale') }}
),

enriched as (
    select
        enrollments.*,
        dim_section.section_key,
        dim_term.term_key,
        coalesce(enrollments.enroll_date, dim_term.start_date)::timestamp_ntz as effective_ts,
        grade_scale.grade_point_value,
        coalesce(grade_scale.counts_in_gpa, false)                  as counts_in_gpa,
        coalesce(grade_scale.is_passing, false)                     as is_passing,
        enrollments.enroll_status in ('ENROLLED', 'COMPLETED', 'WITHDRAWN') as is_counted_for_credit
    from enrollments
    left join dim_section
        on enrollments.section_id = dim_section.section_id
    left join dim_term
        on enrollments.term_id = dim_term.term_id
    left join grade_scale
        on enrollments.grade_letter = grade_scale.grade_letter
),

-- point-in-time lookup: the major the student had on the enrollment date
with_student as (
    select
        enriched.*,
        coalesce(
            as_of_version.student_key,
            current_version.student_key,
            {{ var('unknown_key') }}
        )                                                           as student_key
    from enriched
    left join dim_student as as_of_version
        on
            enriched.student_id = as_of_version.student_id
            and enriched.effective_ts >= as_of_version.valid_from
            and enriched.effective_ts < as_of_version.valid_to
    left join dim_student as current_version
        on
            enriched.student_id = current_version.student_id
            and current_version.is_current
),

measures as (
    select
        *,
        iff(is_counted_for_credit, credit_hours, 0)                 as credits_attempted_calc
    from with_student
),

final as (
    select
        {{ key_hash(['student_id', 'section_id']) }}                as enrollment_key,
        student_key,
        coalesce(section_key, {{ var('unknown_key') }})             as section_key,
        coalesce(term_key, {{ var('unknown_key') }})                as term_key,
        coalesce(to_number(to_char(enroll_date, 'YYYYMMDD')), {{ var('unknown_key') }}) as enroll_date_key,
        enrollment_id,
        student_id,
        section_id,
        term_id,
        enroll_status,
        grade_letter,
        is_counted_for_credit,
        credits_attempted_calc::number(4, 1)                        as credits_attempted,
        iff(
            enroll_status = 'COMPLETED' and is_passing, credits_attempted_calc, 0
        )::number(4, 1)                                             as credits_earned,
        iff(
            enroll_status = 'COMPLETED' and counts_in_gpa, credits_attempted_calc, 0
        )::number(4, 1)                                             as gpa_credits,
        grade_point_value,
        iff(
            enroll_status = 'COMPLETED' and counts_in_gpa,
            grade_point_value * credits_attempted_calc,
            0
        )::number(6, 2)                                             as grade_points,
        source_enrollment_count,
        updated_at                                                  as source_updated_at
    from measures
)

select * from final
