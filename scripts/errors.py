"""Prints the compiler errors from an xcodebuild log, including the ones Xcode hides in byte arrays."""
import json
import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
found = []
for m in re.finditer(r"\[(\d+(?:, \d+){20,})", text):
    try:
        raw = bytes(int(x) for x in m.group(1).split(", ")).decode("utf-8", "replace")
    except ValueError:
        continue
    try:
        output = json.loads(raw).get("output", "")
    except ValueError:
        output = raw
    found += [line for line in output.splitlines() if "error:" in line]
found += [line for line in text.splitlines() if " error: " in line and "malformed JSON" not in line]
seen = set()
for line in found:
    line = line.split("/App/Sources/")[-1].strip()
    if line not in seen:
        seen.add(line)
        print(line[:300])
