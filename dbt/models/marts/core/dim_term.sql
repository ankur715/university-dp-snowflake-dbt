with

terms as (
    select * from {{ ref('stg_legacy_sis__terms') }}
),

term_rows as (
    select
        {{ key_hash(['term_id']) }}                                 as term_key,
        term_id,
        term_name,
        academic_year,
        term_season,
        start_date,
        end_date,
        census_date,
        row_number() over (order by start_date)                     as term_sequence,
        coalesce(current_date() between start_date and end_date, false) as is_current_term
    from terms
),

unknown_member as (
    select
        {{ var('unknown_key') }}    as term_key,
        'UNKNOWN'                   as term_id,
        'Unknown'                   as term_name,
        'Unknown'                   as academic_year,
        'Unknown'                   as term_season,
        null::date                  as start_date,
        null::date                  as end_date,
        null::date                  as census_date,
        null::integer               as term_sequence,
        false                       as is_current_term
),

final as (
    select * from term_rows
    union all
    select * from unknown_member
)

select * from final
