#!/usr/bin/env python3
"""Puts a new hidara for iPhone on the website (hidara.pages.dev/ios).

The page and the app read ios.json from hidara's update server (R2 bucket hidara-updates,
served by the updates worker): the page shows the version, size and checksum and its
button leads to the IPA, and the app shows "hidara X is out" on Home.

    python scripts/release.py                    checks build-out/hidara.ipa, writes build-out/release/
    python scripts/release.py --run 4852...      the same with the IPA from that CI run
    python scripts/release.py --publish          ...then uploads: the IPA first, ios.json last,
                                                 so nobody is sent to an IPA that isn't there yet

Before a release: bump MARKETING_VERSION (and CURRENT_PROJECT_VERSION) in project.yml and
write the notes at the top of changelog.json.
"""
import hashlib
import json
import plistlib
import re
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SERVER = "https://hidara-updates.drv0id.workers.dev"
PAGE = "https://hidara.pages.dev/ios"
REPO = "FlinnZee/hidara-ios"
WRANGLER = "wrangler@4.166.0"
# Cloudflare turns away Python's own user agent
AGENT = {"User-Agent": "hidara-release"}


def fail(message):
    print(f"FAIL  {message}")
    sys.exit(1)


def sh(*args, cwd=ROOT):
    print("> " + " ".join(args))
    return subprocess.run(" ".join(args), cwd=cwd, shell=True, check=True,
                          capture_output=True, encoding="utf-8", errors="replace").stdout.strip()


args = sys.argv[1:]
publish = "--publish" in args
run = args[args.index("--run") + 1] if "--run" in args else None

# ------------------------------------------------------------ the version being released
spec = (ROOT / "project.yml").read_text(encoding="utf-8")
version = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', spec)
build = re.search(r'CURRENT_PROJECT_VERSION:\s*"([^"]+)"', spec)
if not version or not build:
    fail("no MARKETING_VERSION / CURRENT_PROJECT_VERSION in project.yml")
version, build = version.group(1), build.group(1)

changelog = json.loads((ROOT / "changelog.json").read_text(encoding="utf-8"))
notes = next((r for r in changelog if r["version"] == version), None)
if not notes or not notes.get("items"):
    fail(f"no notes for {version} in changelog.json; write them first")

# ------------------------------------------------------------ the IPA
built = ROOT / "build-out" / "hidara.ipa"
if run:
    fetched = ROOT / "build-out" / f"run-{run}"
    shutil.rmtree(fetched, ignore_errors=True)
    sh("gh", "run", "download", run, "-R", REPO, "-n", "hidara-ipa", "-D", f'"{fetched}"')
    found = list(fetched.rglob("*.ipa"))
    if not found:
        fail(f"run {run} has no IPA")
    built.parent.mkdir(exist_ok=True)
    shutil.copyfile(found[0], built)
if not built.exists():
    fail("no build-out/hidara.ipa; pass --run <CI run id> or download the hidara-ipa artifact")

with zipfile.ZipFile(built) as ipa:
    plists = [n for n in ipa.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
    if not plists:
        fail("not an IPA: no Payload/*.app/Info.plist")
    info = plistlib.loads(ipa.read(plists[0]))
if info.get("CFBundleIdentifier") != "com.nimaa.hidara":
    fail(f"IPA is {info.get('CFBundleIdentifier')}")
if info.get("CFBundleShortVersionString") != version or str(info.get("CFBundleVersion")) != build:
    fail(f"IPA is {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')}), "
         f"project.yml says {version} ({build}); build again")
min_os = info.get("MinimumOSVersion", "18.0")
print(f"PASS  hidara {version} ({build}), iOS {min_os} or newer")

# ------------------------------------------------------------ the feed
out = ROOT / "build-out" / "release"
out.mkdir(parents=True, exist_ok=True)
name = f"hidara-ios-{version}.ipa"
ipa_file = out / name
shutil.copyfile(built, ipa_file)
data = ipa_file.read_bytes()
feed = {
    "version": version,
    "build": int(build),
    "date": notes.get("date"),
    "ipa": name,
    "size": len(data),
    "sha256": hashlib.sha256(data).hexdigest(),
    "minOS": min_os,
    "beta": True,
    "page": PAGE,
    "notes": [{"title": i["title"], "text": i["text"]} for i in notes["items"]],
}
feed_file = out / "ios.json"
feed_file.write_text(json.dumps(feed, indent=2) + "\n", encoding="utf-8")
print(f"PASS  wrote {ipa_file.relative_to(ROOT)} ({len(data) / 1048576:.2f} MB)")
print(f"PASS  wrote {feed_file.relative_to(ROOT)}")

if not publish:
    print("\nNothing uploaded. Add --publish to put it on the website.")
    sys.exit(0)

# ------------------------------------------------------------ upload
if subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=ROOT,
                  capture_output=True, text=True).stdout.strip():
    fail("uncommitted changes; commit them so the repo matches this IPA")


def put(file, key, kind):
    sh("npx", "--no-install", WRANGLER, "r2", "object", "put", f"hidara-updates/{key}",
       "--file", f'"{file}"', "--content-type", kind, "--remote")


put(ipa_file, name, "application/octet-stream")
put(feed_file, "ios.json", "application/json")

# ------------------------------------------------------------ check
ok = True
with urllib.request.urlopen(urllib.request.Request(f"{SERVER}/ios.json", headers={"Cache-Control": "no-cache", **AGENT})) as r:
    shown = json.load(r).get("version")
print(f"{'PASS' if shown == version else 'FAIL'}  ios.json says {shown}")
ok &= shown == version


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


try:
    urllib.request.build_opener(NoRedirect).open(urllib.request.Request(f"{SERVER}/ios", headers=AGENT))
    where = None
except urllib.error.HTTPError as e:
    where = e.headers.get("location")
print(f"{'PASS' if where == f'{SERVER}/{name}' else 'FAIL'}  /ios leads to {where}")
ok &= where == f"{SERVER}/{name}"

with urllib.request.urlopen(urllib.request.Request(f"{SERVER}/{name}", method="HEAD", headers=AGENT)) as r:
    size = int(r.headers.get("content-length", 0))
print(f"{'PASS' if size == len(data) else 'FAIL'}  the server's IPA is {size} bytes (built: {len(data)})")
ok &= size == len(data)
sys.exit(0 if ok else 1)
