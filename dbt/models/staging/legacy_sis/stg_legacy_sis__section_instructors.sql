with

source as (
    select * from {{ source('legacy_sis', 'section_instructors') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by section_id, employee_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(section_id)                       as section_id,
        try_to_number(employee_id)                      as employee_id,
        upper(trim(instructor_role))                    as instructor_role,
        try_to_decimal(allocation_pct, 5, 2)            as allocation_pct,
        try_to_decimal(allocation_pct, 5, 2) / 100      as allocation_weight,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
