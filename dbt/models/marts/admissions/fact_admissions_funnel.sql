-- Accumulating snapshot: one row per application, updated in place as it reaches milestones
-- (applied → admitted → deposited → enrolled). Milestone date keys are -1 until reached;
-- lag measures are null until both ends exist.
with

applications as (
    select * from {{ ref('stg_legacy_sis__applications') }}
),

dim_term as (
    select term_key, term_id, start_date
    from {{ ref('dim_term') }}
    where term_key <> {{ var('unknown_key') }}
),

current_students as (
    select student_key, student_id
    from {{ ref('dim_student') }}
    where is_current and student_key <> {{ var('unknown_key') }}
),

enriched as (
    select
        a.*,
        t.term_key,
        s.student_key,
        iff(a.enrolled_student_id is not null, t.start_date, null)        as enrolled_date
    from applications as a
    left join dim_term as t
        on a.term_id = t.term_id
    left join current_students as s
        on a.enrolled_student_id = s.student_id
),

final as (
    select
        {{ key_hash(['application_id']) }}                                  as application_key,
        coalesce(term_key, {{ var('unknown_key') }})                        as term_key,
        coalesce(student_key, {{ var('unknown_key') }})                     as student_key,
        coalesce(to_number(to_char(application_date, 'YYYYMMDD')), {{ var('unknown_key') }}) as applied_date_key,
        coalesce(to_number(to_char(admit_date, 'YYYYMMDD')), {{ var('unknown_key') }})       as admitted_date_key,
        coalesce(to_number(to_char(deposit_date, 'YYYYMMDD')), {{ var('unknown_key') }})     as deposited_date_key,
        coalesce(to_number(to_char(enrolled_date, 'YYYYMMDD')), {{ var('unknown_key') }})    as enrolled_date_key,
        application_id,
        program_id,
        term_id,
        enrolled_student_id,
        application_status,
        1                                                                   as application_count,
        (admit_date is not null)                                            as is_admitted,
        (deposit_date is not null)                                          as is_deposited,
        (enrolled_student_id is not null)                                   as is_enrolled,
        datediff('day', application_date, admit_date)                       as days_to_admit,
        datediff('day', admit_date, deposit_date)                           as days_admit_to_deposit,
        datediff('day', application_date, enrolled_date)                    as days_application_to_enroll
    from enriched
)

select * from final
