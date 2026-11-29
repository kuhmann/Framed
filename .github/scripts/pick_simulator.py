"""Prints the id of an iPhone simulator to test on.

Reads `xcodebuild -showdestinations` output first. When that lists no iPhone, creates one from
the newest installed iOS runtime with `simctl`.
"""

import json
import re
import subprocess
import sys


def from_destinations(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    found = []
    for line in text.splitlines():
        if "platform:iOS Simulator" not in line:
            continue
        fields = dict(re.findall(r"(\w+):([^,}]+)", line))
        name = fields.get("name", "").strip()
        sim_id = fields.get("id", "").strip()
        if not name.startswith("iPhone") or not sim_id or "placeholder" in sim_id:
            continue
        version = tuple(int(p) for p in re.findall(r"\d+", fields.get("OS", "0")))
        # Prefer the newest OS, then a plain Pro model, which is close to the phones people carry.
        found.append((version, "Pro" in name and "Max" not in name, name, sim_id))
    found.sort()
    return found[-1][3] if found else None


def create():
    data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "available", "-j"]))
    runtimes = [r for r in data["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable", True)]
    if not runtimes:
        sys.exit("No iOS simulator runtime installed")
    runtime = sorted(runtimes, key=lambda r: tuple(int(p) for p in re.findall(r"\d+", r["version"])))[-1]
    phones = [d for d in runtime.get("supportedDeviceTypes", []) if d.get("productFamily") == "iPhone"]
    if not phones:
        sys.exit("The newest iOS runtime supports no iPhone")
    pro = [d for d in phones if d["name"].endswith(" Pro")]
    device = (pro or phones)[-1]
    print(f"Creating {device['name']} on {runtime['name']}", file=sys.stderr)
    return subprocess.check_output(
        ["xcrun", "simctl", "create", "Halfstop Test", device["identifier"], runtime["identifier"]], text=True
    ).strip()


print(from_destinations(sys.argv[1]) or create())
