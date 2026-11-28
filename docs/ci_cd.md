# CI/CD

## Pipeline (`.github/workflows/ci.yml`)
```
pull request ──▶ lint (sqlfluff) ──▶ slim CI: dbt build --select state:modified+ --defer --state <prod>
                                        into NF_ANALYTICS.ci_pr_<n>_{staging,marts,...}
merge to main ─▶ lint ──▶ deploy: dbt build --target prod ──▶ publish manifest.json (artifact "prod-manifest")
PR closed ─────▶ cleanup: dbt run-operation drop_ci_schemas (this PR + any ci_pr_* older than 7 days)
```

| Stage | What it proves | Cost control |
|---|---|---|
| **Lint** | Style and correctness rules (`.sqlfluff`): lower-case keywords/identifiers, explicit aliases, qualified joins, consistent casts, indentation. The jinja templater needs no warehouse or secrets | free runner minutes |
| **Slim CI** | Every changed model *and everything downstream of it* builds and passes its tests against real data, in an isolated schema. Unchanged parents are read from production (`--defer`) instead of rebuilt | only modified+ nodes run on X-Small |
| **Deploy** | `main` = production. The manifest it publishes is the comparison state for the next PR | one build per merge |
| **Cleanup** | No orphaned CI schemas; the macro refuses any prefix that doesn't start with `ci_pr_` | — |

Before a production manifest exists (first run), slim CI falls back to a full build into the
PR schema: slower, but still correct.

### Why deploy from GitHub Actions instead of a dbt Cloud job
dbt Cloud is the development IDE (Studio, lineage, docs). Production runs are dbt Core on a
GitHub runner because:
- the same pinned dbt version and profile serve CI and prod, so what passed in CI is what deploys;
- the production manifest is a build artifact next to the commit that produced it;
- dbt Cloud's free plan would need a second credential setup. A dbt Cloud deploy job would
  also work, triggered by `elt_incremental.yml` through the API step that's already there.

## Verified on 2026-11-28
| Run | Result |
|---|---|
| `ci` (manual deploy) | lint ✅, deploy ✅: `dbt build --target prod` PASS=209, production manifest artifact published |
| PR #1 first push | slim-ci ✅ but **full build** (210 nodes, 31 s): the manifest lookup only matched `push` runs, and the deploy had been manual |
| PR #1 after the fix | slim-ci ✅ **6 nodes, 6 s**: "using production manifest from run …"; `stg_scorecard__institutions` deferred to prod |
| PR #1 merged (squash) | deploy on merge ✅ PASS=210 (incl. the new `is_public` test); cleanup ✅ dropped all 6 `CI_PR_1_*` schemas, 0 left |
| `legacy-nightly` | ✅ with the real `psql` client |
| `elt-incremental` | ✅ 750 rows incremental; Soda exit 1 (HR warning) surfaced as an annotation without blocking |
| First ever `ci` run | ❌ workflow file rejected: `runner.temp` isn't available in job-level `env`. Fixed by using a fixed key path |

## Configuration
| Item | Where |
|---|---|
| dbt profile (env vars only, no secrets) | `dbt/profiles.yml` (targets `ci`, `prod`) |
| Schema naming | `macros/generate_schema_name.sql`: prod → `marts`; CI → `ci_pr_<n>_marts` |
| Secrets | `SNOWFLAKE_ACCOUNT`, `SNOWFLAKE_DBT_PRIVATE_KEY` (plus ELT: `NEON_DATABASE_URL`, `SNOWFLAKE_LOADER_PRIVATE_KEY`) |
| Kill switch | repo variable `DBT_CI_ENABLED` (`true` enables the Snowflake jobs; lint always runs) |
| One-time setup | `bash scripts/set_github_secrets.sh` (run it yourself; pipes values to `gh secret set`, prints nothing) |

## Branch protection (recommended settings for `main`)
- Require a pull request before merging, with 1 approval (CODEOWNERS for `dbt/models/marts/**`, `snowflake/**`, `shared/**`).
- Required status checks: **`lint`** and **`slim-ci`**. Require branches to be up to date
  before merging (so slim CI compares against the latest production state).
- Block force pushes and branch deletion. Apply to administrators too.
- The `production` environment (used by `deploy`) can require a reviewer in a team setting;
  for a solo portfolio it's left open.

Apply with the GitHub CLI (changes repository settings; run deliberately):
```bash
gh api -X PUT repos/{owner}/{repo}/branches/main/protection \
  -H "Accept: application/vnd.github+json" \
  -f "required_status_checks[strict]=true" \
  -f "required_status_checks[contexts][]=lint" \
  -f "required_status_checks[contexts][]=slim-ci" \
  -F "enforce_admins=true" \
  -F "required_pull_request_reviews[required_approving_review_count]=1" \
  -F "restrictions=null" -F "allow_force_pushes=false" -F "allow_deletions=false"
```
Solo-developer note: with one account, a required approval blocks your own merges. Use
`required_approving_review_count=0` and keep the status checks required.

## Local workflow
```bash
python3.11 -m venv /tmp/lint && /tmp/lint/bin/pip install sqlfluff==4.5.0   # no dbt needed
/tmp/lint/bin/sqlfluff lint dbt/models dbt/tests
/tmp/lint/bin/sqlfluff fix  dbt/models/marts/core/fact_enrollment.sql
```
Develop in dbt Cloud Studio (target `dev`, schemas `dbt_dev_*`), open a PR, and let slim CI
prove it against real data before merging.
