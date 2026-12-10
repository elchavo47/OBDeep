#!/usr/bin/env python3
"""Builds iOS/App/VehicleCatalog.json (version 2) from server/data/vehicle_map.json.

The app offers exactly the vehicles the coding database knows: make -> model -> generation, with the
server's generation ids and the VIN model codes used for offline recognition. Makes that also have
make-wide profiles get an extra "Diğer modeller" entry pointing at those.

    python3 scripts/build_vehicle_catalog.py [path/to/vehicle_map.json]
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "iOS" / "App" / "VehicleCatalog.json"
MAP = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "server" / "data" / "vehicle_map.json"

# World manufacturer identifiers (VIN characters 1-3) for makes sold in Turkey.
WMI = {
    "Volkswagen": ["WVW", "WVG", "WV1", "WV2", "WV3", "AAV", "3VW", "1VW"],
    "Audi": ["WAU", "WA1", "WUA", "TRU"],
    "Skoda": ["TMB", "TMP"],
    "Seat": ["VSS"],
    "Cupra": ["VSS"],
    "Mercedes-Benz": ["WDD", "WDB", "WDC", "WDF", "W1K", "W1N", "W1V", "W1T", "WMX"],
    "Smart": ["WME"],
    "BMW": ["WBA", "WBS", "WBX", "WBY", "WB1"],
    "Mini": ["WMW"],
    "Renault": ["VF1", "VF2", "VF6", "VF8"],
    "Dacia": ["UU1", "UU3"],
    "Peugeot": ["VF3", "VR3"],
    "Citroën": ["VF7", "VR7"],
    "Opel": ["W0L", "W0V", "VXK"],
    "Fiat": ["ZFA", "ZFB", "ZFC"],
    "Tofaş": ["NM4"],
    "Alfa Romeo": ["ZAR"],
    "Ford": ["WF0", "NM0", "1FA", "1FM", "3FA"],
    "Toyota": ["JTD", "JTE", "JTH", "JTN", "NMT", "SB1", "VNK", "JT1", "JT2"],
    "Honda": ["JHM", "SHH", "SHS", "NLA"],
    "Hyundai": ["KMH", "NLH", "TMA", "KMF"],
    "Kia": ["KNA", "KNE", "U5Y", "KNC"],
    "Nissan": ["SJN", "VSK", "JN1", "JN8", "VNV"],
    "Volvo": ["YV1", "YV4"],
    "Tesla": ["5YJ", "7SA", "LRW", "XP7"],
    "Mazda": ["JMZ", "JM1"],
    "Suzuki": ["JSA", "TSM", "VSE"],
    "Jeep": ["1C4", "ZAC"],
    "Land Rover": ["SAL"],
    "Porsche": ["WP0", "WP1"],
    "Mitsubishi": ["JMB", "MMB", "JA3"],
    "Subaru": ["JF1", "JF2"],
    "Togg": ["NLT"],
    "Lada": ["XTA"],
    "Chery": ["LVV", "LVT", "LNN"],
}
# Where the model code sits in the VIN (0-based start, length) for makes that encode it plainly.
VIN_MODEL = {mk: [6, 2] for mk in ("Volkswagen", "Audi", "Skoda", "Seat", "Cupra")}
VIN_MODEL.update({"Mercedes-Benz": [3, 3], "Smart": [3, 3]})


OTHER = "Diğer modeller"


def main():
    makes = {}
    generic = {}
    for generation in json.loads(MAP.read_text(encoding="utf-8"))["generations"]:
        models = makes.setdefault(generation["make"], {})
        if generation.get("generic"):
            generic[generation["make"]] = generation["id"]
            continue
        item = {"id": generation["id"], "name": generation["name"], "years": generation.get("years", "")}
        if generation.get("vin"):
            item["vin"] = generation["vin"]
        models.setdefault(generation["model"], []).append(item)
    output = []
    for name in sorted(makes, key=str.lower):
        models = [{"name": m, "generations": makes[name][m]} for m in sorted(makes[name], key=str.lower)]
        if name in generic:
            models.append({"name": OTHER, "generations": [{"id": generic[name], "name": "Genel profil (tüm modeller)", "years": ""}]})
        entry = {"name": name, "models": models}
        for key, table in (("wmi", WMI), ("vinModel", VIN_MODEL), ("generic", generic)):
            if name in table:
                entry[key] = table[name]
        output.append(entry)
    missing = sorted(set(makes) - set(WMI))
    if missing:
        raise SystemExit(f"add WMI codes for: {missing}")
    CATALOG.write_text(json.dumps({"version": 2, "makes": output}, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    generations = sum(len(m["generations"]) for e in output for m in e["models"])
    print(f"{len(output)} makes, {sum(len(e['models']) for e in output)} models, {generations} generations")


if __name__ == "__main__":
    main()
