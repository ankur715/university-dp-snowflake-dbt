-- =============================================================================================
-- 20_rpt_term_summary.sql — full refresh of the registrar's term summary.
-- Depends on legacy_rpt.rpt_enrollment (the job wrapper checks today's SUCCESS first).
-- Oracle: NULLIF and ROUND behave the same; COUNT(DISTINCT ...) identical.
-- =============================================================================================
begin;

truncate table legacy_rpt.rpt_term_summary;

insert into legacy_rpt.rpt_term_summary (
    term_id, enrollment_rows, student_headcount, credits_attempted, credits_earned,
    gpa_credits, quality_points, term_gpa, refreshed_at
)
select
    term_id,
    count(*)                                                        as enrollment_rows,
    count(distinct case when credits_attempted > 0 then student_id end) as student_headcount,
    sum(credits_attempted)                                          as credits_attempted,
    sum(case when enroll_status = 'COMPLETED'
              and grade_letter is not null
              and grade_letter not in ('F', 'W', 'I', 'NP')
             then credits_attempted else 0 end)                     as credits_earned,
    sum(gpa_credits)                                                as gpa_credits,
    sum(quality_points)                                             as quality_points,
    round(sum(quality_points) / nullif(sum(gpa_credits), 0), 2)     as term_gpa,
    now()                                                           as refreshed_at
from legacy_rpt.rpt_enrollment
group by term_id;

commit;
