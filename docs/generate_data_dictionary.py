"""Generate docs/data_dictionary.md from the dbt YAML (single source of truth: model docs).

    python docs/generate_data_dictionary.py
"""
from __future__ import annotations

import glob
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
LAYERS = [("Marts", "marts"), ("Intermediate", "intermediate"), ("Staging", "staging")]


def main() -> None:
    models: dict[str, list[dict]] = {name: [] for name, _ in LAYERS}
    for f in sorted(glob.glob(str(ROOT / "dbt/models/**/*.yml"), recursive=True)):
        layer = next((name for name, d in LAYERS if f"/models/{d}/" in f), None)
        for m in (yaml.safe_load(open(f)) or {}).get("models", []) or []:
            if layer:
                models[layer].append(m)
    out = ["# Data dictionary", "",
           "Generated from the dbt model YAML by `docs/generate_data_dictionary.py`. Don't edit by hand.", "",
           "🔒 = PII, masked by a Snowflake policy unless `NF_PII_READER` is in session.", ""]
    for layer, _ in LAYERS:
        out += [f"## {layer}", ""]
        for m in sorted(models[layer], key=lambda x: x["name"]):
            desc = " ".join(str(m.get("description", "")).split())
            out += [f"### `{m['name']}`", "", desc, "", "| Column | Description |", "|---|---|"]
            for c in m.get("columns", []) or []:
                meta = {**(c.get("meta") or {}), **((c.get("config") or {}).get("meta") or {})}
                lock = " 🔒" if meta.get("pii") or meta.get("masking_policy") else ""
                cdesc = " ".join(str(c.get("description", "")).split()).replace("|", "\\|")
                out.append(f"| `{c['name']}`{lock} | {cdesc} |")
            out.append("")
    (ROOT / "docs/data_dictionary.md").write_text("\n".join(out))
    n = sum(len(v) for v in models.values())
    print(f"wrote docs/data_dictionary.md ({n} models)")


if __name__ == "__main__":
    main()
