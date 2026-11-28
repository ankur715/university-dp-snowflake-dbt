with

sections as (
    select * from {{ ref('stg_legacy_sis__sections') }}
),

courses as (
    select * from {{ ref('stg_legacy_sis__courses') }}
),

section_rows as (
    select
        {{ key_hash(['sections.section_id']) }}                     as section_key,
        sections.section_id,
        sections.section_number,
        sections.term_id,
        sections.course_id,
        courses.subject_code,
        courses.course_number,
        courses.subject_code || ' ' || courses.course_number        as course_code,
        courses.course_title,
        courses.credit_hours,
        courses.course_level,
        courses.department_id,
        sections.primary_instructor_id                              as primary_instructor_employee_id,
        sections.modality,
        sections.capacity
    from sections
    left join courses
        on sections.course_id = courses.course_id
),

unknown_member as (
    select
        {{ var('unknown_key') }}    as section_key,
        -1                          as section_id,
        'UNK'                       as section_number,
        'UNKNOWN'                   as term_id,
        -1                          as course_id,
        'UNK'                       as subject_code,
        'UNK'                       as course_number,
        'Unknown'                   as course_code,
        'Unknown'                   as course_title,
        null::number(4, 1)          as credit_hours,
        'Unknown'                   as course_level,
        null::number                as department_id,
        null::number                as primary_instructor_employee_id,
        'Unknown'                   as modality,
        null::number                as capacity
),

final as (
    select * from section_rows
    union all
    select * from unknown_member
)

select * from final
