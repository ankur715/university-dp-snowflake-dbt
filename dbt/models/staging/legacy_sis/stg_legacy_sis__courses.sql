with

source as (
    select * from {{ source('legacy_sis', 'courses') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by course_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(course_id)                as course_id,
        upper(trim(subject_code))               as subject_code,
        trim(course_number)                     as course_number,
        trim(course_title)                      as course_title,
        try_to_decimal(credit_hours, 4, 1)      as credit_hours,
        try_to_number(department_id)            as department_id,
        upper(trim(course_level))               as course_level,
        try_to_timestamp_tz(updated_at)         as updated_at,
        _loaded_at
    from latest
)

select * from final
