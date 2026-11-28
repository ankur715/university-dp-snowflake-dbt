-- Peer institutions from the College Scorecard API (public federal data, no PII).
-- Northfield is fictional, so it has no Scorecard row: this dimension benchmarks against real
-- peers (default: New York four-year institutions), e.g. admission rate vs. our funnel.
with

institutions as (
    select * from {{ ref('stg_scorecard__institutions') }}
),

final as (
    select
        {{ key_hash(['unitid']) }}                                          as peer_key,
        unitid,
        institution_name,
        city,
        state,
        ownership,
        coalesce(ownership_code = 1, false)                                 as is_public,
        locale_code,
        school_url,
        undergrad_enrollment,
        case
            when undergrad_enrollment < 2000 then 'Small (<2k)'
            when undergrad_enrollment < 10000 then 'Medium (2k-10k)'
            when undergrad_enrollment is not null then 'Large (10k+)'
        end                                                                 as size_band,
        admission_rate,
        completion_rate_150,
        retention_rate_ft,
        avg_net_price,
        tuition_in_state,
        tuition_out_of_state,
        pell_grant_rate,
        median_earnings_10yr,
        extracted_at
    from institutions
)

select * from final
