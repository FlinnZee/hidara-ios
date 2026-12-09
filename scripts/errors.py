"""Prints the compiler errors from an xcodebuild log, including the ones Xcode hides in byte arrays."""
import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
found = []
for m in re.finditer(r"\[(\d+(?:, \d+){20,})", text):
    try:
        decoded = bytes(int(x) for x in m.group(1).split(", ")).decode("utf-8", "replace")
    except ValueError:
        continue
    for line in decoded.replace("\/", "/").replace('\\"', '"').split("\n"):
        if "error:" in line:
            found.append(line.split("/App/Sources/")[-1].strip())
for line in text.splitlines():
    if " error: " in line and "malformed JSON" not in line:
        found.append(line.split("/App/Sources/")[-1].strip())
seen = set()
for line in found:
    if line not in seen:
        seen.add(line)
        print(line[:300])
