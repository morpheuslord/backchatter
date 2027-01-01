"""Lists what CodeQL found and fails if there is anything. CodeQL's own step passes whatever it finds."""
import json
import pathlib
import sys

found = 0
files = sorted(pathlib.Path(sys.argv[1]).rglob("*.sarif"))
for f in files:
    for run in json.loads(f.read_text())["runs"]:
        rules = {r["id"]: r for t in [run["tool"]["driver"], *run["tool"].get("extensions", [])] for r in t.get("rules", [])}
        for r in run["results"]:
            at = r["locations"][0]["physicalLocation"]
            level = rules.get(r["ruleId"], {}).get("properties", {}).get("security-severity", "-")
            line = at.get("region", {}).get("startLine", 1)
            print(f"{at['artifactLocation']['uri']}:{line}: {r['ruleId']} (severity {level}) {r['message']['text'].splitlines()[0][:200]}")
            found += 1
if not files:
    sys.exit("CodeQL wrote no results")
print(f"{found} found")
sys.exit(1 if found else 0)
