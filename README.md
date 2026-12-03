# Northfield University data platform: Snowflake + dbt

A portfolio project that migrates a legacy university batch pipeline (on-prem ETL + Oracle-style
database + shell scripts) to **Snowflake + dbt** using a custom watermark-based ELT, compared
head to head with a managed Fivetran connector.

> **Northfield University is fictional.** All people, courses and money are synthetic (Faker).

This is repo 1 of 3. The other two build the **same warehouse from the same source** on other platforms:

| Repo | Target | Role |
|---|---|---|
| **university-dp-snowflake-dbt** (this one) | Snowflake + dbt (+ Fivetran) | **Owns the shared legacy source** |
| university-dp-databricks | Databricks (Delta, Unity Catalog, Lakeflow) | Reads the same Neon source |
| university-dp-fabric | Microsoft Fabric (Lakehouse, Warehouse, Power BI) | Reads the same Neon source |

Cross-repo contracts: [`shared/SOURCE_CONTRACT.md`](shared/SOURCE_CONTRACT.md) (what the source
looks like) and [`shared/MART_SPEC.md`](shared/MART_SPEC.md) (what every repo must build, and how
the three reconcile).

## Architecture

```mermaid
flowchart LR
    subgraph SRC["Legacy source (Neon Postgres)"]
        GEN["data_generator/<br/>generate.py + daily_changes.py"] --> SIS[(legacy_sis)]
        GEN --> HR[(legacy_hr)]
        GEN --> FIN[(legacy_fin)]
    end

    subgraph GHA["GitHub Actions (Ubuntu)"]
        EXT["extract_postgres.py<br/>updated_at > hwm - 72h"] --> FILES["gzip CSV + manifest"]
        FILES --> LOAD["load_snowflake.py<br/>PUT → COPY INTO → advance hwm"]
    end

    SIS & HR & FIN --> EXT

    subgraph SF["Snowflake (X-Small, auto-suspend 60 s, 10-credit cap)"]
        STAGE["@NF_RAW.META.LANDING"] --> RAW[("NF_RAW<br/>append-only, VARCHAR")]
        META[("NF_RAW.META<br/>watermarks · load_log")]
        subgraph DBT["NF_ANALYTICS (dbt)"]
            STG["staging<br/>dedupe · type · clean"] --> INT["intermediate<br/>grain resolution"]
            STG --> SNAP["snapshots<br/>SCD2 on major"]
            INT --> MARTS["marts<br/>dim_student · dim_term · dim_course_section<br/>dim_date · fact_enrollment"]
            SNAP --> MARTS
        end
        RAW --> STG
        FTDB[("NF_FIVETRAN<br/>typed tables → compat views")] -. Phase 6 comparison .-> STG
    end

    LOAD --> STAGE
    LOAD --> META
    MARTS --> BI["NF_REPORTER<br/>BI / analysts"]
    CLOUD["dbt Cloud<br/>dev + jobs"] -. runs .-> DBT
    SIS & HR & FIN -. query-based sync .-> FT["Fivetran connector<br/>(Phase 6)"]
    FT -.-> FTDB
```

## What's here (Phases 1–6)
| Path | What |
|---|---|
| `data_generator/` | Faker → Neon. `generate.py` (initial load: 2,000 students, 3 terms, HR, finance, admissions, with deliberate mess) and `daily_changes.py` (major changes, transfers, adds/drops, late-arriving rows) |
| `shared/` | Source contract and mart spec shared with the sibling repos |
| `snowflake/00_setup.sql`, `01_rbac.sql` | Warehouse + resource monitor, databases, stage, file format, control tables; roles, key-pair service users, grants |
| `ingestion/` | Incremental Postgres extractor (watermark + lookback, streaming server-side cursor), College Scorecard REST extractor (pagination, rate limits, backoff), and one loader for both (PUT/COPY, schema-drift handling, row-count check, load log) |
| `dbt/` | 17 staging models (SIS, HR, finance, Scorecard); SCD2 `dim_student` (snapshot) and `dim_employee` (from job history); `dim_department` (recursive hierarchy), `dim_term`, `dim_course_section`, `dim_date`, `dim_peer_institution`; `bridge_section_instructor`; facts: enrollment (transaction), tuition (transaction), headcount (periodic snapshot), admissions funnel (accumulating snapshot); 200+ tests; governance post-hooks; run log |
| `legacy/` | The legacy nightly batch, reproduced: bash jobs with UTC logging, lock files, retries, documented exit codes and a `job_runs` control table; full-refresh SQL building the `legacy_rpt` mart; `crontab.txt` |
| `migration/` | `job_inventory.csv` (15 legacy jobs mapped to new components and waves), `reconcile.py` (legacy vs Snowflake, with measured known differences), `cutover_plan.md`; Phase 6: `fivetran_compat.py` (typed Fivetran tables → VARCHAR RAW shape) and `compare_fivetran.py` (row-by-row diff of both builds) |
| `quality/soda/` | Soda Core checks on RAW: volume, freshness, schema contract, mess budgets (run before dbt) |
| `snowflake/02–05` | Masking + row access policies (`NF_GOVERNANCE`), network rule/policy, monitoring views + suspended alert; isolated `NF_FIVETRAN` database, role and key-pair user |
| `reconciliation/` | Latest `metrics.csv` (shared cross-platform format) and the legacy-vs-Snowflake report |
| `.github/workflows/` | `ci.yml` (sqlfluff → slim CI → deploy on merge → CI schema cleanup), `elt_incremental.yml` (extract → load → Soda → optional dbt Cloud job), `legacy_nightly.yml` (bash jobs on Ubuntu with real `psql`); all open a GitHub issue on failure |
| `.sqlfluff`, `dbt/profiles.yml`, `scripts/` | Lint config (no warehouse needed), env-var-only dbt profile for CI/prod, one-shot secrets setup |
| `docs/` | Runbook (setup + operations), architecture decisions, security, networking, CI/CD, [Fivetran comparison](docs/fivetran_comparison.md), generated data dictionary, interview talking points |

## Quick start
Full steps, including the Snowflake/dbt Cloud UI clicks, are in [`docs/runbook.md`](docs/runbook.md).

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env    # fill in NEON_DATABASE_URL and the Snowflake values

python -m data_generator.generate --dry-run     # look at the CSVs first (no database)
python -m data_generator.generate --reset       # load Neon (drops + recreates legacy schemas)
python -m ingestion.extract_postgres            # first run = full extract
python -m ingestion.load_snowflake
python -m data_generator.daily_changes          # make a day of changes, then extract/load again
```
Then run `dbt build` in dbt Cloud.

## Phase 1 results (live run, 2026-11-28)
| | |
|---|---|
| Source | 17 tables, 64,021 rows in Neon, with deliberate mess (177 duplicate rows, 108 re-enrolments, 13 status spellings, 399 non-ISO birth dates) |
| First load | Full extract + `COPY INTO`: 64,021 rows, 17/17 tables, row counts verified; re-running the same files is a no-op (`ALREADY_LOADED`) |
| Incremental | After one day of changes: 2,770 rows re-read (72 h lookback) instead of 64,021 |
| dbt | `dbt build` in dbt Cloud: **96/96 pass** (13 models, 80 tests, 1 seed, 1 snapshot) |
| Marts | `fact_enrollment` 17,481 rows, one per student × section, zero unknown keys; `dim_student` keeps 2 versions for each of the 20 students whose major changed |

## Phase 2 results: parallel run (2026-11-28)
| | |
|---|---|
| Legacy nightly | `legacy/jobs/nightly.sh`: 3 jobs, 11 s, all SUCCESS in `legacy_rpt.job_runs`. Exit codes 0/2/3/4/5 exercised (success, config, lock held, upstream missing, SQL failure); stale-lock recovery tested |
| Reconciliation | **20 comparisons: 14 MATCH, 6 EXPLAINED, 0 MISMATCH** ([report](reconciliation/legacy_vs_snowflake.md)) |
| Explained | R1: legacy keeps both rows of a drop + re-enrol pair (+113 rows). R2: legacy grade points use a ~1%-wrong column (+33.90 / +19.90 per term). Both sized from the source on every run |

## Phase 3 results: quality, observability, security (2026-11-28)
| | |
|---|---|
| dbt | **104/104 pass** (+8 `dbt_expectations`: ranges, regex, row-count bounds, date-pair order); source freshness 11/11 within the 26 h SLA |
| Soda on RAW | legacy_sis 16/16 pass; legacy_hr 9 pass + 1 **warn** (2 employees terminated before hire, a contract-documented defect) |
| Masking | email → `*****@domain`, birth date → year, RAW salary → NULL unless `NF_PII_READER` |
| Row access | `NF_REPORTER_SOE` sees 357 of 2,020 student versions (3 Engineering departments), 3,237 of 17,481 enrollments |
| Observability | dbt run log in Snowflake, `V_LOAD_HEALTH` / credits / slow-query views, suspended stale-data alert, GitHub issue on workflow failure |
| Network | dbt-Cloud-only network policy created; attachment deferred (documented in [networking.md](docs/networking.md)) |

## Phase 4 results: remaining domains (2026-11-28)
| | |
|---|---|
| dbt | **209/209 pass** on the first build: 13 new models, about 100 new tests, contiguity test for the employee SCD2, bridge-weight test |
| Ties to source | Net tuition per term equals Neon exactly (FA2025 $11,562,090.00, SP2026 $13,376,090.00, FA2026 $14,700,795.00); FA2025 funnel 2,304 → 1,366 → 702 → 591 matches Neon |
| Star schema | 4 fact types: transaction (enrollment, tuition), periodic snapshot (monthly headcount, 16 months), accumulating snapshot (admissions funnel); many-to-many bridge (69 co-taught sections) |
| REST | College Scorecard API: 167 NY peers in 2 paginated calls, rate-limit aware, loaded through the same loader as Postgres |
| Reconciliation | `metrics.csv` now carries every MART_SPEC metric: row counts (10 marts), headcount (16 months), net tuition (3 terms), credits and grade points |

## Phase 5 results: CI/CD on GitHub Actions (2026-11-28)
| | |
|---|---|
| Lint | sqlfluff 4.5.0, clean baseline across all models and tests; jinja templater, so no warehouse or secrets needed |
| Deploy | `ci` deploy job: `dbt build --target prod` **209/209** in 27 s on dbt Core 1.12.7; production manifest published as an artifact |
| Slim CI | PR [#1](https://github.com/ankur715/university-dp-snowflake-dbt/pull/1): **6 nodes in 6 s** (the changed model and its tests), deferring unchanged parents to production, vs 210 nodes / 31 s for a full build |
| Pipelines on Ubuntu | `elt-incremental` (750 incremental rows, Soda warn surfaced as an annotation) and `legacy-nightly` (real `psql`) both green |
| Merge → deploy → cleanup | Merging PR #1 deployed to prod (**210/210**) and dropped all 6 `CI_PR_1_*` schemas |
| Guard rails | Snowflake jobs gated by `DBT_CI_ENABLED`; keys written to `/tmp` and deleted in the same job; CI schema drop refuses anything not `ci_pr_*` |

## Phase 6 results: Fivetran vs custom ELT (2026-11-29)
Full write-up: [`docs/fivetran_comparison.md`](docs/fivetran_comparison.md).

| | |
|---|---|
| Setup | Separate `NF_FIVETRAN` database, key-pair `TYPE=SERVICE` user, read-only Neon role, native tables on our capped `NF_WH`; query-based sync, daily at 06:00 UTC |
| Initial sync | 17 tables in **1 min 4 s** (extract 5 s, load 8 s); 11.8 s of warehouse execution vs 22.6 s for our incremental load |
| Same dbt project, both sources | **210/210** on each, no model changes (env vars only) |
| Row-by-row diff | **26/26 identical**: 15 staging models + 11 marts (`reconciliation/fivetran_comparison.csv`) |
| Real difference found | Fivetran silently merged **180 exact-duplicate rows** in PK-less `enrollments` (63,977 landed vs 64,157 in Neon). Marts are unaffected (staging dedupes), but RAW-level duplicate checks would read 0 |
| Lesson | `student_key` hashes the snapshot's `dbt_scd_id`, so it's stable within one warehouse but not reproducible across builds; the diff resolves it through `dim_student` |
| Verdict | Keep the custom ELT for this source (append-only audit RAW, tiny volume, code already tested); use Fivetran for future SaaS sources |

## Screenshots
Checklist and capture notes: [`docs/screenshots.md`](docs/screenshots.md).

**Legacy source (Neon Postgres)**

| Row counts | Deliberate mess |
|---|---|
| ![Neon row counts](pics/01_neon_legacy_schemas.jpg) | ![Messy legacy data](pics/02_neon_messy_data.jpg) |

**Snowflake setup: cost guardrails and RBAC**

| Warehouse | Resource monitor |
|---|---|
| ![NF_WH](pics/03_snowflake_warehouse.jpg) | ![NF_MONTHLY_CAP](pics/04_snowflake_resource_monitor.jpg) |
| **Role hierarchy** | **Key-pair service users** |
| ![Roles](pics/05_snowflake_roles.jpg) | ![Service users](pics/06_snowflake_service_user.jpg) |

**Custom ELT: watermarks, idempotent loads, incremental runs**

| First full load | One day of changes → incremental |
|---|---|
| ![Extract and load](pics/07_terminal_extract_load.jpg) | ![Daily loop](pics/09_terminal_daily_changes.jpg) |

![Load log audit trail](pics/08_snowflake_load_log.jpg)

**dbt Cloud**

![Lineage](pics/10_dbt_lineage.jpg)

| Build: 96/96 | Docs |
|---|---|
| ![dbt build](pics/11_dbt_build_success.jpg) | ![dbt docs](pics/14_dbt_docs.jpg) |

**Marts**

| SCD2 on major (`dim_student`) | Credits and GPA by term (`fact_enrollment`) |
|---|---|
| ![SCD2](pics/12_dim_student_scd2.jpg) | ![Metrics](pics/13_fact_enrollment_metrics.jpg) |

**Phase 2: legacy batch and parallel-run reconciliation**

| Legacy nightly (bash + SQL, exit codes) | Legacy vs Snowflake: 14 match, 6 explained, 0 mismatch |
|---|---|
| ![Legacy nightly](pics/15_legacy_nightly.jpg) | ![Reconciliation](pics/16_reconciliation.jpg) |

**Phase 3: governance and RAW data quality**

| Same query, three roles (masking + row access) | Soda Core on RAW |
|---|---|
| ![Governance](pics/17_governance_by_role.jpg) | ![Soda](pics/18_soda_raw_checks.jpg) |

**Phase 4: REST ingestion and the remaining marts**

| College Scorecard API → RAW | Funnel, tuition, headcount × hierarchy, peers |
|---|---|
| ![Scorecard API](pics/19_scorecard_api.jpg) | ![Phase 4 marts](pics/20_phase4_marts.jpg) |

**Phase 5: CI/CD**

| GitHub Actions: all workflows green | Slim CI: state:modified+ with --defer |
|---|---|
| ![Actions runs](pics/21_github_actions_runs.jpg) | ![Slim CI](pics/22_slim_ci.jpg) |

**Phase 6: Fivetran comparison**

| Destination: key-pair user, native tables | Initial sync: 17 tables in 1 min 4 s |
|---|---|
| ![Fivetran destination tests](pics/23_fivetran_destination_tests.jpg) | ![Fivetran initial sync](pics/24_fivetran_initial_sync.jpg) |

![Same dbt project on Fivetran vs custom ELT: 26/26 identical](pics/25_fivetran_vs_elt_reconciliation.jpg)

## Cost guardrails
- One X-Small warehouse, `AUTO_SUSPEND = 60`, `STATEMENT_TIMEOUT_IN_SECONDS = 900`.
- Resource monitor `NF_MONTHLY_CAP`: 10 credits/month, notify at 50% and 80%, suspend at 100%.
- 1-day Time Travel on both databases; stage files purged after COPY.
- Workflows are manual (`workflow_dispatch`); since 2026-12-03 the pipeline workflows are disabled (see Project status).
- Neon, dbt Cloud Developer and GitHub Actions free tiers.

## Roadmap
1. ✅ MVP: generator, contracts, Snowflake setup + RBAC, incremental ELT, core SIS marts
2. ✅ Legacy bash jobs + nightly workflow, job inventory, legacy-vs-new reconciliation, cutover plan
3. ✅ dbt_expectations, freshness SLAs, Soda, alerting, masking / row access / network policies
4. ✅ HR, finance, admissions marts, instructor bridge, College Scorecard API
5. ✅ CI/CD: sqlfluff, slim CI with `state:modified+ --defer`, CI schema cleanup
6. ✅ Fivetran comparison (cost, latency, effort): same marts, one real difference (duplicates)

## Project status: complete, services stopped (2026-12-03)
All six phases are done and merged. The platform is **paused, not deleted**, so the results,
screenshots and code stay reproducible:

| Service | State | Resume |
|---|---|---|
| Snowflake | Phase 6 comparison schemas dropped; [`snowflake/99_teardown.sql`](snowflake/99_teardown.sql) drops the Fivetran trial objects and sets `NF_WH` to `AUTO_RESUME = FALSE`. Data stays (storage costs cents) | `alter warehouse nf_wh set auto_resume = true;` |
| Fivetran | Cut off at the source: the Neon role `fivetran_reader` can no longer log in, so syncs fail without moving data; the trial lapses on its own | Re-run `05_fivetran.sql`, `alter role fivetran_reader login` in Neon |
| GitHub Actions | `elt-incremental` and `legacy-nightly` disabled; `DBT_CI_ENABLED=false`, so `ci` runs only the free lint job | `gh variable set DBT_CI_ENABLED --body true`, `gh workflow enable <name>` |
| Neon | Left running on the free tier (compute auto-suspends when idle). It's the shared source for the sibling Databricks and Fabric repos | — |
| dbt Cloud | Developer plan, no scheduled jobs | — |

Open follow-up for the sibling repos: derive `student_key` from source attributes instead of the
snapshot's `dbt_scd_id`, so keys reconcile across platforms (see `docs/fivetran_comparison.md`).

