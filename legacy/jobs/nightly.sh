#!/usr/bin/env bash
# =============================================================================================
# nightly.sh — the legacy nightly sequence (DataStage sequence job SEQ_NIGHTLY in the old world).
#
#   [--simulate-source-day]  nf_simulate_source_day   (simulation of daytime OLTP activity)
#                            nf_rpt_enrollment
#                            nf_rpt_student_current
#                            nf_rpt_term_summary      (depends on the two above; runs QA)
#
# Stops at the first failure and exits with that job's code, so cron / GitHub Actions /
# on-call see exactly which contract was broken (see lib/common.sh for exit codes).
# =============================================================================================
JOB_NAME=nightly
# shellcheck source=lib/common.sh
source "$(dirname "$0")/lib/common.sh"

SIMULATE=0
for arg in "$@"; do
    case "$arg" in
        --simulate-source-day) SIMULATE=1 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) die "$EXIT_CONFIG" "unknown argument: $arg" ;;
    esac
done

load_env_file
[ -n "${NEON_DATABASE_URL:-}" ] || die "$EXIT_CONFIG" "NEON_DATABASE_URL is not set"
acquire_lock
trap 'release_lock' EXIT
export BUSINESS_DATE LOG_DIR

steps="nf_rpt_enrollment nf_rpt_student_current nf_rpt_term_summary"
[ "$SIMULATE" -eq 1 ] && steps="nf_simulate_source_day $steps"

log INFO "nightly start business_date=$BUSINESS_DATE steps: $steps"
started=$(date -u +%s)
for step in $steps; do
    t0=$(date -u +%s)
    set +o errexit
    JOB_NAME="$step" "$JOBS_DIR/$step.sh"
    rc=$?
    set -o errexit
    log INFO "step $step exit=$rc elapsed=$(( $(date -u +%s) - t0 ))s"
    if [ "$rc" -ne 0 ]; then
        log ERROR "nightly aborted at $step (exit $rc)"
        exit "$rc"
    fi
done
log INFO "nightly SUCCESS in $(( $(date -u +%s) - started ))s"
