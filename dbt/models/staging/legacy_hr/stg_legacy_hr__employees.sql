with

source as (
    select * from {{ source('legacy_hr', 'employees') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by employee_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(employee_id)                      as employee_id,
        upper(trim(employee_number))                    as employee_number,
        initcap(trim(first_name))                       as first_name,
        initcap(trim(last_name))                        as last_name,
        nullif(lower(trim(email)), '')                  as email,
        try_to_date(hire_date)                          as hire_date,
        try_to_date(termination_date)                   as termination_date,
        -- known legacy defect: a few termination dates precede the hire date
        coalesce(try_to_date(termination_date) < try_to_date(hire_date), false) as has_invalid_termination,
        try_to_number(department_id)                    as department_id,
        try_to_number(position_id)                      as position_id,
        case upper(trim(employment_type))
            when 'FT' then 'FT'
            when 'PT' then 'PT'
            when 'ADJUNCT' then 'ADJUNCT'
            else 'UNKNOWN'
        end                                             as employment_type,
        try_to_decimal(annual_salary, 12, 2)            as annual_salary,      -- PII: staging only, not in marts
        try_to_timestamp_tz(updated_at)                 as updated_at,
        _loaded_at
    from latest
)

select * from final
