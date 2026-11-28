# Networking

## Data paths
```
Neon (AWS us-east-1) ──TLS 5432──▶ GitHub runner / laptop ──TLS 443──▶ Snowflake (AWS us-east-1)
                                                                          ▲
dbt Cloud (US multi-cell) ─────────────────────TLS 443────────────────────┘
Snowsight (browser, SSO) ──────────────────────TLS 443────────────────────┘
```
Neon and Snowflake were placed in the same AWS region (us-east-1) on purpose: lower latency
and no cross-region transfer charges.

## Controls in place
| Control | Status | Detail |
|---|---|---|
| TLS everywhere | ✅ | Snowflake connector, dbt and Snowsight use TLS 1.2+; Neon requires `sslmode=require` plus channel binding |
| Network rule `NR_DBT_CLOUD_US` | ✅ created | dbt Cloud egress IPs `52.3.77.232`, `3.214.191.130`, `34.233.79.135` |
| Network policy `NP_SVC_NF_DBT` | ⏸ created, **not attached** | Attaching it would block `migration/reconcile.py`, which runs from a laptop as the same user |
| Loader IP restriction | ❌ not possible yet | GitHub-hosted runners use a very large, changing IP range |

### Turning on the dbt user's policy
1. Move reconciliation off the laptop: run it in GitHub Actions or as a dbt Cloud job.
2. `alter user svc_nf_dbt set network_policy = np_svc_nf_dbt;`
3. Test: a connection from any other IP fails with *"Incoming request with IP … is not allowed"*.
4. Rollback: `alter user svc_nf_dbt unset network_policy;`

### Restricting the loader (options, best first)
1. **GitHub larger runners with static egress IPs.** Add them to a network rule and a policy on `SVC_NF_LOADER`.
2. **Self-hosted runner inside the university network.** Allow the campus egress range, which is the usual on-prem pattern.
3. **AWS PrivateLink** (Business Critical edition) from a VPC-hosted runner. Traffic never touches the internet.

## Why user-level policies
An account-level policy would also apply to people. They sign in from home, campus and VPN,
and are already protected by SSO and MFA. Service users have a small, known set of callers, so
they get the tightest rules. Snowflake evaluates a user policy instead of the account policy,
so the two can coexist.

## Egress from Snowflake
None is configured. External functions, external access integrations and stage integrations
to S3/Azure are deliberately absent. If Phase 4 ever calls the College Scorecard API from
inside Snowflake, it would need an `EXTERNAL ACCESS INTEGRATION` with an egress network rule
for `api.data.gov` only. The current design calls the API from Python on the runner instead.
