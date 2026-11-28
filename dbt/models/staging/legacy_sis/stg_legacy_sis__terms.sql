with

source as (
    select * from {{ source('legacy_sis', 'terms') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by term_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        upper(trim(term_id))                as term_id,
        trim(term_name)                     as term_name,
        trim(academic_year)                 as academic_year,
        upper(trim(term_season))            as term_season,
        try_to_date(start_date)             as start_date,
        try_to_date(end_date)               as end_date,
        try_to_date(census_date)            as census_date,
        try_to_timestamp_tz(updated_at)     as updated_at,
        _loaded_at
    from latest
)

select * from final
