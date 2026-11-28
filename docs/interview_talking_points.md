# Interview talking points

Format: **Problem → Decision → Trade-off → Requirement it maps to.**

## Phase 1: MVP

- **Late-arriving rows break naive incremental loads.**
  Decision: per-table high watermark plus a 72-hour lookback, with the watermark advanced only
  after COPY succeeds and the row counts match. Trade-off: every run re-reads up to 3 days of
  changes, and RAW gets duplicates on purpose, which dbt staging removes with
  `qualify row_number()`. → *Custom ELT, incremental loads, idempotency.*

- **Legacy data is dirty: free-text dates, five spellings of "enrolled", no PK on enrollments.**
  Decision: land everything as VARCHAR in an append-only RAW layer and clean it in dbt staging
  (`try_to_date` with Oracle/US/ISO formats, canonical status mapping, dedupe on the record key).
  Trade-off: staging logic is heavier, but loads never fail on bad data and RAW stays a faithful
  audit copy. → *Data quality, advanced SQL, migration from Oracle.*

- **The source overwrites a student's major and keeps no history.**
  Decision: a dbt snapshot (check strategy on `program_id` only) is the history. The dimension
  mixes SCD2 for major with type 1 for name and email, and the first version is back-dated so
  older enrollments still resolve. Trade-off: history only starts at the first capture, and the
  snapshot must run with every load. → *Dimensional modeling, SCD2.*

- **Same warehouse on three platforms, so how do we prove they agree?**
  Decision: a shared source contract and mart spec, including the grade scale, dedupe rules and a
  surrogate-key algorithm (MD5 → BIGINT) that is reproducible in Snowflake, Spark SQL and T-SQL,
  plus a common `metrics.csv` for reconciliation. Trade-off: some platform-native features (like
  identity columns) are given up for portability. → *Platform migration, governance.*

- **Keeping spend near zero without cutting corners on security.**
  Decision: one X-Small warehouse (60 s auto-suspend, 15 min statement timeout), a 10-credit
  resource monitor with suspend, 1-day Time Travel, purged stage files. Service users use key-pair
  auth only, and least-privilege roles expose only marts to reporters. Trade-off: a single
  warehouse means loads and dbt share compute, which is fine at nightly-batch scale.
  → *Cloud cost management, RBAC, security.*
