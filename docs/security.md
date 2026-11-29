# Security

How data is protected: who can sign in, what each role sees, how data is encrypted, and how
secrets and keys are handled. Network controls are in [networking.md](networking.md).

## 1. Identity and authentication
| Principal | Type | Auth | Where the secret lives |
|---|---|---|---|
| `SVC_NF_LOADER` | Snowflake `TYPE = SERVICE` | RSA key pair (no password possible) | `~/.snowflake/` locally (mode 600); GitHub secret `SNOWFLAKE_LOADER_PRIVATE_KEY` |
| `SVC_NF_DBT` | Snowflake `TYPE = SERVICE` | RSA key pair; dbt Cloud holds an AES-256 encrypted copy plus passphrase | dbt Cloud credential store; GitHub secret `SNOWFLAKE_DBT_PRIVATE_KEY` (Soda) |
| Humans | Snowflake person users | SSO in production (§5); MFA otherwise | IdP |
| Neon source | Postgres role | Password in the connection string | `.env` (gitignored); GitHub secret `NEON_DATABASE_URL` |

Rules:
- No secret is ever committed. `.env.example` lists names only, and a pre-push scan checks
  for account IDs, keys and connection strings.
- Scripts never print secrets. `load_env_file` in the bash library parses `.env` without
  `eval`, and connection strings are passed as arguments, not logged.
- Service users can't use passwords at all. Snowflake is retiring single-factor password
  sign-in for service accounts, and key pairs rotate without downtime (§6).

## 2. Authorisation: role model
```
ACCOUNTADMIN
 └─ SYSADMIN ─┬─ NF_LOADER        write NF_RAW (append-only landing)
              ├─ NF_TRANSFORMER ──┬─ NF_PII_READER    unmasked email / birth date / salary
              │   (dbt, owns      ├─ NF_ALL_SCHOOLS   every row
              │    NF_ANALYTICS)  ├─ NF_REPORTER ── NF_ALL_SCHOOLS   all rows, PII masked
              │                   └─ NF_REPORTER_SOE                 Engineering rows, PII masked
              └─ (NF_GOVERNANCE database: policies, network rules, monitoring; owned by SYSADMIN)
```
- **Least privilege.** The loader can't read the marts, and reporters can't read RAW, staging
  or snapshots. Marts `SELECT` is granted by dbt (`+grants`) only to built, tested tables.
- **Separation of duties.** USERADMIN creates roles and users; SECURITYADMIN grants; SYSADMIN
  owns objects. dbt can **apply** policies but can't change or drop them.

## 3. Column masking (dynamic data masking)
| Column | Policy | Without `NF_PII_READER` |
|---|---|---|
| `dim_student.email` | `MP_EMAIL` | `*****@students.northfield.example` (domain kept for analysis) |
| `dim_student.birth_date` | `MP_BIRTH_DATE` | 1 January of the birth year (age bands still work) |
| RAW `students.email`, `students.birth_dt`, `employees.email` | `MP_PII_TEXT` | `***MASKED***` |
| RAW `employees.annual_salary` | `MP_SALARY_TEXT` | `NULL` |

Marts are rebuilt by `CREATE OR REPLACE`, which drops attached policies. The dbt post-hook
`apply_governance_policies` re-attaches them on every build, driven by column `meta`
(`masking_policy: mp_email`), so a new PII column is protected by a YAML line in code review.

## 4. Row access (row-level security)
`RAP_DEPARTMENT_SCOPE` on `dim_student.program_department_id` and
`dim_course_section.department_id`:
- `NF_ALL_SCHOOLS` in session → every row
- otherwise → only departments mapped to an active role in `NF_GOVERNANCE.POLICIES.ROLE_DEPARTMENT_SCOPE`

Facts are filtered through their dimension joins. Verified on 2026-11-28 with secondary roles off:

| Role | Student versions | Departments | Emails | Fact rows via section join |
|---|---:|---:|---|---:|
| NF_TRANSFORMER | 2,020 | 16 | clear | 17,481 |
| NF_REPORTER | 2,020 | 16 | masked | 17,481 |
| NF_REPORTER_SOE | 357 | 3 | masked | 3,237 |

**Secondary roles caveat.** `IS_ROLE_IN_SESSION` counts secondary roles. A person with
`DEFAULT_SECONDARY_ROLES = ('ALL')` who holds both a reporter role and `NF_PII_READER` sees
unmasked data. That's correct, because they're entitled to it. When testing a role on its own,
run `USE SECONDARY ROLES NONE`.

## 5. AD / Entra group → Snowflake role mapping (production design)
Provision with **SCIM** from the university IdP (Entra ID or Okta). Users and group memberships
sync automatically; nobody creates users by hand. Sign-in is SAML SSO, with MFA enforced at the IdP.

| IdP group | Snowflake role | Gets |
|---|---|---|
| `DW-Engineers` | NF_TRANSFORMER | build + read everything, PII |
| `DW-Ingestion-Service` | (service user, not a group) | — |
| `IR-Analysts` | NF_REPORTER | all marts, PII masked |
| `Registrar-PII` | NF_PII_READER (+ NF_REPORTER) | unmasked student PII |
| `SOE-Analysts` | NF_REPORTER_SOE | Engineering rows only, masked |
| `HR-Analytics` (Phase 4) | NF_REPORTER_HR + NF_PII_READER_HR | HR marts, salary visible |

A new school scope = one IdP group + one role + rows in `ROLE_DEPARTMENT_SCOPE`. No policy
change is needed.

## 6. Key rotation (zero downtime)
Snowflake allows two public keys per user (`RSA_PUBLIC_KEY`, `RSA_PUBLIC_KEY_2`):
1. Generate a new pair (runbook §1.2) and set it as the **spare** key:
   `alter user svc_nf_dbt set rsa_public_key_2 = '<new>';`
2. Update the consumers (dbt Cloud credential, GitHub secret) to the new private key and run once.
3. Retire the old key: `alter user svc_nf_dbt unset rsa_public_key;`
4. Check `desc user svc_nf_dbt` fingerprints against
   `openssl rsa -pubin -in new.pub -outform DER | openssl dgst -sha256 -binary | openssl enc -base64`.

Rotate every 90 days, and immediately after any exposure. This was done for real during
setup, when a key was pasted into a chat: old key unset, new fingerprint confirmed.

## 7. Encryption
| Where | At rest | In transit |
|---|---|---|
| Snowflake | AES-256, hierarchical keys, automatic rotation. Tri-Secret Secure (customer-managed key) is available on Business Critical | TLS 1.2+ for every client (Python connector, dbt, Snowsight) |
| Internal stage `@NF_RAW.META.LANDING` | `SNOWFLAKE_SSE` (AES-256); files purged after COPY | `PUT` over TLS |
| Neon Postgres | AES-256 at rest (provider-managed) | `sslmode=require` + `channel_binding=require` |
| GitHub Actions secrets | libsodium sealed boxes; masked in logs | TLS |
| Landing files on the runner | ephemeral VM, deleted with the job | — |
| Laptop | FileVault; keys mode 600 in `~/.snowflake` | — |

## 8. Audit
- `SNOWFLAKE.ACCOUNT_USAGE.LOGIN_HISTORY`, `QUERY_HISTORY`, `ACCESS_HISTORY` (Enterprise:
  column-level read lineage, which shows who read `email` and when).
- `NF_RAW.META.LOAD_LOG`, `legacy_rpt.job_runs`, and the dbt run log in Snowflake.
- GitHub: commit history, workflow runs, and auto-opened `pipeline-failure` issues.

## Third-party loader (Phase 6: Fivetran)
- **Isolation:** Fivetran writes only to `NF_FIVETRAN` through role `NF_FIVETRAN_LOADER`, which has
  no access to `NF_RAW`, `NF_ANALYTICS` or `NF_GOVERNANCE` (verified: `select` on `NF_RAW` fails).
  `NF_TRANSFORMER` reads it through future grants, so dbt can build from it.
- **Auth:** `SVC_NF_FIVETRAN` is `TYPE=SERVICE` with key-pair auth only. The private key was pasted
  into Fivetran by the owner; it isn't stored in the repo, `.env`, or GitHub secrets.
- **Source:** Neon role `fivetran_reader` has `SELECT` on `legacy_sis/hr/fin` only, can't see
  `legacy_rpt`, and can't write.
- **Spend:** the destination uses `NF_WH`, so `NF_MONTHLY_CAP` bounds Fivetran's warehouse usage too.
- **Vendor risk:** Fivetran stores both credentials. Revoke with `alter user svc_nf_fivetran set
  disabled = true;` and `drop role fivetran_reader;` in Neon, then delete the connector.
