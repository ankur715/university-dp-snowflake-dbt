-- =============================================================================================
-- 90_qa_checks.sql — post-load sanity checks. RAISE EXCEPTION makes psql exit non-zero
-- (ON_ERROR_STOP), which the job wrapper turns into exit code 5 and a FAILED job_runs row.
-- Oracle equivalent: an anonymous PL/SQL block with RAISE_APPLICATION_ERROR(-20001, ...).
-- =============================================================================================
do $$
declare
    v_rpt      bigint;
    v_src      bigint;
    v_terms    bigint;
    v_students bigint;
begin
    select count(*) into v_rpt from legacy_rpt.rpt_enrollment;
    select count(distinct enrollment_id) into v_src from legacy_sis.enrollments;
    if v_rpt = 0 then
        raise exception 'QA: rpt_enrollment is empty';
    end if;
    if v_rpt <> v_src then
        raise exception 'QA: rpt_enrollment has % rows, source has % distinct enrollment_ids', v_rpt, v_src;
    end if;

    select count(*) into v_terms from legacy_rpt.rpt_term_summary;
    if v_terms = 0 then
        raise exception 'QA: rpt_term_summary is empty';
    end if;

    select count(*) into v_students from legacy_rpt.rpt_student_current;
    if v_students <> (select count(*) from legacy_sis.students) then
        raise exception 'QA: rpt_student_current row count does not match legacy_sis.students';
    end if;

    raise notice 'QA passed: rpt_enrollment=%, terms=%, students=%', v_rpt, v_terms, v_students;
end
$$;
