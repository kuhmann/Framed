"""Prints the id of the newest iPhone simulator from `xcodebuild -showdestinations` output."""

import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
found = []
for line in text.splitlines():
    if "platform:iOS Simulator" not in line:
        continue
    fields = dict(re.findall(r"(\w+):([^,}]+)", line))
    name = fields.get("name", "").strip()
    sim_id = fields.get("id", "").strip()
    os_version = fields.get("OS", "0").strip()
    if not name.startswith("iPhone") or not sim_id or "placeholder" in sim_id:
        continue
    version = tuple(int(p) for p in re.findall(r"\d+", os_version))
    # Prefer the newest OS, then a plain Pro model, which is close to the phones people carry.
    found.append((version, "Pro" in name and "Max" not in name, name, sim_id))

if not found:
    sys.exit("No iPhone simulator found")
found.sort()
print(found[-1][3])
