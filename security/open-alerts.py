"""Lists every alert that is open on GitHub, and fails on any that codeql-accepted.txt doesn't explain.

  gh api ... | python3 -I security/open-alerts.py     reads the answer of /code-scanning/alerts?state=open
"""
import json
import pathlib
import sys

why = {}
for line in (pathlib.Path(__file__).parent / "codeql-accepted.txt").read_text().splitlines():
    if line and not line.startswith("#"):
        rule, path, _, reason = line.split(maxsplit=3)
        why[rule, path] = reason

new = 0
alerts = json.load(sys.stdin)
for a in alerts:
    at = a["most_recent_instance"]["location"]
    reason = why.get((a["rule"]["id"], at["path"]))
    new += not reason
    print(f"::{'warning' if reason else 'error'}::#{a['number']} {at['path']}:{at['start_line']}: {a['rule']['description']}. " + (f"Waits to be dismissed: {reason}" if reason else "Not looked at yet"))
print(f"{len(alerts)} open, {new} of them not explained")
sys.exit(1 if new else 0)
