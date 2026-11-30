# Screenshot checklist (Phase 1)

**Status: all 14 captured on 2026-11-28** (see the README). Notes: #8 groups the load log by run *and* status so the two failed re-runs (before the `LOAD_SKIPPED` fix) and the safe re-run are visible; #12 and #13 query the dev build (`dbt_dev_marts`) because the Production environment isn't set up yet; #7 and #9 are the real terminal output rendered in a terminal frame with the home path shortened.

Save as JPG (or PNG) in [`pics/`](../pics/) using the file names below. The README embeds them.
Take each screenshot **after** the runbook step in the "When" column has worked.

**Before saving, redact or crop out:** your Snowflake account identifier and locator, the Neon
host or connection string, the dbt Cloud account ID and access URL, email addresses, API tokens
and key fingerprints. Synthetic student and employee names are fine to show. Prefer light mode at
about 1400 px wide, cropped to the relevant panel.

| # | File | When (runbook §) | What to capture | What it proves |
|---|---|---|---|---|
| 1 | `01_neon_legacy_schemas.jpg` | 1.1, after `generate.py --reset` | Neon console → Tables, with the `legacy_sis` / `legacy_hr` / `legacy_fin` schema tree expanded, or the SQL editor running the row-count query below | The legacy source exists, with three schemas |
| 2 | `02_neon_messy_data.jpg` | 1.1 | Neon SQL editor: `select student_number, first_name, birth_dt, gender, residency from legacy_sis.students where birth_dt !~ '^\d{4}-\d{2}-\d{2}$' or gender not in ('F','M','X','U') limit 15;` | The dirty legacy data is deliberate (mixed date formats, casing) |
| 3 | `03_snowflake_warehouse.jpg` | 1.3 | Snowsight → Admin → Warehouses → `NF_WH` details (X-Small, auto-suspend 1 min, suspended) | Cost guardrails |
| 4 | `04_snowflake_resource_monitor.jpg` | 1.3 | Admin → Cost Management → Resource Monitors → `NF_MONTHLY_CAP` (10 credits, 50/80/100% triggers) | Spend cap |
| 5 | `05_snowflake_roles.jpg` | 1.3 | Admin → Users & Roles → Roles, graph view showing `NF_LOADER`, `NF_TRANSFORMER`, `NF_REPORTER` under `SYSADMIN` | RBAC hierarchy |
| 6 | `06_snowflake_service_user.jpg` | 1.3 | Worksheet: `desc user svc_nf_loader;`, cropped to `TYPE = SERVICE`, `HAS_PASSWORD = false` and `RSA_PUBLIC_KEY_FP` (blur the fingerprint value) | Key-pair, password-less service auth |
| 7 | `07_terminal_extract_load.jpg` | 1.4 | Terminal output of `extract_postgres` + `load_snowflake` (first, full run): the per-table row counts and the `LOADED` lines | Custom ELT working end to end |
| 8 | `08_snowflake_load_log.jpg` | 1.4 and §2 | Worksheet: `select run_id, source_table, rows_extracted, rows_loaded, status, window_start, window_end from nf_raw.meta.load_log order by finished_at desc limit 20;`, after at least one incremental run, so FULL and incremental runs show side by side | Watermarks, incremental windows, audit trail |
| 9 | `09_terminal_daily_changes.jpg` | §2 | Terminal output of `daily_changes.py` (the committed stats line) followed by the incremental extract showing small row counts | Change simulation + incremental pickup |
| 10 | `10_dbt_lineage.jpg` | 1.5 | dbt Cloud → Studio (IDE) → lineage tab for `fact_enrollment`, showing sources → staging → int → snapshot → dims → fact | dbt project structure |
| 11 | `11_dbt_build_success.jpg` | 1.5 | dbt Cloud job run (or IDE `dbt build`) summary: models, snapshot, seed, tests all passing | Tests pass |
| 12 | `12_dim_student_scd2.jpg` | §2, after `daily_changes` + a second `dbt build` | Worksheet: `select student_id, program_code, valid_from, valid_to, is_current from nf_analytics.marts.dim_student where student_id in (select student_id from nf_analytics.marts.dim_student group by 1 having count(*) > 1) order by student_id, valid_from limit 12;` | SCD2 captures major changes |
| 13 | `13_fact_enrollment_metrics.jpg` | 1.5 | Worksheet: credits and GPA by term (query below) | Mart answers a business question; reconciliation metric |
| 14 | `14_dbt_docs.jpg` | 1.5 | dbt Cloud → Documentation (Catalog) page for `fact_enrollment`, showing column descriptions | Documentation standard |

Optional, if you trigger the workflow:

| # | File | When (runbook §) | What to capture | What it proves |
|---|---|---|---|---|
| 15 | `15_github_actions_elt.jpg` | 1.6 | GitHub → Actions → `elt-incremental` successful run, steps expanded | Runs on Ubuntu in CI, not on the laptop |

## Queries

Row counts in Neon (#1):
```sql
select schemaname || '.' || relname as table_name, n_live_tup as approx_rows
from pg_stat_user_tables
where schemaname like 'legacy_%'
order by 1;
```

Credits and GPA by term (#13):
```sql
select
    t.term_name,
    count(*)                                                as enrollments,
    sum(f.credits_attempted)                                as credits_attempted,
    sum(f.credits_earned)                                   as credits_earned,
    round(sum(f.grade_points) / nullif(sum(f.gpa_credits), 0), 2) as term_gpa
from nf_analytics.marts.fact_enrollment f
join nf_analytics.marts.dim_term t on f.term_key = t.term_key
group by t.term_name, t.term_sequence
order by t.term_sequence;
```

## Phase 2 (captured 2026-11-28)
| # | File | What it proves |
|---|---|---|
| 15 | `15_legacy_nightly.jpg` | Legacy nightly sequence: per-job UTC logs, `job_runs` ids, dependency checks, QA, and a deliberate exit-4 run (missing upstream) |
| 16 | `16_reconciliation.jpg` | `migration/reconcile.py`: 20 legacy-vs-Snowflake comparisons, 14 MATCH / 6 EXPLAINED / 0 MISMATCH |

Both are real terminal output rendered in a terminal frame (home path and hostname shortened).

## Phase 6 (captured 2026-11-29)
| # | File | What it proves |
|---|---|---|
| 23 | `23_fivetran_destination_tests.jpg` | Fivetran → Snowflake destination: key-pair auth (no passphrase), warehouse, database, permission and stage tests all pass |
| 24 | `24_fivetran_initial_sync.jpg` | Connector `neon`: initial sync of 17 tables in 1 min 4 s (63,977 rows), daily schedule at 06:00 UTC. Cropped to the connector panel (account name not shown) |
| 25 | `25_fivetran_vs_elt_reconciliation.jpg` | Both dbt builds 210/210 and `compare_fivetran.py`: 26/26 models identical (real terminal output rendered in a terminal frame) |

