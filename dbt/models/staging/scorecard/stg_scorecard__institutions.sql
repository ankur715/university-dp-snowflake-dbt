-- College Scorecard (U.S. Dept. of Education) via ingestion/extract_api.py. One row per institution.
with

source as (
    select * from {{ source('scorecard', 'institutions') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by unitid
        order by _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(unitid)                           as unitid,
        trim(institution_name)                          as institution_name,
        trim(city)                                      as city,
        upper(trim(state))                              as state,
        try_to_number(ownership_code)                   as ownership_code,
        case try_to_number(ownership_code)
            when 1 then 'Public'
            when 2 then 'Private nonprofit'
            when 3 then 'Private for-profit'
        end                                             as ownership,
        try_to_number(locale_code)                      as locale_code,
        nullif(trim(school_url), '')                    as school_url,
        try_to_number(undergrad_enrollment)             as undergrad_enrollment,
        try_to_decimal(admission_rate, 6, 4)            as admission_rate,
        try_to_decimal(completion_rate_150, 6, 4)       as completion_rate_150,
        try_to_decimal(retention_rate_ft, 6, 4)         as retention_rate_ft,
        try_to_number(avg_net_price)                    as avg_net_price,
        try_to_number(tuition_in_state)                 as tuition_in_state,
        try_to_number(tuition_out_of_state)             as tuition_out_of_state,
        try_to_decimal(pell_grant_rate, 6, 4)           as pell_grant_rate,
        try_to_number(median_earnings_10yr)             as median_earnings_10yr,
        try_to_timestamp_tz(extracted_at)               as extracted_at,
        _loaded_at
    from latest
)

select * from final
