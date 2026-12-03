# Runbook

Phase 1 covers setup and the manual ELT loop. Operations (alerts, failure handling, SLAs) are added
in Phase 3.

## 1. One-time setup

### 1.1 Neon (legacy source)
1. Create a free Neon project (region near you). Keep the default database `neondb`.
2. Copy the **direct** connection string (Dashboard → Connect → turn *Connection pooling* off).
   Server-side cursors and `COPY` need a real session, not PgBouncer.
3. Put it in `.env` as `NEON_DATABASE_URL`.
4. Load the source:
   ```bash
   python -m data_generator.generate --dry-run    # optional: inspect data_generator/out/*.csv
   python -m data_generator.generate --reset
   ```
5. (For the sibling repos) create the read-only `sibling_reader` role, using the SQL in
   `shared/SOURCE_CONTRACT.md` → "Consumer access".

### 1.2 Key pairs for the Snowflake service users
Run locally. Keys stay in `~/.snowflake/`, never in the repo. The reference setup uses
**unencrypted** keys (`openssl pkcs8 -topk8 -nocrypt ...`, file mode 600) so non-interactive jobs
need no passphrase secret; the commands below add AES-256 encryption if you prefer it (then set
`SNOWFLAKE_PRIVATE_KEY_PASSPHRASE`).
```bash
mkdir -p ~/.snowflake && chmod 700 ~/.snowflake
cd ~/.snowflake
for u in svc_nf_loader svc_nf_dbt; do
  openssl genrsa 2048 | openssl pkcs8 -topk8 -v2 aes256 -inform PEM -out ${u}.p8   # asks for a passphrase
  openssl rsa -in ${u}.p8 -pubout -out ${u}.pub
done
chmod 600 *.p8
# public key body for the ALTER USER statements (one line, no BEGIN/END):
grep -v "PUBLIC KEY" svc_nf_loader.pub | tr -d '\n'; echo
grep -v "PUBLIC KEY" svc_nf_dbt.pub | tr -d '\n'; echo
```

### 1.3 Snowflake
1. In a Snowsight worksheet, run `snowflake/00_setup.sql` as ACCOUNTADMIN (the script switches roles).
2. Paste both public key bodies into `snowflake/01_rbac.sql` **in the worksheet only** (don't commit
   them; they aren't secret, but the placeholders keep the file generic), uncomment the two
   `grant ... to user <YOUR_SNOWFLAKE_USER>` lines with your username, and run it.
3. Check: `desc user svc_nf_loader;` shows `RSA_PUBLIC_KEY_FP`.
4. `.env`: `SNOWFLAKE_ACCOUNT` is the `<orgname>-<account_name>` identifier. Get it with
   `select current_organization_name() || '-' || current_account_name();`
   (or Snowsight → account menu → *Connect a tool to Snowflake*). Use the same value in dbt Cloud.
   `SNOWFLAKE_PRIVATE_KEY_PATH=~/.snowflake/svc_nf_loader.p8` and the passphrase.

### 1.4 First load
```bash
python -m ingestion.extract_postgres      # no watermarks yet -> full extract
python -m ingestion.load_snowflake
```
Check in Snowsight:
```sql
select * from nf_raw.meta.load_log order by finished_at desc;
select * from nf_raw.meta.watermarks order by source_schema, source_table;
select count(*) from nf_raw.legacy_sis.enrollments;
```

### 1.5 dbt Cloud
1. Create a free Developer account → new project, subdirectory **`dbt`**.
2. Connection: Snowflake, account as above, database `NF_ANALYTICS`, warehouse `NF_WH`,
   role `NF_TRANSFORMER`.
3. Development credentials: auth method **Key pair**, user `SVC_NF_DBT`, paste the contents of
   `~/.snowflake/svc_nf_dbt.p8` and the passphrase; schema `dbt_dev`.
4. Connect the GitHub repo.
5. Deployment environment `Production`: same connection, key pair for `SVC_NF_DBT`, schema
   `analytics`. Under *Custom target name* set **`prod`** (so `generate_schema_name` writes to
   `staging` / `marts` / `snapshots` instead of prefixed schemas).
6. Job `nightly-build`: commands `dbt deps`, `dbt seed`, `dbt build`; no schedule yet.
7. In the IDE: `dbt deps && dbt build`. Expected first-run result: every model builds and all tests
   pass. The `accepted_values` test on `stg_legacy_sis__enrollments.enroll_status` is warn-only.

### 1.6 GitHub Actions secrets (for `elt_incremental.yml`)
| Secret | Value |
|---|---|
| `NEON_DATABASE_URL` | direct connection string |
| `SNOWFLAKE_ACCOUNT` | account identifier |
| `SNOWFLAKE_LOADER_PRIVATE_KEY` | full contents of `svc_nf_loader.p8` |
| `SNOWFLAKE_LOADER_PRIVATE_KEY_PASSPHRASE` | its passphrase |
| `SNOWFLAKE_DBT_PRIVATE_KEY` | contents of `svc_nf_dbt.p8` (unencrypted; used by the Soda step) |
| `DBT_CLOUD_ACCOUNT_ID`, `DBT_CLOUD_JOB_ID`, `DBT_CLOUD_API_TOKEN` | optional; triggers the job after a load (use a **service token** with Job Admin scope, not a personal token) |

Also add a repository **variable** (not a secret) `DBT_CLOUD_HOST` = the host from dbt Cloud →
Settings → Account → Access URL (for example `xx123.us1.dbt.com`). Cell-based accounts don't answer
on `cloud.getdbt.com`, so the trigger step fails without this variable.

## 2. Daily loop (manual in Phase 1)
```bash
python -m data_generator.daily_changes     # or --dry-run to preview
python -m ingestion.extract_postgres       # incremental: updated_at > hwm - 72h
python -m ingestion.load_snowflake
```
Then run the dbt Cloud job. `dim_student` should show new versions for the students whose major
changed:
```sql
select student_id, count(*) from nf_analytics.marts.dim_student
group by 1 having count(*) > 1 limit 20;
```

## 2a. Legacy nightly + parallel-run reconciliation (Phase 2)
Order matters: both sides must see the same source state.
```bash
python -m data_generator.daily_changes          # (optional) one day of source activity
legacy/jobs/nightly.sh                          # legacy mart, full refresh (~10 s)
python -m ingestion.extract_postgres && python -m ingestion.load_snowflake
# dbt Cloud: dbt build   (dev: dbt_dev_marts; prod job: MARTS)
python -m migration.reconcile --marts-schema dbt_dev_marts
```
`reconcile.py` exits 1 on any MISMATCH. Read `reconciliation/legacy_vs_snowflake.md`.

Legacy job exit codes (also in `legacy/jobs/lib/common.sh`):

| Code | Meaning | On-call action |
|---|---|---|
| 0 | success | none |
| 2 | configuration (missing env var, psql) | fix config, re-run |
| 3 | already running (lock held) | none; the scheduler skipped an overlapping run. If no process holds it, the next run clears the stale lock |
| 4 | upstream job has no SUCCESS for the business date | fix/re-run the upstream, then this job |
| 5 | SQL or QA failure | read `logs/<job>_<date>.log`; SQL files are transactional, so a re-run is safe |

Check the control table: `select * from legacy_rpt.job_runs order by run_id desc limit 20;`

Local note: Homebrew `psql` 15.4 on this laptop sends a malformed startup packet to Neon. The
jobs fall back to `legacy/jobs/lib/pysql.py` (psycopg) when no `psql` is on PATH; GitHub Actions
installs the real client.

## 2b. Operations: quality, freshness, alerts (Phase 3)
**Order of checks every night:** load → Soda on RAW (landed data usable?) → `dbt build`
(models correct? 104 tests) → `dbt source freshness` → reconcile (during the parallel run).

| Signal | Where | Thresholds | First action |
|---|---|---|---|
| Source freshness | `dbt source freshness`; `NF_GOVERNANCE.MONITORING.V_LOAD_HEALTH` | warn 26 h / error 50 h (reference tables 7 / 14 days) | Did `elt-incremental` run? Check `V_LOAD_FAILURES_7D`, then re-run the load |
| Soda on RAW | `elt-incremental` step "Data quality on RAW" | exit 1 = warnings (dbt still runs), 2 = failures (job stops) | Read the failed check; schema failures mean the source changed, so update the contract first |
| dbt tests | dbt Cloud job / Studio | any error fails the job | `dbt build --select <model>+` after fixing |
| Load failures | `NF_RAW.META.LOAD_LOG` status FAILED | any | Re-run the run dir; watermarks weren't advanced |
| Pipeline failure | GitHub issue labelled `pipeline-failure` (auto-opened, one per workflow, then comments) | any failed workflow run | Follow the run link; close the issue when green |
| Stale RAW (in Snowflake) | `ALERT_RAW_STALE` → `ALERT_EVENTS` | WARN/ERROR states | Suspended by default: `alter alert nf_governance.monitoring.alert_raw_stale resume;` |
| Cost | `V_WAREHOUSE_CREDITS_DAILY`; resource monitor `NF_MONTHLY_CAP` | notify 50/80%, suspend 100% of 10 credits | `V_SLOWEST_QUERIES_7D` for the culprit |
| dbt run history | `<db>.<obs schema>.DBT_RUN_LOG` (prod: `NF_ANALYTICS.OBSERVABILITY`) | — | `select status, count(*) from ... where invocation_id = ...` |

Run Soda locally (scratch venv, Python 3.11; not part of `requirements.txt`):
```bash
python3.11 -m venv /tmp/soda && /tmp/soda/bin/pip install soda-core-snowflake==3.5.6
SNOWFLAKE_ACCOUNT=... SODA_SNOWFLAKE_USER=SVC_NF_DBT SODA_SNOWFLAKE_ROLE=NF_TRANSFORMER \
SODA_SNOWFLAKE_PRIVATE_KEY_PATH=~/.snowflake/svc_nf_dbt.p8 \
/tmp/soda/bin/soda scan -d nf_raw_sis -c quality/soda/configuration.yml quality/soda/checks/legacy_sis.yml
```

Governance checks (see docs/security.md):
```sql
use secondary roles none;
use role nf_reporter_soe;   -- 3 departments, emails *****@domain
select count(*), count(distinct program_department_id) from nf_analytics.marts.dim_student;
```

## 3. Troubleshooting seen during setup
| Symptom | Cause / fix |
|---|---|
| dbt Cloud key-pair test: `failed parsing private key ... pkcs1PrivateKey` | The connection test runs the dbt v2 (Fusion) parser, which wants an **encrypted PKCS#8** key. Encrypt the same key: `openssl pkcs8 -topk8 -v2 aes256 -in svc_nf_dbt.p8 -out svc_nf_dbt_enc.p8` and supply the passphrase. No Snowflake change needed. |
| `invalid base64 in key body` / `key body is not PKCS#8 DER` | The Private key box doesn't hold the full PEM: it must include the `-----BEGIN/END ENCRYPTED PRIVATE KEY-----` lines (about 30 lines, ~1,900 chars). Clear the box and paste the whole file. |
| `pkcs8: incorrect password` | Passphrase mismatch. Chrome may autofill the passphrase box; clear it before pasting. |
| `GRANT ROLE ... TO USER IDENTIFIER($var)` fails | Not supported; build the statement and `EXECUTE IMMEDIATE` it (see `01_rbac.sql`). |
| Reloading a run reports `LOAD_SKIPPED` | Expected: COPY load metadata already has the file. The loader records `ALREADY_LOADED` and removes the re-staged file. |
| A key was pasted somewhere it shouldn't be | Rotate: new pair, `alter user ... set rsa_public_key = '<new>'`, `unset rsa_public_key_2`. Check `desc user` fingerprints. |

## 4. Recovery
| Situation | Action |
|---|---|
| Load failed for one table | Re-run `load_snowflake.py --run-dir landing/<run_id>`. The watermark for that table was not advanced, so the next extract also re-reads it. |
| Need to rebuild RAW from scratch | `truncate` the RAW tables, `delete from nf_raw.meta.watermarks`, then extract with `--full-refresh` and load. dbt staging dedupes. |
| Source reset (`generate.py --reset`) | Same as above. Also re-run the dbt snapshot in a clean state (`drop table ... snap_legacy_sis__students`) because the source history restarts. |
| Credit monitor hit 100% | Warehouse suspends. Check `snowflake.account_usage.query_history` for the cause before raising the quota. |

## 5. Teardown and resume (done 2026-12-03)
Stop everything that can spend money, keeping the data:
1. **Fivetran:** pause or delete connector `neon` in the Fivetran UI. Independently of the UI,
   cut it off at the source (done): `alter role fivetran_reader nologin;` in Neon, then terminate
   its sessions.
2. **Snowflake** (Snowsight, `ACCOUNTADMIN`): run [`snowflake/99_teardown.sql`](../snowflake/99_teardown.sql).
   It drops `NF_FIVETRAN` and its user/role, sets `NF_WH` to `AUTO_RESUME = FALSE` and suspends it.
   The temporary `NFRAW_CMP_*`, `FIVETRAN_CMP_*` and `COMPAT_*` schemas were already dropped by
   `SVC_NF_DBT`.
3. **GitHub:** `gh variable set DBT_CI_ENABLED --body false`,
   `gh workflow disable elt-incremental`, `gh workflow disable legacy-nightly` (done).
4. **Neon / dbt Cloud:** free tiers with nothing scheduled; Neon stays up as the shared source.

Resume: reverse each step (the commands are at the bottom of `99_teardown.sql`), then run
section 2 (daily loop) once to catch up. The 72-hour lookback won't cover a long pause, so
reset the watermarks first (`delete from nf_raw.meta.watermarks;`) for a full re-extract.
Dedup in staging makes that safe.

