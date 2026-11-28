#!/usr/bin/env bash
# =============================================================================================
# common.sh — shared library for the Northfield legacy batch jobs.
# Sourced by every job. Works on bash 3.2 (macOS) and bash 5 (Ubuntu / GitHub Actions).
#
# Provides
#   log / die                 timestamped (UTC) logging to stdout + a per-job log file
#   acquire_lock              one instance per job (mkdir lock + PID, stale-lock recovery)
#   retry                     retry a command with exponential backoff
#   run_sql FILE              psql -f FILE with ON_ERROR_STOP, retried
#   sql_value "SQL"           single scalar result
#   job_start / job_finish    rows in legacy_rpt.job_runs (batch control table)
#   require_upstream JOB      fail with EXIT_DEPENDENCY unless JOB succeeded for this date
#
# Exit codes (documented contract for the scheduler / on-call):
#   0 success | 1 unexpected error | 2 configuration error | 3 already running (skipped)
#   4 upstream dependency not met | 5 SQL / QA failure
# =============================================================================================

EXIT_OK=0
EXIT_ERROR=1
EXIT_CONFIG=2
EXIT_LOCKED=3
EXIT_DEPENDENCY=4
EXIT_SQL=5

set -o errexit -o nounset -o pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JOBS_DIR="$(cd "$LIB_DIR/.." && pwd)"
REPO_ROOT="$(cd "$JOBS_DIR/../.." && pwd)"
SQL_DIR="$REPO_ROOT/legacy/sql"

JOB_NAME="${JOB_NAME:-$(basename "${0%.sh}")}"
BUSINESS_DATE="${BUSINESS_DATE:-$(date -u +%Y-%m-%d)}"
LOG_DIR="${LOG_DIR:-$REPO_ROOT/logs}"
LOCK_ROOT="${LOCK_ROOT:-${TMPDIR:-/tmp}/northfield_locks}"
RETRY_ATTEMPTS="${RETRY_ATTEMPTS:-3}"
RETRY_BASE_DELAY="${RETRY_BASE_DELAY:-5}"

mkdir -p "$LOG_DIR" "$LOCK_ROOT"
LOG_FILE="$LOG_DIR/${JOB_NAME}_${BUSINESS_DATE}.log"
RUN_ID=""
LOCK_DIR=""

# ---------------------------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------------------------
log() {   # log LEVEL message...
    local level="$1"; shift
    printf '%s [%-5s] [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$level" "$JOB_NAME" "$*" \
        | tee -a "$LOG_FILE"
}

die() {   # die EXIT_CODE message...
    local code="$1"; shift
    log ERROR "$*"
    exit "$code"
}

# ---------------------------------------------------------------------------------------------
# Configuration: env vars win; otherwise read KEY=VALUE lines from .env WITHOUT eval/source
# (a Postgres URL contains '&', which a shell would treat as "run in background").
# ---------------------------------------------------------------------------------------------
load_env_file() {
    local file="$REPO_ROOT/.env" key value
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|\#*) continue ;; esac
        key="${line%%=*}"; value="${line#*=}"
        case "$key" in *[!A-Za-z0-9_]*|'') continue ;; esac
        if [ -z "${!key:-}" ] && [ -n "$value" ]; then
            export "$key=$value"
        fi
    done < "$file"
}

find_psql() {
    # SQL_CLIENT=auto (default) uses psql when it is on PATH (Ubuntu runner / batch server),
    # otherwise lib/pysql.py, a psycopg-based stand-in with the same -f / -c behaviour.
    local mode="${SQL_CLIENT:-auto}"
    PYTHON_BIN="${PYTHON_BIN:-$REPO_ROOT/.venv/bin/python}"
    [ -x "$PYTHON_BIN" ] || PYTHON_BIN="$(command -v python3 || true)"
    if [ "$mode" = "psql" ] || { [ "$mode" = "auto" ] && command -v psql >/dev/null 2>&1; }; then
        SQL_CLIENT=psql
        PSQL_BIN="$(command -v psql)" || die "$EXIT_CONFIG" "psql not found (apt-get install postgresql-client)"
    elif [ -n "$PYTHON_BIN" ]; then
        SQL_CLIENT=python
    else
        die "$EXIT_CONFIG" "neither psql nor python3 is available"
    fi
    log INFO "sql client: $SQL_CLIENT"
}

init_job() {
    load_env_file
    [ -n "${NEON_DATABASE_URL:-}" ] || die "$EXIT_CONFIG" "NEON_DATABASE_URL is not set"
    find_psql
    export PGAPPNAME="northfield-legacy:${JOB_NAME}"
    export PGOPTIONS="-c timezone=UTC"
    export PGCONNECT_TIMEOUT=20
    trap on_exit EXIT
    trap 'die "$EXIT_ERROR" "interrupted"' INT TERM
    log INFO "start business_date=$BUSINESS_DATE host=$(hostname) pid=$$"
}

# ---------------------------------------------------------------------------------------------
# Locking: mkdir is atomic on every POSIX filesystem (flock isn't available on macOS).
# ---------------------------------------------------------------------------------------------
acquire_lock() {
    LOCK_DIR="$LOCK_ROOT/${JOB_NAME}.lock"
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        echo "$$" > "$LOCK_DIR/pid"
        return 0
    fi
    local holder
    holder="$(cat "$LOCK_DIR/pid" 2>/dev/null || echo '')"
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
        LOCK_DIR=""   # not ours: don't remove it on exit
        log WARN "already running (pid $holder); skipping"
        exit "$EXIT_LOCKED"
    fi
    log WARN "removing stale lock left by pid ${holder:-unknown}"
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR" && echo "$$" > "$LOCK_DIR/pid"
}

release_lock() {
    if [ -n "$LOCK_DIR" ] && [ -d "$LOCK_DIR" ]; then
        rm -rf "$LOCK_DIR"
    fi
}

# ---------------------------------------------------------------------------------------------
# Retry with exponential backoff (Neon computes cold-start; networks blip).
# ---------------------------------------------------------------------------------------------
retry() {   # retry cmd args...
    local attempt=1 delay="$RETRY_BASE_DELAY"
    while true; do
        if "$@"; then
            return 0
        fi
        if [ "$attempt" -ge "$RETRY_ATTEMPTS" ]; then
            log ERROR "failed after $attempt attempt(s): $1 ${2:-}"
            return 1
        fi
        log WARN "attempt $attempt failed; retrying in ${delay}s"
        sleep "$delay"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
    done
}

# ---------------------------------------------------------------------------------------------
# SQL helpers. The connection string is passed as an argument and never logged.
# ---------------------------------------------------------------------------------------------
_psql() {   # _psql [-A -t] (-f FILE | -c SQL)
    if [ "$SQL_CLIENT" = "psql" ]; then
        "$PSQL_BIN" "$NEON_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 "$@"
    else
        local a
        local args=()
        for a in "$@"; do
            case "$a" in -A|-t) ;; *) args+=("$a") ;; esac   # pysql output is already -At style
        done
        "$PYTHON_BIN" "$LIB_DIR/pysql.py" "${args[@]}"
    fi
}

run_sql() {   # run_sql FILE  — every SQL file is idempotent, so retrying is safe
    local file="$1"
    [ -f "$file" ] || die "$EXIT_CONFIG" "missing SQL file $file"
    log INFO "running $(basename "$file")"
    if ! retry _psql -f "$file" >>"$LOG_FILE" 2>&1; then
        die "$EXIT_SQL" "SQL failed: $(basename "$file") (see $LOG_FILE)"
    fi
}

sql_value() {   # sql_value "select ..."  -> prints one value
    retry _psql -A -t -c "$1"
}

sql_quote() {   # escape single quotes for a SQL literal
    printf "%s" "$1" | sed "s/'/''/g"
}

# ---------------------------------------------------------------------------------------------
# Batch control: legacy_rpt.job_runs
# ---------------------------------------------------------------------------------------------
job_start() {
    _psql -f "$SQL_DIR/00_rpt_schema.sql" >>"$LOG_FILE" 2>&1 \
        || die "$EXIT_SQL" "could not create legacy_rpt schema"
    RUN_ID="$(sql_value "insert into legacy_rpt.job_runs (job_name, business_date, status, host)
                         values ('$JOB_NAME', '$BUSINESS_DATE', 'RUNNING', '$(hostname)')
                         returning run_id;")"
    log INFO "job_runs.run_id=$RUN_ID"
}

job_finish() {   # job_finish STATUS ROWS MESSAGE
    [ -n "$RUN_ID" ] || return 0
    local status="$1" rows="${2:-null}" msg
    msg="$(sql_quote "${3:-}")"
    sql_value "update legacy_rpt.job_runs
               set status = '$status', rows_written = $rows, message = '$msg', ended_at = now()
               where run_id = $RUN_ID;" >/dev/null || log WARN "could not update job_runs"
    RUN_ID=""
}

require_upstream() {   # require_upstream JOB_NAME
    local upstream="$1" ok
    ok="$(sql_value "select count(*) from legacy_rpt.job_runs
                     where job_name = '$upstream' and business_date = '$BUSINESS_DATE'
                       and status = 'SUCCESS';")"
    if [ "${ok:-0}" -eq 0 ]; then
        die "$EXIT_DEPENDENCY" "upstream $upstream has no SUCCESS for $BUSINESS_DATE"
    fi
    log INFO "upstream $upstream OK for $BUSINESS_DATE"
}

# ---------------------------------------------------------------------------------------------
# Exit handler: mark the run FAILED if we die mid-way, always release the lock.
# ---------------------------------------------------------------------------------------------
on_exit() {
    local code=$?
    if [ "$code" -ne 0 ] && [ -n "$RUN_ID" ]; then
        job_finish FAILED null "exit code $code"
    fi
    release_lock
    if [ "$code" -eq 0 ]; then
        log INFO "end status=SUCCESS"
    else
        log ERROR "end status=FAILED exit_code=$code"
    fi
}
