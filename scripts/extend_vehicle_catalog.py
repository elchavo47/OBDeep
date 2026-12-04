#!/usr/bin/env python3
"""Merge NHTSA vPIC models into iOS/App/VehicleCatalog.json (needs internet).

The bundled catalog is the offline source for the vehicle profile picker. vPIC is US-centric,
so this only adds models to makes that already exist in the file; it never adds new makes.

    python3 scripts/extend_vehicle_catalog.py            # all makes
    python3 scripts/extend_vehicle_catalog.py Fiat Ford  # selected makes
"""
import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

CATALOG = Path(__file__).resolve().parent.parent / "iOS" / "App" / "VehicleCatalog.json"
URL = "https://vpic.nhtsa.dot.gov/api/vehicles/GetModelsForMake/{}?format=json"


def vpic_models(make):
    with urllib.request.urlopen(URL.format(urllib.parse.quote(make)), timeout=20) as response:
        return [row["Model_Name"].strip() for row in json.load(response)["Results"] if row.get("Model_Name")]


def main(selected):
    data = json.loads(CATALOG.read_text(encoding="utf-8"))
    for entry in data["makes"]:
        if selected and entry["name"] not in selected:
            continue
        try:
            fresh = vpic_models(entry["name"])
        except OSError as error:
            print(f"skip {entry['name']}: {error}", file=sys.stderr)
            continue
        known = {m.lower() for m in entry["models"]}
        added = sorted({m for m in fresh if m.lower() not in known}, key=str.lower)
        entry["models"] = sorted(entry["models"] + added, key=str.lower)
        print(f"{entry['name']}: +{len(added)}")
    CATALOG.write_text(json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main(set(sys.argv[1:]))
