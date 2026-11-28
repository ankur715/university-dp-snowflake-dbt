with

source as (
    select * from {{ source('legacy_sis', 'grades') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by enrollment_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(enrollment_id)                as enrollment_id,
        nullif(upper(trim(grade_letter)), '')       as grade_letter,
        -- kept for reconciliation against legacy reports only; marts use seeds/grade_scale.csv
        try_to_decimal(grade_points, 3, 2)          as grade_points_legacy,
        try_to_timestamp_tz(posted_at)              as posted_at,
        try_to_timestamp_tz(updated_at)             as updated_at,
        _loaded_at
    from latest
)

select * from final
