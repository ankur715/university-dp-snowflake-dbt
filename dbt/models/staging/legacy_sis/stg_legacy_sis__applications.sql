with

source as (
    select * from {{ source('legacy_sis', 'applications') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by application_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(application_id)                   as application_id,
        try_to_number(program_id)                       as program_id,
        upper(trim(term_id))                            as term_id,
        try_to_date(application_date)                   as application_date,
        try_to_date(admit_date)                         as admit_date,
        try_to_date(deposit_date)                       as deposit_date,
        try_to_number(enrolled_student_id)              as enrolled_student_id,
        upper(trim(application_status))                 as application_status,
        -- applicant name/email deliberately not carried forward: not needed for funnel analytics
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
