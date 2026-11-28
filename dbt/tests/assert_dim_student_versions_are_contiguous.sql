-- SCD2 integrity: for each student, versions must neither overlap nor leave gaps
-- (each version's valid_to equals the next version's valid_from), and exactly one is current.
-- Returns offending rows; the test passes when it returns none.
with

versions as (
    select
        student_id,
        student_key,
        valid_from,
        valid_to,
        is_current,
        lead(valid_from) over (partition by student_id order by valid_from) as next_valid_from
    from {{ ref('dim_student') }}
    where student_key <> {{ var('unknown_key') }}
),

gaps_or_overlaps as (
    select student_id, student_key, 'gap_or_overlap' as issue
    from versions
    where
        next_valid_from is not null
        and next_valid_from <> valid_to
),

current_count as (
    select student_id, null::number as student_key, 'current_versions_' || count_if(is_current) as issue
    from versions
    group by student_id
    having count_if(is_current) <> 1
)

select * from gaps_or_overlaps
union all
select * from current_count
