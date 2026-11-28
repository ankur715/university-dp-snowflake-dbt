with

source as (
    select * from {{ source('legacy_hr', 'job_history') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by job_history_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(job_history_id)                   as job_history_id,
        try_to_number(employee_id)                      as employee_id,
        try_to_number(department_id)                    as department_id,
        try_to_number(position_id)                      as position_id,
        try_to_date(effective_date)                     as effective_date,
        try_to_date(end_date)                           as end_date,
        upper(trim(change_reason))                      as change_reason,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
