-- Transaction fact: one row per tuition charge OR payment.
-- signed_amount: charges +, reversals − (already negative in the source), payments −,
-- so sum(signed_amount) per student = balance owed. Net tuition per term (MART_SPEC metric)
-- = sum(signed_amount) where transaction_type = 'CHARGE'.
with

charges as (
    select
        'CHARGE'                as transaction_type,
        charge_id               as transaction_id,
        student_id,
        term_id,
        charge_type,
        null::varchar           as payment_method,
        is_reversal,
        charge_date             as transaction_date,
        amount,
        amount                  as signed_amount
    from {{ ref('stg_legacy_fin__tuition_charges') }}
),

payments as (
    select
        'PAYMENT'               as transaction_type,
        payment_id              as transaction_id,
        student_id,
        term_id,
        null::varchar           as charge_type,
        payment_method,
        false                   as is_reversal,
        payment_date            as transaction_date,
        amount,
        -amount                 as signed_amount
    from {{ ref('stg_legacy_fin__tuition_payments') }}
),

transactions as (
    select * from charges
    union all
    select * from payments
),

dim_student as (
    select student_key, student_id, valid_from, valid_to, is_current
    from {{ ref('dim_student') }}
    where student_key <> {{ var('unknown_key') }}
),

dim_term as (
    select term_key, term_id
    from {{ ref('dim_term') }}
    where term_key <> {{ var('unknown_key') }}
),

final as (
    select
        {{ key_hash(['t.transaction_type', 't.transaction_id']) }}         as transaction_key,
        coalesce(as_of.student_key, cur.student_key, {{ var('unknown_key') }}) as student_key,
        coalesce(dt.term_key, {{ var('unknown_key') }})                     as term_key,
        coalesce(to_number(to_char(t.transaction_date, 'YYYYMMDD')), {{ var('unknown_key') }}) as transaction_date_key,
        t.transaction_type,
        t.transaction_id,
        t.student_id,
        t.term_id,
        t.charge_type,
        t.payment_method,
        t.is_reversal,
        t.transaction_date,
        t.amount::number(12, 2)                                             as amount,
        t.signed_amount::number(12, 2)                                      as signed_amount
    from transactions as t
    left join dim_student as as_of
        on
            t.student_id = as_of.student_id
            and t.transaction_date::timestamp_ntz >= as_of.valid_from
            and t.transaction_date::timestamp_ntz < as_of.valid_to
    left join dim_student as cur
        on
            t.student_id = cur.student_id
            and cur.is_current
    left join dim_term as dt
        on t.term_id = dt.term_id
)

select * from final
