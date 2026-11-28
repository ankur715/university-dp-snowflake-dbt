-- Periodic snapshot: one row per active employee per month end.
-- Active = hired on/before the month end and not terminated by it. Employees whose termination
-- precedes their hire date (legacy defect) are excluded (MART_SPEC). Department / position are
-- taken from the dim_employee version valid on the month end.
with

month_ends as (
    select date_day as month_end_date
    from {{ ref('dim_date') }}
    where
        date_day = last_day(date_day)
        and date_day between '{{ var("headcount_start") }}'::date and current_date()
),

employees as (
    select employee_id, hire_date, termination_date, employment_type
    from {{ ref('stg_legacy_hr__employees') }}
    where not has_invalid_termination
),

versions as (
    select
        employee_key, employee_id, department_key, department_id, position_id, is_faculty,
        valid_from, valid_to
    from {{ ref('dim_employee') }}
    where employee_key <> {{ var('unknown_key') }}
),

active as (
    select m.month_end_date, e.employee_id, e.employment_type
    from month_ends as m
    inner join employees as e
        on
            m.month_end_date >= e.hire_date
            and (e.termination_date is null or m.month_end_date < e.termination_date)
),

final as (
    select
        {{ key_hash(['a.employee_id', 'a.month_end_date']) }}           as headcount_key,
        to_number(to_char(a.month_end_date, 'YYYYMMDD'))                as month_end_date_key,
        coalesce(v.employee_key, {{ var('unknown_key') }})              as employee_key,
        coalesce(v.department_key, {{ var('unknown_key') }})            as department_key,
        a.employee_id,
        v.department_id,
        v.position_id,
        coalesce(v.is_faculty, false)                                   as is_faculty,
        a.employment_type,
        a.month_end_date,
        to_char(a.month_end_date, 'YYYY-MM')                            as year_month,
        1                                                               as headcount,
        case a.employment_type
            when 'FT' then 1.0
            when 'PT' then 0.5
            when 'ADJUNCT' then 0.25
            else 1.0
        end::number(3, 2)                                               as fte
    from active as a
    left join versions as v
        on
            a.employee_id = v.employee_id
            and a.month_end_date >= v.valid_from
            and a.month_end_date < v.valid_to
)

select * from final
