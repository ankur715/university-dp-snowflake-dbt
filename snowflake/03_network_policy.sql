-- =============================================================================================
-- 03_network_policy.sql — network rules + a user-level network policy for the dbt service user.
--
-- Created but NOT attached by default: attaching it to SVC_NF_DBT blocks every other source IP,
-- including the laptop that runs migration/reconcile.py as that user. Attach once
-- reconciliation runs from dbt Cloud / CI only (see docs/networking.md).
--
-- Why user-level, not account-level: humans sign in from changing networks with MFA/SSO.
-- Service users have fixed, known callers, so they get the tightest rule.
-- =============================================================================================

-- dbt Cloud (multi-cell, US region) outbound IPs, as shown on the Snowflake connection page.
use role sysadmin;
create network rule if not exists nf_governance.policies.nr_dbt_cloud_us
    type = ipv4
    mode = ingress
    value_list = ('52.3.77.232', '3.214.191.130', '34.233.79.135')
    comment = 'dbt Cloud US multi-cell egress IPs';

use role securityadmin;
grant usage on database nf_governance to role securityadmin;
grant usage on schema nf_governance.policies to role securityadmin;

create network policy if not exists np_svc_nf_dbt
    allowed_network_rule_list = ('nf_governance.policies.nr_dbt_cloud_us')
    comment = 'SVC_NF_DBT may only connect from dbt Cloud';

-- Attach (deliberately commented; see header):
-- alter user svc_nf_dbt set network_policy = np_svc_nf_dbt;
-- Detach:
-- alter user svc_nf_dbt unset network_policy;

-- SVC_NF_LOADER runs on GitHub-hosted runners, whose IPs change across a very large range.
-- Options, in order of preference (docs/networking.md):
--   1. GitHub larger runners with static egress IPs -> a rule like the one above
--   2. a self-hosted runner in the university network (on-prem egress range)
--   3. Snowflake private connectivity (PrivateLink) from a cloud VPC
-- Until then the loader relies on key-pair auth + least privilege (write-only to RAW).

show network policies like 'NP_SVC_NF_DBT';
describe network policy np_svc_nf_dbt;
