#!/usr/bin/env bash
# nf_simulate_source_day.sh — SIMULATION ONLY: one day of activity in the source system
# (major changes, adds/drops, late-arriving rows...). Not a legacy batch job; it stands in for
# the registrar's and HR's daytime OLTP work so the nightly jobs have changes to process.
# shellcheck source=lib/common.sh
source "$(dirname "$0")/lib/common.sh"

init_job
acquire_lock

PYTHON_BIN="${PYTHON_BIN:-$REPO_ROOT/.venv/bin/python}"
[ -x "$PYTHON_BIN" ] || PYTHON_BIN="$(command -v python3)"

cd "$REPO_ROOT"
if ! retry "$PYTHON_BIN" -m data_generator.daily_changes ${DAILY_CHANGES_ARGS:-} >>"$LOG_FILE" 2>&1; then
    die "$EXIT_ERROR" "daily_changes failed (see $LOG_FILE)"
fi
log INFO "$(grep -o 'committed: .*' "$LOG_FILE" | tail -1)"
