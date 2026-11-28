# Northfield University data platform: Snowflake + dbt

A portfolio project that migrates a legacy university batch pipeline (on-prem ETL + Oracle-style
database + shell scripts) to **Snowflake + dbt** using a custom watermark-based ELT, with an
optional Fivetran comparison later.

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
    end

    LOAD --> STAGE
    LOAD --> META
    MARTS --> BI["NF_REPORTER<br/>BI / analysts"]
    CLOUD["dbt Cloud<br/>dev + jobs"] -. runs .-> DBT
    FT["Fivetran (Phase 6, optional)"] -. alternative ingestion .-> RAW
```

## What's here (Phase 1 MVP)
| Path | What |
|---|---|
| `data_generator/` | Faker → Neon. `generate.py` (initial load: 2,000 students, 3 terms, HR, finance, admissions, with deliberate mess) and `daily_changes.py` (major changes, transfers, adds/drops, late-arriving rows) |
| `shared/` | Source contract and mart spec shared with the sibling repos |
| `snowflake/00_setup.sql`, `01_rbac.sql` | Warehouse + resource monitor, databases, stage, file format, control tables; roles, key-pair service users, grants |
| `ingestion/` | Incremental extractor (watermark + lookback, streaming server-side cursor) and loader (PUT/COPY, schema-drift handling, row-count check, load log) |
| `dbt/` | Staging (SIS), `int_enrollments__deduplicated`, `snap_legacy_sis__students`, `dim_student` (SCD2), `dim_term`, `dim_course_section`, `dim_date`, `fact_enrollment`, generic + singular tests, `grade_scale` seed |
| `.github/workflows/elt_incremental.yml` | Manual extract → load → optional dbt Cloud job trigger |
| `docs/` | Runbook (setup), architecture decisions, interview talking points |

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

## Screenshots
Evidence of the running pipeline goes in [`pics/`](pics/). The checklist is in
[`docs/screenshots.md`](docs/screenshots.md); images are embedded here once captured.

## Cost guardrails
- One X-Small warehouse, `AUTO_SUSPEND = 60`, `STATEMENT_TIMEOUT_IN_SECONDS = 900`.
- Resource monitor `NF_MONTHLY_CAP`: 10 credits/month, notify at 50% and 80%, suspend at 100%.
- 1-day Time Travel on both databases; stage files purged after COPY.
- Workflows are manual (`workflow_dispatch`) until the pipeline is proven.
- Neon, dbt Cloud Developer and GitHub Actions free tiers.

## Roadmap
1. ✅ MVP: generator, contracts, Snowflake setup + RBAC, incremental ELT, core SIS marts
2. Legacy bash jobs + nightly workflow, job inventory, legacy-vs-new reconciliation, cutover plan
3. dbt_expectations, freshness SLAs, Soda, alerting, masking / row access / network policies
4. HR, finance, admissions marts, instructor bridge, College Scorecard API
5. CI/CD: sqlfluff, slim CI with `state:modified+ --defer`, CI schema cleanup
6. Fivetran comparison (cost, latency, effort)
