with

source as (
    select * from {{ source('legacy_fin', 'tuition_payments') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by payment_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(payment_id)                       as payment_id,
        try_to_number(student_id)                       as student_id,
        upper(trim(term_id))                            as term_id,
        try_to_decimal(amount, 12, 2)                   as amount,
        upper(trim(payment_method))                     as payment_method,  -- CARD / ACH / AID / CHECK
        try_to_date(payment_date)                       as payment_date,
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
