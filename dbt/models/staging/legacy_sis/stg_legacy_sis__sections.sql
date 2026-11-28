with

source as (
    select * from {{ source('legacy_sis', 'sections') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by section_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(section_id)                           as section_id,
        try_to_number(course_id)                            as course_id,
        upper(trim(term_id))                                as term_id,
        lpad(trim(section_number), 3, '0')                  as section_number,
        try_to_number(primary_instructor_id)                as primary_instructor_id,
        -- 'In-Person', 'in person', 'INPERSON', 'online', 'Hybrid' ...
        case regexp_replace(upper(trim(modality)), '[^A-Z]', '')
            when 'INPERSON' then 'IN_PERSON'
            when 'ONLINE' then 'ONLINE'
            when 'HYBRID' then 'HYBRID'
            else 'UNKNOWN'
        end                                                 as modality,
        try_to_number(capacity)                             as capacity,
        try_to_timestamp_tz(updated_at)                     as updated_at,
        _loaded_at
    from latest
)

select * from final
