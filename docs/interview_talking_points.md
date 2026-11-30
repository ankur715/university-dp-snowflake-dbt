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

## Phase 2: Legacy batch + migration

- **"How do you know the new platform is right?"**
  Decision: parallel run with an automated reconciliation (`migration/reconcile.py`) comparing
  20 metrics between the legacy mart and Snowflake. Known differences aren't waved through:
  each one is *measured from the source* every run (R1 re-enrol rows, R2 legacy grade-point
  column), so extra drift on top still fails. Trade-off: rules must be written and owned, and
  the registrar has to agree that the new behaviour is the correct one.
  → *Migration validation, data quality, stakeholder sign-off.*

- **Legacy shell jobs that on-call can trust.**
  Decision: a shared bash library with UTC logging, `mkdir` lock files with stale-PID recovery
  (`flock` doesn't exist on macOS), exponential-backoff retries, a `job_runs` control table for
  dependencies, and a documented exit-code contract (0/2/3/4/5). All of it was exercised on
  purpose. Trade-off: more ceremony than a one-line cron, but every failure says what broke
  and whether a re-run is safe (SQL is transactional and idempotent).
  → *Linux/Unix, shell scripting, cron, operational support.*

- **Don't migrate the bugs.**
  Decision: the legacy mart double-counts drop/re-enrol pairs and trusts a column that's wrong
  ~1% of the time. The new marts follow the spec instead, and the cutover plan makes the
  registrar sign off on those differences (G5). Trade-off: totals don't tie out exactly
  on day one, which is exactly why the differences are quantified.
  → *Business-rule ownership, communication.*

- **Cutover with a real rollback.**
  Decision: switch consumers, disable (don't delete) the legacy cron, and keep 14 days of
  hypercare with a rehearsed rollback. The new loads are idempotent, so rolling back is just
  "re-enable cron, re-point reports". Go/no-go needs 10 green reconciliations including a
  grade-posting cycle. → *Change management, risk management.*

- **Inventory before you migrate.**
  Decision: `job_inventory.csv` maps 15 legacy DataStage/shell jobs to new components, waves,
  owners, criticality and the reconcile metric that proves each one. Two jobs are retired
  rather than migrated (log purge, stage archive), because managed services make them
  unnecessary. → *Migration planning, stakeholder mapping.*

## Phase 3: Quality, observability, security

- **Two layers of data quality, each with a clear job.**
  Decision: Soda Core checks the *landed* RAW data (volume, freshness, schema drift, and
  "mess budgets" such as ≤25% non-ISO birth dates) before dbt runs. dbt tests (104, including
  `dbt_expectations` ranges, regexes and row-count bounds) check the *modelled* data. Warnings
  don't block, failures do, and known legacy defects are WARN-level with a ceiling.
  Trade-off: two tools to maintain, but a broken load stops before it reaches a mart.
  → *Data quality frameworks, Soda, dbt tests.*

- **PII protection that survives rebuilds.**
  Decision: Snowflake masking policies (email → `*****@domain`, birth date → year) plus a
  row-access policy scoped by department, all owned by a governance database dbt can't change.
  A dbt post-hook re-attaches them after every `CREATE OR REPLACE`, driven by column `meta` in
  YAML. Verified: an Engineering analyst sees 357 student versions in 3 departments, all masked.
  Trade-off: `IS_ROLE_IN_SESSION` honours secondary roles, which is documented and tested with
  `USE SECONDARY ROLES NONE`. → *Data security, FERPA-style controls, RBAC.*

- **Freshness SLAs with one definition.**
  Decision: 26 h warn / 50 h error, the same thresholds in dbt source freshness, the Snowflake
  `V_LOAD_HEALTH` view and the (suspended, zero-cost) Snowflake alert. Reference tables get a
  weekly SLA. → *Observability, SLAs.*

- **Failure alerts without paging infrastructure.**
  Decision: a failed workflow opens one GitHub issue per pipeline, and later failures comment
  on it, so there's no alert storm. The dbt run log lands in Snowflake for history beyond the
  UI. Trade-off: no phone paging; production would route the same signal to Teams or PagerDuty.
  → *Monitoring, operational support.*

- **Network policy: created, consciously not attached.**
  Decision: a dbt-Cloud-only network rule and a user-level policy for the dbt service user, left
  unattached because reconciliation still runs from a laptop as that user. Documented the path
  to attach it, plus three options for the loader (static-IP runners, self-hosted, PrivateLink).
  → *Networking, security trade-offs.*

## Phase 4: Remaining domains

- **Two SCD2 strategies, chosen by what the source gives you.**
  Decision: students' majors are overwritten in the source, so a dbt snapshot creates the
  history. HR already keeps assignment history in `job_history`, so `dim_employee` versions come
  straight from it (no snapshot, history back to the hire date). Both are guarded by the same
  contiguity test. Trade-off: snapshot history only starts at the first capture; source history
  is only as good as the source. → *Dimensional modeling, SCD2.*

- **All four fact patterns in one warehouse.**
  Decision: transaction (enrollment, tuition charges/payments with a signed amount), periodic
  snapshot (monthly headcount, department as of month end), accumulating snapshot (admissions
  funnel with milestone date keys and lags), and a weighted bridge for co-taught sections
  (weights sum to 1, so instructor credit hours never double count). → *Kimball modeling.*

- **Advanced SQL where it earns its keep.**
  Decision: a recursive CTE flattens the department hierarchy (the ANSI equivalent of Oracle
  `CONNECT BY` / `SYS_CONNECT_BY_PATH`). Point-in-time SCD2 joins attach the major or
  department valid on the event date. `QUALIFY` dedupes append-only RAW. → *Advanced SQL, Oracle migration.*

- **REST ingestion that respects the provider.**
  Decision: a stdlib-only extractor for the College Scorecard API with page-number pagination,
  field projection, `X-RateLimit-Remaining` awareness, `Retry-After` and exponential backoff,
  and a row-count check against the API's total. It writes the same landing format as the
  Postgres extractor, so one loader serves both. Trade-off: a demo key limits refresh frequency,
  which is fine for annual federal data. → *REST APIs, ingestion design.*

- **Proving totals tie out.**
  Decision: net tuition per term and funnel counts were checked against the Neon source to the
  cent and the row. `metrics.csv` now exports every cross-platform metric for the Databricks and
  Fabric repos. → *Data validation, cross-platform migration.*

## Phase 5: CI/CD

- **Slim CI that's actually slim.**
  Decision: PRs run `dbt build --select state:modified+ --defer --state <prod manifest>` into
  `ci_pr_<n>_*` schemas. Changed models and everything downstream are built and tested on real
  data; unchanged parents are read from production. Measured on PR #1: 6 nodes in 6 s instead of
  210 in 31 s. Trade-off: it depends on a fresh production manifest, so deploy-on-merge
  publishes one as an artifact, and CI falls back to a full build if none is found.
  → *DevOps for data, cost-aware CI.*

- **Lint without credentials.**
  Decision: sqlfluff with the jinja templater, emulating dbt built-ins, loading project macros
  and stubbing package macros, so linting runs on any PR with no warehouse access. Two layout
  rules were relaxed on purpose (documented in `.sqlfluff`); the rest are enforced, and the
  first pass caught inconsistent casts and implicit joins. → *Code quality, standards.*

- **Production = main, deployed by the same toolchain CI uses.**
  Decision: merge to `main` runs `dbt build --target prod` with the pinned dbt version and the
  same env-var-only `profiles.yml`. What passed in CI is exactly what deploys, and the
  manifest sits next to the commit that produced it. dbt Cloud stays the IDE.
  Trade-off: no dbt Cloud job UI for production. → *CI/CD, release management.*

- **Debugging the pipeline honestly.**
  Two real failures: the first workflow was rejected (`runner` context isn't allowed in
  job-level env), and slim CI first ran a full build because the manifest lookup only matched
  `push` events. Both were fixed by finding the right abstraction: a fixed key path, and looking
  up the newest artifact rather than the newest run. → *Troubleshooting.*

- **Safe by construction.**
  Decision: Snowflake jobs are gated by a repo variable (lint always runs); keys are written
  to `/tmp` with `umask 077` and deleted in the same job; the CI-schema drop macro refuses any
  prefix that isn't `ci_pr_`; secrets are set by a script the owner runs, never by the
  assistant. → *Security in CI/CD.*

## Phase 6: Fivetran comparison

- **"Would you just use Fivetran?"**
  Decision: measure instead of argue. The same unchanged dbt project was built from both loaders
  at the same moment and diffed row by row (`select * exclude (...) minus ...` both ways): 26/26
  models identical. Fivetran's initial sync took 1 min 4 s; both loads together cost about 0.03
  credits. Verdict: keep the custom ELT here (append-only audit RAW, tiny volume) and buy
  connectors for SaaS sources, where maintenance is the real cost. → *Build vs buy, ELT tools.*

- **A vendor loader changed the data, quietly.**
  Fivetran keys tables without a primary key on a hash of all columns, so 180 exact-duplicate
  enrollment rows were merged on landing (63,977 rows vs 64,157 in Neon). The marts didn't change
  because staging dedupes anyway, but RAW-level duplicate checks would have read 0.
  Lesson: data-quality checks that describe the *source* should run on the source.
  → *Data quality, reconciliation.*

- **Swapping the ingestion layer without touching models.**
  Decision: sources read their database and schema from env vars, and a compat layer of views
  maps Fivetran's typed tables to the VARCHAR RAW shape (ISO timestamps,
  `_fivetran_synced` → `_loaded_at`). The only code change was giving the API-fed Scorecard source
  its own variable. Trade-off: a thin translation layer to maintain while both loaders exist.
  → *Modular design, migration.*

- **Surrogate keys must be reproducible to reconcile across environments.**
  The first diff flagged 4 marts: `student_key` hashes the snapshot's `dbt_scd_id`, which
  depends on when the snapshot ran. The comparison resolves keys through each side's
  `dim_student`. The proper fix is to derive the key from source attributes, which matters for
  the sibling Databricks and Fabric repos. → *Dimensional modeling, cross-platform consistency.*

- **Least privilege for a third-party tool.**
  Decision: Fivetran writes only to its own database through a key-pair service user with no
  access to RAW or marts, reads Neon through a read-only role that can't see the legacy
  reporting schema, and runs on our capped warehouse, so the resource monitor still bounds
  spend. → *Security, vendor risk, cost control.*

