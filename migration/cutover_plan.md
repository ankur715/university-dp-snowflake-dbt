# Cutover plan: legacy nightly batch → Snowflake + dbt

Scope: wave 1 in [`job_inventory.csv`](job_inventory.csv) (J01–J07, J14–J15). That covers SIS
enrollment reporting: `RPT.ENROLLMENT`, `RPT.STUDENT_CURRENT`, `RPT.TERM_SUMMARY` and their QA.
HR, finance and admissions (wave 2) follow the same playbook in Phase 4.

## 1. Approach: parallel run, then switch consumers, then decommission
1. **Parallel run.** Legacy cron keeps running and stays the system of record. The new
   pipeline runs nightly right after it, against the same source state.
2. **Reconcile every night.** `migration/reconcile.py` compares legacy and new metrics.
   Differences must be MATCH or EXPLAINED (rules R1/R2, sized from the source each run).
3. **Switch consumers.** Point the registrar's reports and analyst queries at
   `NF_ANALYTICS.MARTS` (role `NF_REPORTER`).
4. **Decommission.** Legacy jobs are disabled first and deleted only after the rollback window.

## 2. Entry criteria (start the parallel run)
- [x] Phase 1 pipeline deployed: incremental ELT, dbt build green (96/96)
- [x] Legacy jobs reproducible as scripts with exit codes (`legacy/jobs/`)
- [x] Reconciliation automated with an explicit known-differences list
- [ ] dbt Cloud Production environment and job (target `prod`, schema `MARTS`)
- [ ] `elt_incremental` and `legacy_nightly` workflows scheduled, with failure alerts (Phase 3)

## 3. Exit criteria (go/no-go for switching consumers)
| # | Criterion | Evidence |
|---|---|---|
| G1 | 10 consecutive nightly runs with 0 MISMATCH | `reconciliation/legacy_vs_snowflake.md` history |
| G2 | Includes a term-close cycle: grades posted and corrected | Grade-point rows EXPLAINED only by R2 |
| G3 | New pipeline finishes before 06:00 UTC on every run | GitHub Actions + dbt Cloud run history |
| G4 | All dbt tests pass; freshness within SLA (Phase 3) | dbt Cloud job artifacts |
| G5 | Registrar signs off the term summary (R1/R2 explained to them) | Sign-off email / ticket |
| G6 | Rollback rehearsed once in a test window | Runbook entry |

**R1 and R2 are business decisions, not bugs to copy.** The new platform is right to collapse
a drop + re-enrol into one row and to derive grade points from the letter. The registrar
approves the change in G5. We do not reproduce legacy defects.

## 4. Cutover timeline (business day = D)
| When | Step | Owner |
|---|---|---|
| D-10 → D-1 | Parallel run; daily reconcile review in stand-up | DW Engineering |
| D-5 | Change request approved; consumers notified of the switch date | DW lead |
| D-2 | Freeze: no model changes on `main` except fixes for reconcile findings | DW Engineering |
| D-1 | Final reconcile green; G1–G6 checked; go/no-go call | DW lead + Registrar |
| D 06:00 | Re-point reports to `NF_ANALYTICS.MARTS`; grant `NF_REPORTER` to the AD group | BI team |
| D 06:30 | Smoke test: term summary values equal yesterday's reconciled numbers | Registrar analyst |
| D 07:00 | Comment out the legacy reporting lines in `crontab.txt` (**disable, don't delete**) | Batch admin |
| D+1 → D+14 | Hypercare: on-call watches nightly runs; legacy mart kept read-only | DW Engineering |
| D+30 | Decommission: drop `legacy_rpt` (after a final export), retire J01–J07 | DW lead |

## 5. Rollback (any time up to D+14)
Trigger: a reconciliation MISMATCH that can't be explained within 4 hours, a missed 06:00
SLA two days in a row, or a P1 data issue reported by the registrar.
1. Re-enable the legacy crontab lines; run `legacy/jobs/nightly.sh` by hand (about 1 minute).
2. Re-point reports to `legacy_rpt` (the connection change is kept in the change request).
3. Keep the new pipeline running in parallel: its loads are idempotent, so nothing to undo.
4. Root-cause, add the fix + a regression test or reconcile rule, and restart the G1 count.

## 6. Risks and mitigations
| Risk | Mitigation |
|---|---|
| Late-arriving source rows missed | 72 h extract lookback + append-only RAW + dedupe in staging |
| Snapshot not run on a given day → two major changes merge into one version | dbt job runs the snapshot every night; freshness alert (Phase 3) |
| Reconcile compares different source states | Run order: load → dbt build → reconcile with no source changes in between; legacy refresh timestamp is logged |
| Consumers depend on legacy column names | View-based compatibility layer for one release if needed |
| Snowflake cost surprise | X-Small, 60 s auto-suspend, 10-credit monitor with suspend |
| Key leakage | Key-pair auth, rotation runbook (exercised during Phase 1 setup) |

## 7. Communication
- Weekly status to the registrar and IR during the parallel run, with the reconcile summary.
- Cutover notice on D-5 and D-1; "done" note at D 07:00 with the rollback contact.
- Known-difference explainer (R1/R2) attached to the change request.
