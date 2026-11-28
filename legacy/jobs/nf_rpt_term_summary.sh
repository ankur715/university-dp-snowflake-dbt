#!/usr/bin/env bash
# nf_rpt_term_summary.sh — rebuild the registrar's term summary, then run QA checks.
# Depends on nf_rpt_enrollment and nf_rpt_student_current having succeeded for BUSINESS_DATE.
# Legacy origin: SQL*Plus script RPT_TERM_SUMMARY.sql + QA_POSTLOAD.sql.
# New platform: queries on fact_enrollment + dbt tests.
# shellcheck source=lib/common.sh
source "$(dirname "$0")/lib/common.sh"

init_job
acquire_lock
require_upstream nf_rpt_enrollment
require_upstream nf_rpt_student_current
job_start

run_sql "$SQL_DIR/20_rpt_term_summary.sql"
run_sql "$SQL_DIR/90_qa_checks.sql"
rows="$(sql_value "select count(*) from legacy_rpt.rpt_term_summary;")"

job_finish SUCCESS "$rows" "full refresh + QA passed"
log INFO "rpt_term_summary rows=$rows"
