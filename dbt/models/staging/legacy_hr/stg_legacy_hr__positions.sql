with

source as (
    select * from {{ source('legacy_hr', 'positions') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by position_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(position_id)                      as position_id,
        upper(trim(position_code))                      as position_code,
        trim(position_title)                            as position_title,
        upper(trim(job_family))                         as job_family,
        upper(trim(is_faculty)) = 'Y'                   as is_faculty,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
