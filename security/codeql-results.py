"""Lists what CodeQL found, and fails on anything that isn't in codeql-accepted.txt. CodeQL's own step always passes.

Left out: tests, the end-to-end and emulator runs, and android/probe, which never ship.
"""
import collections
import json
import pathlib
import sys

NOT_SHIPPED = ("security/device/", "server/e2e/", "android/probe/")
accepted = collections.Counter()
for line in (pathlib.Path(__file__).parent / "codeql-accepted.txt").read_text().splitlines():
    if line and not line.startswith("#"):
        rule, path, count = line.split()[:3]
        accepted[rule, path] = int(count)

found = 0
files = sorted(pathlib.Path(sys.argv[1]).rglob("*.sarif"))
for f in files:
    for run in json.loads(f.read_text())["runs"]:
        rules = {r["id"]: r for t in [run["tool"]["driver"], *run["tool"].get("extensions", [])] for r in t.get("rules", [])}
        for r in run["results"]:
            at = r["locations"][0]["physicalLocation"]
            path = at["artifactLocation"]["uri"]
            if path.startswith(NOT_SHIPPED) or "/tests/" in path:
                continue
            accepted[r["ruleId"], path] -= 1
            known = accepted[r["ruleId"], path] >= 0
            level = rules.get(r["ruleId"], {}).get("properties", {}).get("security-severity", "-")
            line = at.get("region", {}).get("startLine", 1)
            print(f"{'accepted' if known else 'NEW'} {path}:{line}: {r['ruleId']} (severity {level}) {r['message']['text'].splitlines()[0][:200]}")
            found += not known
if not files:
    sys.exit("CodeQL wrote no results")
print(f"{found} new")
sys.exit(1 if found else 0)
