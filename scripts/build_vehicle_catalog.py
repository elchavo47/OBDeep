#!/usr/bin/env python3
"""Builds iOS/App/VehicleCatalog.json (version 2) from server/data/vehicle_map.json.

Version 2 is make -> model -> generation. Generations carry the ids the coding server uses and the
VIN model codes that let the app recognise a car from its VIN offline. Makes from the previous
catalogue without coding profiles stay in the list, so every car can still get a profile.

    python3 scripts/build_vehicle_catalog.py
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "iOS" / "App" / "VehicleCatalog.json"
MAP = ROOT / "server" / "data" / "vehicle_map.json"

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
}
# Where the model code sits in the VIN (0-based start, length) for makes that encode it plainly.
VIN_MODEL = {mk: [6, 2] for mk in ("Volkswagen", "Audi", "Skoda", "Seat", "Cupra")}
VIN_MODEL.update({"Mercedes-Benz": [3, 3], "Smart": [3, 3]})


def main():
    old = json.loads(CATALOG.read_text(encoding="utf-8"))
    makes = {}
    for entry in old.get("makes", []):
        names = entry["models"] if old.get("version") == 1 else [m["name"] for m in entry["models"]]
        makes[entry["name"]] = {"name": entry["name"], "models": {n: [] for n in names}}
    generic = {}
    for generation in json.loads(MAP.read_text(encoding="utf-8"))["generations"]:
        make = makes.setdefault(generation["make"], {"name": generation["make"], "models": {}})
        if generation.get("generic"):
            generic[generation["make"]] = generation["id"]
            continue
        item = {"id": generation["id"], "name": generation["name"], "years": generation.get("years", "")}
        if generation.get("vin"):
            item["vin"] = generation["vin"]
        make["models"].setdefault(generation["model"], []).append(item)
    output = []
    for name in sorted(makes, key=str.lower):
        make = makes[name]
        entry = {"name": name, "models": [{"name": m, "generations": make["models"][m]} for m in sorted(make["models"], key=str.lower)]}
        if name in WMI:
            entry["wmi"] = WMI[name]
        if name in VIN_MODEL:
            entry["vinModel"] = VIN_MODEL[name]
        if name in generic:
            entry["generic"] = generic[name]
        output.append(entry)
    CATALOG.write_text(json.dumps({"version": 2, "makes": output}, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    generations = sum(len(m["generations"]) for e in output for m in e["models"])
    print(f"{len(output)} makes, {sum(len(e['models']) for e in output)} models, {generations} generations")


if __name__ == "__main__":
    main()
