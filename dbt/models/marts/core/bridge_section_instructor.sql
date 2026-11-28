-- Bridge between sections and instructors for co-taught sections (many-to-many).
-- allocation_weight sums to 1.0 per section, so weighting a section-level measure by it
-- allocates (never double-counts) credit hours / enrollments across instructors:
--   sum(f.credits_attempted * b.allocation_weight) by instructor
with

assignments as (
    select * from {{ ref('stg_legacy_sis__section_instructors') }}
),

sections as (
    select section_key, section_id
    from {{ ref('dim_course_section') }}
    where section_key <> {{ var('unknown_key') }}
),

instructors as (
    select employee_key, employee_id
    from {{ ref('dim_employee') }}
    where is_current and employee_key <> {{ var('unknown_key') }}
),

final as (
    select
        {{ key_hash(['a.section_id', 'a.employee_id']) }}       as section_instructor_key,
        coalesce(s.section_key, {{ var('unknown_key') }})       as section_key,
        coalesce(i.employee_key, {{ var('unknown_key') }})      as employee_key,
        a.section_id,
        a.employee_id,
        a.instructor_role,
        a.allocation_weight::number(5, 4)                       as allocation_weight
    from assignments as a
    left join sections as s
        on a.section_id = s.section_id
    left join instructors as i
        on a.employee_id = i.employee_id
)

select * from final
