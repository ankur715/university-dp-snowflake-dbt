#!/usr/bin/env bash
# nf_rpt_enrollment.sh — rebuild legacy_rpt.rpt_enrollment (full refresh).
# Legacy origin: DataStage parallel job DS_SIS_ENROLL_FACT (see migration/job_inventory.csv).
# New platform: ingestion/ + dbt fact_enrollment.
# shellcheck source=lib/common.sh
source "$(dirname "$0")/lib/common.sh"

init_job
acquire_lock
job_start

run_sql "$SQL_DIR/10_rpt_enrollment.sql"
rows="$(sql_value "select count(*) from legacy_rpt.rpt_enrollment;")"

job_finish SUCCESS "$rows" "full refresh"
log INFO "rpt_enrollment rows=$rows"
