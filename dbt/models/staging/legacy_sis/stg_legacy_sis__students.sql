with

source as (
    select * from {{ source('legacy_sis', 'students') }}
),

-- RAW is append-only (every extract appends changed rows): keep the latest version per student
latest as (
    select *
    from source
    qualify row_number() over (
        partition by student_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(student_id)                                   as student_id,
        upper(trim(student_number))                                 as student_number,
        initcap(trim(first_name))                                   as first_name,
        initcap(trim(last_name))                                    as last_name,
        nullif(initcap(trim(preferred_name)), '')                   as preferred_name,
        nullif(lower(trim(email)), '')                              as email,
        -- free-text legacy column; plausible range for a living student
        {{ parse_legacy_date('birth_dt', '1930-01-01', '2015-12-31') }} as birth_date,
        case upper(trim(gender))
            when 'F' then 'F'
            when 'FEMALE' then 'F'
            when 'M' then 'M'
            when 'MALE' then 'M'
            when 'X' then 'X'
            else 'U'
        end                                                         as gender,
        nullif(upper(trim(residency)), '')                          as residency,
        try_to_number(program_id)                                   as program_id,
        upper(trim(admit_term_id))                                  as admit_term_id,
        upper(trim(student_status))                                 as student_status,
        try_to_timestamp_tz(created_at)                             as created_at,
        try_to_timestamp_tz(updated_at)                             as updated_at,
        _loaded_at
    from latest
)

select * from final
