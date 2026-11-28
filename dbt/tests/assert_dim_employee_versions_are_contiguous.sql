-- SCD2 integrity for dim_employee: versions per employee neither overlap nor leave gaps, and
-- exactly one is current. (History comes from the source's job_history, so this also guards
-- the source contract.)
with versions as (
    select
        employee_id, valid_from, valid_to, is_current,
        lead(valid_from) over (partition by employee_id order by valid_from) as next_valid_from
    from {{ ref('dim_employee') }}
    where employee_key <> {{ var('unknown_key') }}
)

select employee_id, 'gap_or_overlap' as issue
from versions
where next_valid_from is not null and next_valid_from <> valid_to
union all
select employee_id, 'current_versions_' || count_if(is_current) as issue
from versions
group by employee_id
having count_if(is_current) <> 1
