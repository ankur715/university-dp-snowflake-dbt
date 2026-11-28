with

source as (
    select * from {{ source('legacy_sis', 'programs') }}
),

latest as (
    select *
    from source
    qualify row_number() over (
        partition by program_id
        order by try_to_timestamp_tz(updated_at) desc, _loaded_at desc
    ) = 1
),

final as (
    select
        try_to_number(program_id)           as program_id,
        upper(trim(program_code))           as program_code,
        trim(program_name)                  as program_name,
        upper(trim(degree_level))           as degree_level,
        try_to_number(department_id)        as department_id,
        upper(trim(is_active)) = 'Y'        as is_active,
        try_to_timestamp_tz(updated_at)     as updated_at,
        _loaded_at
    from latest
)

select * from final
