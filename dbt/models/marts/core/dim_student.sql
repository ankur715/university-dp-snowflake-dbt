-- SCD2 on major (from the snapshot) + type-1 attributes (current values from staging).
-- The first captured version of each student is back-dated to 1900-01-01 so enrollments that
-- predate the first snapshot still find a version (the source holds no earlier history).
with

snapshot_versions as (
    select
        student_id,
        program_id,
        dbt_scd_id,
        dbt_valid_from::timestamp_ntz   as dbt_valid_from,
        dbt_valid_to::timestamp_ntz     as dbt_valid_to
    from {{ ref('snap_legacy_sis__students') }}
),

students as (
    select * from {{ ref('stg_legacy_sis__students') }}
),

programs as (
    select * from {{ ref('stg_legacy_sis__programs') }}
),

versions as (
    select
        student_id,
        program_id,
        dbt_scd_id,
        iff(
            row_number() over (partition by student_id order by dbt_valid_from) = 1,
            '1900-01-01 00:00:00'::timestamp_ntz,
            dbt_valid_from
        )                                                           as valid_from,
        coalesce(dbt_valid_to, '9999-12-31 00:00:00'::timestamp_ntz) as valid_to,
        dbt_valid_to is null                                        as is_current
    from snapshot_versions
),

student_rows as (
    select
        {{ key_hash(['versions.student_id', 'versions.dbt_scd_id']) }} as student_key,
        versions.student_id,
        -- type 1
        students.student_number,
        students.first_name,
        students.last_name,
        students.preferred_name,
        students.email,
        students.birth_date,
        students.gender,
        students.residency,
        students.admit_term_id,
        students.student_status,
        -- type 2
        versions.program_id,
        coalesce(programs.program_code, 'UNKNOWN')                  as program_code,
        coalesce(programs.program_name, 'Unknown')                  as program_name,
        coalesce(programs.degree_level, 'Unknown')                  as degree_level,
        programs.department_id                                      as program_department_id,
        versions.valid_from,
        versions.valid_to,
        versions.is_current
    from versions
    left join students
        on versions.student_id = students.student_id
    left join programs
        on versions.program_id = programs.program_id
),

unknown_member as (
    select
        {{ var('unknown_key') }}                    as student_key,
        -1                                          as student_id,
        'UNKNOWN'                                   as student_number,
        'Unknown'                                   as first_name,
        'Unknown'                                   as last_name,
        null::varchar                               as preferred_name,
        null::varchar                               as email,
        null::date                                  as birth_date,
        'U'                                         as gender,
        null::varchar                               as residency,
        null::varchar                               as admit_term_id,
        'Unknown'                                   as student_status,
        -1                                          as program_id,
        'UNKNOWN'                                   as program_code,
        'Unknown'                                   as program_name,
        'Unknown'                                   as degree_level,
        null::number                                as program_department_id,
        '1900-01-01 00:00:00'::timestamp_ntz        as valid_from,
        '9999-12-31 00:00:00'::timestamp_ntz        as valid_to,
        true                                        as is_current
),

final as (
    select * from student_rows
    union all
    select * from unknown_member
)

select * from final
