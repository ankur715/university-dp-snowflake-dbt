-- Resolve enrollments to the fact grain: one row per student × section (term implied by section).
-- Rules (shared/MART_SPEC.md, fact_enrollment):
--   1. prefer a non-DROPPED enrollment over a DROPPED one (drop then re-enrol keeps the re-enrol)
--   2. then the latest updated_at, tie-break highest enrollment_id
--   3. term from the section; fall back to the enrollment's own (often null) term_id
with

enrollments as (
    select * from {{ ref('stg_legacy_sis__enrollments') }}
    where
        student_id is not null
        and section_id is not null
),

sections as (
    select section_id, course_id, term_id from {{ ref('stg_legacy_sis__sections') }}
),

courses as (
    select course_id, credit_hours from {{ ref('stg_legacy_sis__courses') }}
),

grades as (
    select enrollment_id, grade_letter from {{ ref('stg_legacy_sis__grades') }}
),

joined as (
    select
        e.enrollment_id,
        e.student_id,
        e.section_id,
        coalesce(s.term_id, e.term_id)                      as term_id,
        e.enroll_status,
        e.enroll_date,
        e.status_date,
        coalesce(e.credits_attempted, c.credit_hours)       as credit_hours,
        g.grade_letter,
        e.updated_at
    from enrollments as e
    left join sections as s
        on e.section_id = s.section_id
    left join courses as c
        on s.course_id = c.course_id
    left join grades as g
        on e.enrollment_id = g.enrollment_id
),

deduplicated as (
    select
        *,
        count(*) over (partition by student_id, section_id) as source_enrollment_count
    from joined
    qualify row_number() over (
        partition by student_id, section_id
        order by
            iff(enroll_status = 'DROPPED', 1, 0),
            updated_at desc,
            enrollment_id desc
    ) = 1
)

select * from deduplicated
