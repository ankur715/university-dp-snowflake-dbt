-- =============================================================================================
-- 10_rpt_enrollment.sql — full refresh of legacy_rpt.rpt_enrollment (legacy DataStage logic).
-- Runs in one transaction: readers see the old table until COMMIT, and a failure rolls back.
--
-- Legacy behaviour kept ON PURPOSE (reconcile.py explains the resulting differences):
--   * SELECT DISTINCT removes exact duplicate rows only. A drop + re-enrol pair (two
--     enrollment_ids, same student and section) stays as two rows.
--   * Quality points use the legacy-computed grades.grade_points (~1% wrong), not the letter.
--
-- Oracle equivalent of the status CASE:
--   DECODE(UPPER(TRIM(e.enroll_status)), 'ENR','ENROLLED', 'DRP','DROPPED', 'W','WITHDRAWN',
--          'CMP','COMPLETED', UPPER(TRIM(e.enroll_status)))
-- =============================================================================================
begin;

truncate table legacy_rpt.rpt_enrollment;

insert into legacy_rpt.rpt_enrollment (
    enrollment_id, student_id, section_id, term_id, enroll_status, credits_attempted,
    grade_letter, grade_points_legacy, quality_points, gpa_credits, refreshed_at
)
with enrollments as (
    select distinct
        e.enrollment_id,
        e.student_id,
        e.section_id,
        coalesce(s.term_id, e.term_id)                      as term_id,
        case upper(trim(e.enroll_status))
            when 'ENR' then 'ENROLLED'
            when 'DRP' then 'DROPPED'
            when 'W'   then 'WITHDRAWN'
            when 'CMP' then 'COMPLETED'
            else upper(trim(e.enroll_status))
        end                                                 as enroll_status,
        coalesce(e.credits_attempted, c.credit_hours)       as credit_hours
    from legacy_sis.enrollments e
    left join legacy_sis.sections s on s.section_id = e.section_id
    left join legacy_sis.courses  c on c.course_id  = s.course_id
)
select
    en.enrollment_id,
    en.student_id,
    en.section_id,
    en.term_id,
    en.enroll_status,
    case when en.enroll_status in ('ENROLLED', 'COMPLETED', 'WITHDRAWN')
         then en.credit_hours else 0 end                                    as credits_attempted,
    upper(trim(g.grade_letter))                                             as grade_letter,
    g.grade_points                                                          as grade_points_legacy,
    case when en.enroll_status = 'COMPLETED' and g.grade_points is not null
         then g.grade_points * en.credit_hours else 0 end                   as quality_points,
    case when en.enroll_status = 'COMPLETED' and g.grade_points is not null
         then en.credit_hours else 0 end                                    as gpa_credits,
    now()                                                                   as refreshed_at
from enrollments en
left join legacy_sis.grades g on g.enrollment_id = en.enrollment_id;

commit;
