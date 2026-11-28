"""Extract peer institutions from the U.S. Department of Education College Scorecard API.

REST patterns shown here:
  * page-number pagination (`page`, `per_page`) with the total taken from `metadata.total`
  * rate limits: reads `X-RateLimit-Remaining`, honours `Retry-After`, exponential backoff
    on 429 / 5xx, and fails fast on other 4xx (bad key, bad query)
  * field projection (`fields=`) so only the needed columns cross the network
  * output in the same landing format as extract_postgres.py (gzip CSV + manifest), so
    load_snowflake.py loads it unchanged: NF_RAW.SCORECARD.INSTITUTIONS

API key: SCORECARD_API_KEY from api.data.gov (free). Without one the public DEMO_KEY is used,
which allows roughly 10 requests/hour, plenty for ~2 pages of one state.

Usage:
    python -m ingestion.extract_api                       # New York, 4-year bachelor's institutions
    python -m ingestion.extract_api --states NY NJ CT
"""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import logging
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from ingestion.config import LANDING_DIR, NULL_MARKER, load_env, setup_logging

log = logging.getLogger("extract_api")

BASE_URL = "https://api.data.gov/ed/collegescorecard/v1/schools.json"
PER_PAGE = 100
MAX_ATTEMPTS = 5

# API field -> landing column (snake_case, stable even if the API renames nested paths)
FIELDS: dict[str, str] = {
    "id": "unitid",
    "school.name": "institution_name",
    "school.city": "city",
    "school.state": "state",
    "school.ownership": "ownership_code",
    "school.locale": "locale_code",
    "school.school_url": "school_url",
    "latest.student.size": "undergrad_enrollment",
    "latest.admissions.admission_rate.overall": "admission_rate",
    "latest.completion.completion_rate_4yr_150nt": "completion_rate_150",
    "latest.student.retention_rate.four_year.full_time": "retention_rate_ft",
    "latest.cost.avg_net_price.overall": "avg_net_price",
    "latest.cost.tuition.in_state": "tuition_in_state",
    "latest.cost.tuition.out_of_state": "tuition_out_of_state",
    "latest.aid.pell_grant_rate": "pell_grant_rate",
    "latest.earnings.10_yrs_after_entry.median": "median_earnings_10yr",
}


def fetch_page(params: dict[str, Any], api_key: str) -> dict[str, Any]:
    query = urllib.parse.urlencode({**params, "api_key": api_key})
    url = f"{BASE_URL}?{query}"
    delay = 2.0
    for attempt in range(1, MAX_ATTEMPTS + 1):
        req = urllib.request.Request(url, headers={"User-Agent": "northfield-dp-portfolio/1.0",
                                                   "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                remaining = resp.headers.get("X-RateLimit-Remaining")
                body = json.loads(resp.read())
                log.info("page %s ok (rate limit remaining: %s)", params["page"], remaining)
                if remaining is not None and int(remaining) <= 1:
                    log.warning("rate limit nearly exhausted; pausing 60s before the next call")
                    time.sleep(60)
                return body
        except urllib.error.HTTPError as exc:
            if exc.code == 429 or exc.code >= 500:
                wait = float(exc.headers.get("Retry-After") or delay)
                log.warning("HTTP %s on page %s (attempt %d/%d); retrying in %.0fs",
                            exc.code, params["page"], attempt, MAX_ATTEMPTS, wait)
                time.sleep(wait)
                delay *= 2
                continue
            # 4xx other than 429: the request itself is wrong; retrying won't help
            raise SystemExit(f"Scorecard API error HTTP {exc.code}: {exc.read()[:300]!r}") from exc
        except urllib.error.URLError as exc:
            log.warning("network error on page %s (attempt %d/%d): %s", params["page"], attempt,
                        MAX_ATTEMPTS, exc.reason)
            time.sleep(delay)
            delay *= 2
    raise SystemExit(f"giving up on page {params['page']} after {MAX_ATTEMPTS} attempts")


def to_text(v: Any) -> str:
    return NULL_MARKER if v is None else str(v)


def main() -> None:
    setup_logging()
    load_env()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("--states", nargs="+", default=["NY"], help="two-letter state codes")
    args = p.parse_args()

    api_key = os.environ.get("SCORECARD_API_KEY") or "DEMO_KEY"
    if api_key == "DEMO_KEY":
        log.warning("SCORECARD_API_KEY not set: using DEMO_KEY (low hourly limit)")

    run_id = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    run_dir = LANDING_DIR / f"{run_id}_scorecard"
    run_dir.mkdir(parents=True, exist_ok=True)
    file_name = f"scorecard__institutions__{run_id}.csv.gz"
    extracted_at = datetime.now(timezone.utc).isoformat()
    cols = list(FIELDS.values()) + ["extracted_at"]

    base = {
        "school.state": ",".join(s.upper() for s in args.states),
        "school.degrees_awarded.predominant": 3,      # predominantly bachelor's
        "school.operating": 1,
        "fields": ",".join(FIELDS),
        "per_page": PER_PAGE,
        "sort": "id",                                 # stable order across pages
    }
    rows, page, total = 0, 0, None
    with gzip.open(run_dir / file_name, "wt", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(cols)
        while total is None or page * PER_PAGE < total:
            body = fetch_page({**base, "page": page}, api_key)
            total = int(body["metadata"]["total"])
            results = body.get("results", [])
            if not results:
                break
            for r in results:
                w.writerow([to_text(r.get(api_field)) for api_field in FIELDS] + [extracted_at])
            rows += len(results)
            page += 1
    log.info("extracted %d of %d institutions in %d page(s)", rows, total or 0, page)
    if total is not None and rows != total:
        raise SystemExit(f"row count mismatch: API reported {total}, extracted {rows}")

    manifest = {
        "run_id": run_id,
        "extracted_at": extracted_at,
        "mode": "full",
        "lookback_hours": 0,
        "tables": [{
            "schema": "scorecard", "table": "institutions", "primary_key": ["unitid"],
            "columns": cols, "file": file_name, "rows": rows,
            "window_start": None, "window_end": extracted_at,
        }],
    }
    (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=2))
    log.info("run %s -> %s (load with: python -m ingestion.load_snowflake --run-dir %s)",
             run_id, run_dir, run_dir)


if __name__ == "__main__":
    main()
