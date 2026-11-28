#!/usr/bin/env bash
# nf_rpt_student_current.sh — overwrite legacy_rpt.rpt_student_current (no history).
# Legacy origin: DataStage job DS_SIS_STUDENT_DIM. New platform: snapshot + dbt dim_student (SCD2).
# shellcheck source=lib/common.sh
source "$(dirname "$0")/lib/common.sh"

init_job
acquire_lock
job_start

run_sql "$SQL_DIR/30_rpt_student_current.sql"
rows="$(sql_value "select count(*) from legacy_rpt.rpt_student_current;")"

job_finish SUCCESS "$rows" "full refresh"
log INFO "rpt_student_current rows=$rows"
