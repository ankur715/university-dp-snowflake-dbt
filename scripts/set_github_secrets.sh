#!/usr/bin/env bash
# Set the GitHub Actions secrets/variables this repo's workflows need. Run it YOURSELF from the
# repo root (it reads .env and ~/.snowflake keys and pipes them straight to `gh secret set`;
# nothing is printed). Requires: gh auth login, write access to the repo.
#
#   bash scripts/set_github_secrets.sh
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
envval() { grep -E "^$1=" .env | head -1 | cut -d= -f2-; }

set_secret_value() {   # name value
    if [ -z "$2" ]; then echo "  skip $1 (empty)"; return; fi
    printf '%s' "$2" | gh secret set "$1" --repo "$repo" && echo "  set  $1"
}
set_secret_file() {    # name file
    if [ ! -f "$2" ]; then echo "  skip $1 (missing $2)"; return; fi
    gh secret set "$1" --repo "$repo" < "$2" && echo "  set  $1"
}

echo "Setting secrets on $repo"
set_secret_value NEON_DATABASE_URL "$(envval NEON_DATABASE_URL)"
set_secret_value SNOWFLAKE_ACCOUNT "$(envval SNOWFLAKE_ACCOUNT)"
set_secret_file  SNOWFLAKE_LOADER_PRIVATE_KEY "$HOME/.snowflake/svc_nf_loader.p8"
set_secret_file  SNOWFLAKE_DBT_PRIVATE_KEY    "$HOME/.snowflake/svc_nf_dbt.p8"
host="$(envval DBT_CLOUD_HOST)"
if [ -n "$host" ]; then gh variable set DBT_CLOUD_HOST --repo "$repo" --body "$host" && echo "  var  DBT_CLOUD_HOST"; fi
gh variable set DBT_CI_ENABLED --repo "$repo" --body true && echo "  var  DBT_CI_ENABLED=true"
echo "Done. Names only:"; gh secret list --repo "$repo"
