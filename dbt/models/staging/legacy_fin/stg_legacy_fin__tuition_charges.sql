with

source as (
    select * from {{ source('legacy_fin', 'tuition_charges') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by charge_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(charge_id)                        as charge_id,
        try_to_number(student_id)                       as student_id,
        upper(trim(term_id))                            as term_id,
        upper(trim(charge_type))                        as charge_type,
        try_to_decimal(amount, 12, 2)                   as amount,          -- reversals are negative in the source
        try_to_date(charge_date)                        as charge_date,
        upper(trim(is_reversal)) = 'Y'                  as is_reversal,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
