-- Completeness: every distinct student × section in staging lands in the fact exactly once,
-- and the fact has no extra rows. Catches a bad join fanning out or dropping rows.
with

expected as (
    select count(*) as n
    from (
        select distinct student_id, section_id
        from {{ ref('stg_legacy_sis__enrollments') }}
        where
            student_id is not null
            and section_id is not null
    )
),

actual as (
    select count(*) as n from {{ ref('fact_enrollment') }}
)

select
    expected.n as expected_rows,
    actual.n as actual_rows
from expected
cross join actual
where expected.n <> actual.n
