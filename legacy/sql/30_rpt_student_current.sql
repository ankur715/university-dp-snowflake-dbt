-- =============================================================================================
-- 30_rpt_student_current.sql — nightly overwrite of the current student/major snapshot.
-- No history: yesterday's major is gone after this runs (the reason dim_student is SCD2).
-- =============================================================================================
begin;

truncate table legacy_rpt.rpt_student_current;

insert into legacy_rpt.rpt_student_current (
    student_id, student_number, student_status, program_id, program_code, program_name,
    refreshed_at
)
select
    s.student_id,
    upper(trim(s.student_number)),
    upper(trim(s.student_status)),
    s.program_id,
    coalesce(upper(trim(p.program_code)), 'UNKNOWN'),
    coalesce(trim(p.program_name), 'Unknown'),
    now()
from legacy_sis.students s
left join legacy_sis.programs p on p.program_id = s.program_id;

commit;
