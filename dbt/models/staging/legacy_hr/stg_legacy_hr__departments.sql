with

source as (
    select * from {{ source('legacy_hr', 'departments') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by department_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(department_id)                    as department_id,
        upper(trim(department_code))                    as department_code,
        -- fix only rows the legacy app SHOUTED or whispered; leave mixed case (e.g. "Dean's") alone
        iff(trim(department_name) = upper(trim(department_name)) or trim(department_name) = lower(trim(department_name)), initcap(trim(trim(department_name)), ' '), trim(trim(department_name))) as department_name,
        nullif(upper(trim(school_code)), '')            as school_code,
        nullif(trim(school_name), '')                   as school_name,
        try_to_number(parent_department_id)             as parent_department_id,
        upper(trim(is_academic)) = 'Y'                  as is_academic,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
