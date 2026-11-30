# Phase 6: Fivetran vs the custom ELT

**Question:** for this source (Neon Postgres, 17 tables, ~64k rows, a few hundred changes a day),
what do we gain or lose by replacing `ingestion/extract_postgres.py` + `load_snowflake.py` with
a managed Fivetran connector?

**Method:** both loaders feed the **same, unchanged dbt project** at the same moment, and every
staging model and mart is compared row by row.

```
Neon legacy_sis/hr/fin ──▶ custom ELT (watermark + COPY) ──▶ NF_RAW.LEGACY_*        ──▶ dbt ─▶ NF_ANALYTICS.NFRAW_CMP_*
                      └──▶ Fivetran (query-based sync)  ──▶ NF_FIVETRAN.NEON_LEGACY_*
                                                            └▶ NF_FIVETRAN.COMPAT_LEGACY_* ─▶ dbt ─▶ NF_ANALYTICS.FIVETRAN_CMP_*
                                                               (views: typed → VARCHAR RAW shape)
```

## Setup (least privilege, same guardrails)
| Piece | Configuration |
|---|---|
| Snowflake | `snowflake/05_fivetran.sql`: separate database `NF_FIVETRAN`, role `NF_FIVETRAN_LOADER` (create schema in `NF_FIVETRAN` only, no access to `NF_RAW`/`NF_ANALYTICS`), `TYPE=SERVICE` user `SVC_NF_FIVETRAN` with **key-pair auth**, our `NF_WH` warehouse, so the 10-credit resource monitor still caps spend |
| Neon | Read-only role `fivetran_reader`: `SELECT` on `legacy_sis/hr/fin`, no access to `legacy_rpt`, no write |
| Destination | Snowflake **native tables** (Iceberg was the default), time zone UTC; all connection tests passed |
| Connector | PostgreSQL, direct connection, **query-based** incremental sync (no logical replication slot needed on Neon's free tier), delete capture off (the source never hard-deletes, SOURCE_CONTRACT rule 2), 3 schemas / 17 tables, new columns allowed and new tables blocked, daily at 06:00 UTC |
| Compat layer | `migration/fivetran_compat.py`: one view per table casting every column to VARCHAR in the extractor's text format, `_fivetran_synced` → `_loaded_at` |
| dbt | No model changes. Only env vars: `DBT_RAW_DATABASE`, `DBT_RAW_{SIS,HR,FIN}_SCHEMA`, `DBT_CI_SCHEMA`. One fix surfaced: the Scorecard source used `DBT_RAW_DATABASE` too, so it now has its own `DBT_RAW_SCORECARD_DATABASE` |

## Results (2026-11-29, measured)
| | Custom ELT | Fivetran |
|---|---|---|
| Initial load | Full extract + COPY of all 17 tables (Phase 1; not timed) | **1 min 4 s** (extract 5 s, load 8 s, the rest queueing and setup) |
| Rows landed (Neon had 64,157) | Every source row, duplicates included (plus re-extracted versions: RAW is append-only) | **63,977**: 180 exact-duplicate `enrollments` rows collapsed (see below) |
| Incremental run | 750 rows (72 h lookback) in ~60 s: 4 s extract, ~55 s for 17 sequential PUT/COPY round trips | Scheduled daily; MERGEs changes in place (not run during this test) |
| Snowflake work for the load | 104 queries, **22.6 s** warehouse execution | 199 queries, **11.8 s** warehouse execution |
| dbt build on the result | 210/210 PASS, 27.8 s | 210/210 PASS, 22.3 s |
| Staging models (15) | — | **15/15 identical** row for row |
| Marts (11) | — | **11/11 identical** row for row (`reconciliation/fivetran_comparison.csv`) |

Both loads together used about 2 minutes of X-Small time, roughly 0.03 credits. At this volume,
warehouse cost doesn't decide anything.

### What "identical" means
`migration/compare_fivetran.py` runs `select * exclude (...) minus select * exclude (...)` in both
directions for every model. It excludes only load metadata that is *supposed* to differ:
`_loaded_at`, and the snapshot's `dbt_valid_from` / `dbt_valid_to` / `dbt_scd_id` (when each
build ran). `student_key` hashes `dbt_scd_id`, so it differs between any two builds. Instead of
dropping it, the script resolves every `student_key` through that side's own `dim_student` to
(`student_id`, `is_current`), which proves each fact row points at the same student version.

### The one real difference: exact duplicates in a table without a primary key
`legacy_sis.enrollments` has no PK and contains exact duplicate rows on purpose (SOURCE_CONTRACT:
17,774 rows, 17,594 distinct). Fivetran keys PK-less tables on a hash of all columns
(`_fivetran_id`), so the 180 exact duplicates were **silently merged** on landing. Our ELT lands
every row and dedupes in staging.

The marts still match because staging removes those duplicates either way. But anything that
measures the mess *in RAW* changes: the Soda duplicate checks and the "duplicate rows" figure in
the legacy reconciliation would read 0 on Fivetran data. With a vendor loader, data-quality
checks that are meant to describe the source should run against the source, not the landing
tables.

### The key that looked like a mismatch
The first comparison run showed 4 "mismatched" marts, all caused by that key. Finding out why
was the most useful part of the exercise: SCD2 surrogate keys built from snapshot metadata
aren't reproducible across environments. Fine within one warehouse, but it matters for
cross-platform reconciliation (see "Follow-ups").

## Cost
| | Custom ELT | Fivetran |
|---|---|---|
| Software | $0 (Python + GitHub Actions free minutes) | Billed on **Monthly Active Rows** (distinct primary keys inserted/updated per month). The initial sync is free. At ~750 changed rows/day (~5–10k distinct MAR/month) this sits inside Fivetran's free allowance at the time of writing; check current pricing before relying on it |
| Snowflake | ~23 s of queries per run | ~12 s per sync (MERGE into typed tables) |
| People | Code to own: ~660 lines of ingestion Python + a 112-line workflow | ~20 min of UI setup; vendor owns connectors, retries and schema drift |

At 100× the volume the picture flips: MAR pricing grows with change volume, while the custom
loader's cost stays roughly flat (it's one COPY per table). That's the usual "build vs buy"
crossover. Fivetran wins on breadth (hundreds of SaaS sources), the custom ELT on high-churn
tables and full control.

## Latency
| | Custom ELT | Fivetran |
|---|---|---|
| Schedule | GitHub Actions cron (5-min minimum, best effort), currently manual/daily | 1 h to 24 h on lower plans, down to 5–15 min on higher plans; 1 min on enterprise tiers |
| Freshness after a sync | `_loaded_at` + dbt source freshness SLA (26 h warn / 50 h error) | Same SLA applies: `_fivetran_synced` is mapped to `_loaded_at` |
| Late-arriving rows | 72 h lookback re-reads the window on every run | Query-based sync uses an `updated_at`-style cursor; rows committed late with an old `updated_at` can be missed, the same risk our lookback exists for. Log-based (WAL) sync would close it but needs a replication slot |

## Effort and operations
| | Custom ELT | Fivetran |
|---|---|---|
| Build | Watermarks, lookback, manifest, PUT/COPY, LOAD_SKIPPED handling, schema-drift ALTERs, load log, row-count checks | Point and click; schema drift and retries built in |
| Data shape | Append-only VARCHAR RAW: every extracted version kept (audit trail, replayable), dedup in staging | Current-state typed tables (MERGE): types for free, but intermediate versions are gone, so history must come from snapshots |
| Debuggability | Our code, our logs (`META.LOAD_LOG`) | Fivetran's sync logs and UI; less visibility into the SQL it runs |
| Security | Key-pair users, least privilege, keys in GitHub secrets | Same model on our side (key-pair user, read-only source role). Credentials are stored by the vendor, which is a third-party risk to accept |
| Lock-in | None | Connector config and `_fivetran_*` columns; the compat views keep dbt independent of it |

## Recommendation
For **this** source, keep the custom ELT as the production path and keep Fivetran as a
documented, tested alternative:
- the append-only VARCHAR RAW layer is part of the design (audit trail, replays, dirty-data
  tolerance), and Fivetran's current-state MERGE would give that up;
- volume is tiny, so neither cost nor speed justifies a vendor;
- the code already exists and is tested, so the "build" cost is sunk.

Choose Fivetran for the **next** sources if they're SaaS APIs (CRM, LMS, payroll), where
maintaining connectors is the real cost. The compat-view pattern lets those land without
touching staging models.

## Follow-ups
- Make `student_key` reproducible across environments: hash (`student_id`, `valid_from` from the
  source's `updated_at`) instead of `dbt_scd_id`. Today it's stable within one warehouse, which is
  all the marts need, but the sibling repos can't join on it.
- If Fivetran ever became the primary path, write staging models against the typed tables
  directly and drop the compat views.

## Reproduce
```bash
python -m migration.fivetran_compat                       # views over the Fivetran tables
cd dbt
DBT_CI_SCHEMA=nfraw_cmp dbt build --target ci             # our ELT's RAW
DBT_RAW_DATABASE=NF_FIVETRAN DBT_RAW_SIS_SCHEMA=COMPAT_LEGACY_SIS \
DBT_RAW_HR_SCHEMA=COMPAT_LEGACY_HR DBT_RAW_FIN_SCHEMA=COMPAT_LEGACY_FIN \
DBT_CI_SCHEMA=fivetran_cmp dbt build --target ci          # Fivetran's copy
cd .. && python -m migration.compare_fivetran             # 26 models, row-by-row
```
To end the trial without cost: pause the connector in Fivetran (or delete it) and
`drop database nf_fivetran;` plus the `*_CMP_*` schemas in `NF_ANALYTICS`.
