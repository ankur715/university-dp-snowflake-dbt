-- Department dimension with the university → school → department hierarchy flattened.
-- Recursive CTE = the ANSI form of Oracle's
--   START WITH parent_department_id IS NULL CONNECT BY PRIOR department_id = parent_department_id
--   with SYS_CONNECT_BY_PATH(department_name, ' > ') and LEVEL.
with recursive

departments as (
    select * from {{ ref('stg_legacy_hr__departments') }}
),

hierarchy (department_id, hierarchy_level, hierarchy_path, school_office_id) as (
    select
        department_id,
        1,
        department_name::varchar(1000),
        null::number
    from departments
    where parent_department_id is null

    union all

    select
        child.department_id,
        parent.hierarchy_level + 1,
        (parent.hierarchy_path || ' > ' || child.department_name)::varchar(1000),
        iff(parent.hierarchy_level + 1 = 2, child.department_id, parent.school_office_id)
    from departments as child
    inner join hierarchy as parent
        on child.parent_department_id = parent.department_id
),

department_rows as (
    select
        {{ key_hash(['d.department_id']) }}                         as department_key,
        d.department_id,
        d.department_code,
        d.department_name,
        d.school_code,
        d.school_name,
        d.parent_department_id,
        parent.department_name                                      as parent_department_name,
        h.school_office_id,
        d.is_academic,
        h.hierarchy_level,
        case h.hierarchy_level
            when 1 then 'UNIVERSITY'
            when 2 then 'SCHOOL'
            else 'DEPARTMENT'
        end                                                         as hierarchy_level_name,
        h.hierarchy_path
    from departments as d
    left join departments as parent
        on d.parent_department_id = parent.department_id
    left join hierarchy as h
        on d.department_id = h.department_id
),

unknown_member as (
    select
        {{ var('unknown_key') }}    as department_key,
        -1                          as department_id,
        'UNK'                       as department_code,
        'Unknown'                   as department_name,
        null::varchar               as school_code,
        null::varchar               as school_name,
        null::number                as parent_department_id,
        null::varchar               as parent_department_name,
        null::number                as school_office_id,
        false                       as is_academic,
        null::number                as hierarchy_level,
        'Unknown'                   as hierarchy_level_name,
        'Unknown'                   as hierarchy_path
),

final as (
    select * from department_rows
    union all
    select * from unknown_member
)

select * from final
