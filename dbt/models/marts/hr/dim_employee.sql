-- Employee dimension, SCD2 on department and position title.
-- Unlike dim_student (whose source overwrites the major, so a dbt snapshot builds the history),
-- HR keeps its own history in job_history: each assignment row IS a version. Name / email /
-- employment type are type 1 (current values from employees).
with

history as (
    select * from {{ ref('stg_legacy_hr__job_history') }}
),

employees as (
    select * from {{ ref('stg_legacy_hr__employees') }}
),

positions as (
    select * from {{ ref('stg_legacy_hr__positions') }}
),

departments as (
    select department_key, department_id
    from {{ ref('dim_department') }}
    where department_key <> {{ var('unknown_key') }}
),

employee_rows as (
    select
        {{ key_hash(['h.employee_id', 'h.job_history_id']) }}       as employee_key,
        h.employee_id,
        h.job_history_id,
        -- type 1
        e.employee_number,
        e.first_name,
        e.last_name,
        e.email,
        e.employment_type,
        e.hire_date,
        e.termination_date,
        e.has_invalid_termination,
        (e.termination_date is null or e.termination_date > current_date())
            and not e.has_invalid_termination                       as is_active_employee,
        -- type 2 (this assignment)
        h.department_id,
        coalesce(d.department_key, {{ var('unknown_key') }})        as department_key,
        h.position_id,
        coalesce(p.position_title, 'Unknown')                       as position_title,
        p.job_family,
        coalesce(p.is_faculty, false)                               as is_faculty,
        h.change_reason,
        h.effective_date                                            as valid_from,
        coalesce(dateadd(day, 1, h.end_date), '9999-12-31'::date)   as valid_to,
        h.end_date is null                                          as is_current
    from history as h
    left join employees as e
        on h.employee_id = e.employee_id
    left join positions as p
        on h.position_id = p.position_id
    left join departments as d
        on h.department_id = d.department_id
),

unknown_member as (
    select
        {{ var('unknown_key') }}            as employee_key,
        -1                                  as employee_id,
        -1                                  as job_history_id,
        'UNKNOWN'                           as employee_number,
        'Unknown'                           as first_name,
        'Unknown'                           as last_name,
        null::varchar                       as email,
        'UNKNOWN'                           as employment_type,
        null::date                          as hire_date,
        null::date                          as termination_date,
        false                               as has_invalid_termination,
        false                               as is_active_employee,
        -1                                  as department_id,
        {{ var('unknown_key') }}            as department_key,
        -1                                  as position_id,
        'Unknown'                           as position_title,
        null::varchar                       as job_family,
        false                               as is_faculty,
        null::varchar                       as change_reason,
        '1900-01-01'::date                  as valid_from,
        '9999-12-31'::date                  as valid_to,
        true                                as is_current
),

final as (
    select * from employee_rows
    union all
    select * from unknown_member
)

select * from final
