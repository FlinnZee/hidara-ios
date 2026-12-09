"""Print "<device type id> <runtime id>" for the newest iPhone simulator (prefers the plain Pro model)."""
import json
import re
import sys

data = json.load(sys.stdin)
best = None
for runtime, devices in data.get("devices", {}).items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    ver = (int(m.group(1)), int(m.group(2)))
    for d in devices:
        name = d.get("name", "")
        if not name.startswith("iPhone") or not d.get("isAvailable", True):
            continue
        num = re.search(r"iPhone (\d+)", name)
        score = (ver, int(num.group(1)) if num else 0, "Pro" in name and "Max" not in name, "Pro" in name)
        if best is None or score > best[0]:
            best = (score, d["deviceTypeIdentifier"], runtime, name)

if best is None:
    sys.exit("no iPhone simulator found")
print(f"{best[3]} / {best[2]}", file=sys.stderr)
print(best[1], best[2])
