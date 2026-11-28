-- One row per enrollment_id. Removes (a) exact duplicates double-posted by the legacy app and
-- (b) the extra copies RAW collects from overlapping incremental extracts.
-- Re-enrolment duplicates (two enrollment_ids for one student + section) are a business-grain
-- question and are resolved later, in int_enrollments__deduplicated.
with

source as (
    select * from {{ source('legacy_sis', 'enrollments') }}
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
        try_to_number(student_id)                   as student_id,
        try_to_number(section_id)                   as section_id,
        nullif(upper(trim(term_id)), '')            as term_id,
        case upper(trim(enroll_status))
            when 'ENROLLED' then 'ENROLLED'
            when 'ENR' then 'ENROLLED'
            when 'DROPPED' then 'DROPPED'
            when 'DRP' then 'DROPPED'
            when 'WITHDRAWN' then 'WITHDRAWN'
            when 'W' then 'WITHDRAWN'
            when 'COMPLETED' then 'COMPLETED'
            when 'CMP' then 'COMPLETED'
            else 'UNKNOWN'
        end                                         as enroll_status,
        trim(enroll_status)                         as enroll_status_raw,
        try_to_date(enroll_date)                    as enroll_date,
        try_to_date(status_date)                    as status_date,
        try_to_decimal(credits_attempted, 4, 1)     as credits_attempted,
        try_to_timestamp_tz(updated_at)             as updated_at,
        _loaded_at
    from latest
)

select * from final
