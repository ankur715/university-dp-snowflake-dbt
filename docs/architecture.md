# Architecture decisions

Short records of the decisions that shape the platform. Diagram: see the [README](../README.md).

## ADR-01: RAW is append-only, all VARCHAR
**Context.** The legacy source has free-text dates, mixed encodings and no PK on enrollments.
**Decision.** The loader creates RAW tables with every business column as `VARCHAR`, plus
`_SOURCE_FILE` and `_LOADED_AT`, and only ever appends. Typing, cleaning and dedupe happen in dbt
staging (`try_to_*`, `qualify row_number()`).
**Why.** Loads never fail on bad data, RAW keeps exactly what the source sent (auditable), and
type rules live in version-controlled SQL instead of loader code.
**Cost.** Staging re-dedupes the full RAW history on each run. That's fine at this volume; at
scale, make staging incremental or add a `CURRENT` table maintained by MERGE.

## ADR-02: Watermark + lookback instead of CDC
**Decision.** Per-table high watermark on `updated_at`, stored in `NF_RAW.META.WATERMARKS`,
re-reading a 72-hour lookback window each run. The watermark advances only after a successful COPY
and row-count check.
**Why.** The legacy source offers no logical replication or CDC (true of many on-prem Oracle
estates without GoldenGate licences). The lookback catches late-arriving rows. Re-reads are
harmless because RAW is append-only and staging keeps the latest row per key.
**Trade-off.** Hard deletes are invisible (the contract guarantees none), and each run re-reads
up to 72 h of changes. Phase 6 compares this with Fivetran's log-based CDC.

## ADR-03: COPY INTO from an internal stage, not Snowpipe
**Decision.** Batch PUT + `COPY INTO` with `MATCH_BY_COLUMN_NAME` and `PURGE = TRUE`.
**Why.** A nightly batch doesn't need streaming. COPY's 64-day load metadata makes re-runs
idempotent. No cloud storage account or event notifications to manage. Matching by column name
lets the loader absorb new source columns with `ALTER TABLE ADD COLUMN`.

## ADR-04: SCD2 by dbt snapshot (check strategy on `program_id`)
**Decision.** The source overwrites `students.program_id`, so the snapshot is the system of
record for major history. `check_cols: [program_id]` versions only major changes; other attributes
are type 1, read from staging.
**Trade-off.** History begins at the first snapshot. The first version is back-dated to
1900-01-01 so earlier enrollments still resolve to a version. The snapshot must run on every
load, or intermediate changes collapse into one version.

## ADR-05: Deterministic integer surrogate keys
**Decision.** `key_hash()` = first 15 hex characters of MD5 read as a BIGINT; unknown member `-1`.
**Why.** Stable across rebuilds (unlike sequences or `row_number()`), integer joins for BI tools,
and the same algorithm exists on Databricks and Fabric, so type-1 dimension keys match across all
three repos.

## ADR-06: Key-pair service users
**Decision.** `SVC_NF_LOADER` and `SVC_NF_DBT` are `TYPE = SERVICE` with RSA keys; no passwords.
**Why.** Snowflake is retiring single-factor password sign-in for service accounts, and keys can
be rotated without downtime (`RSA_PUBLIC_KEY_2`). Rotation is covered in Phase 3.

## ADR-07: Roles by function, exposure by dbt
**Decision.** `NF_LOADER` → `NF_TRANSFORMER` → `NF_REPORTER`. Reporters get `SELECT` only on marts,
through dbt `grants` plus an on-run-end usage grant in prod.
**Why.** Only built and tested models are exposed. Staging (which holds PII in raw form) stays
private. Maps directly to AD groups via SCIM (Phase 3).
