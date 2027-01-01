"""Exports of a collection: a PDF for people, a ZIP with the evidence, SARIF for other tools."""

import hashlib
import io
import json
import re
import zipfile
from datetime import UTC, datetime

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

from . import config, crypto
from .paper import EDGE, WIDE, Paper

LEVEL = {"stop": "error", "leak": "warning", "wait": "note", "ok": "none"}
WORD = {"stop": "Problem", "leak": "Personal data or tracker", "wait": "Check this", "ok": "Fine"}


def make(form: str, c: dict, records: list[dict]) -> tuple[bytes, str, str]:
    name = re.sub(r"[^\w-]+", "-", c["name"]).strip("-")[:60] or "collection"
    if form == "sarif":
        return sarif(c), "application/sarif+json", f"{name}.sarif"
    if form == "pdf":
        return pdf(c, records), "application/pdf", f"{name}.pdf"
    return bundle(c, records), "application/zip", f"{name}.zip"


def sarif(c: dict) -> bytes:
    rules, results = {}, []
    for f in c["findings"]:
        rule = re.sub(r"[^a-z0-9]+", "-", f["title"].lower()).strip("-")[:60] or "finding"
        rules[rule] = {"id": rule, "shortDescription": {"text": f["title"]}, "helpUri": "https://mas.owasp.org/MASVS/",
                       "properties": {"area": f["area"]}}
        results.append({
            "ruleId": rule, "level": LEVEL[f["severity"]], "message": {"text": f["detail"] or f["title"]},
            "locations": [{"logicalLocations": [{"fullyQualifiedName": f["target"] or f["app"] or "unknown"}]}],
            "suppressions": [{"kind": "external", "justification": "Accepted"}] if f["state"] == "accepted" else [],
            "properties": {"state": f["state"], "foundBy": f["by"], "model": f["model"], "evidence": [str(e) for e in f["evidence"]]}})
    return json.dumps({"$schema": "https://json.schemastore.org/sarif-2.1.0.json", "version": "2.1.0", "runs": [
        {"tool": {"driver": {"name": "Backchatter", "informationUri": "https://github.com/morpheuslord/backchatter",
                             "rules": list(rules.values())}}, "results": results}]}, indent=2).encode()


def har(records: list[dict]) -> bytes:
    """Only requests whose contents were unlocked have bodies. The others keep their address, status and sizes."""
    entries = []
    for r in (r for r in records if r["kind"] == "http"):
        b, x = r["body"], r["contents"] or {}
        q, s = x.get("req") or {}, x.get("res") or {}
        heads = lambda h: [{"name": k, "value": str(v)} for k, v in h.items()] if isinstance(h, dict) else (h or [])  # noqa: E731
        entries.append({
            "startedDateTime": r["at"].isoformat(), "time": b.get("ms") or 0,
            "request": {"method": b["method"], "url": f"https://{b['host']}{b.get('path') or '/'}", "httpVersion": "HTTP/1.1",
                        "headers": heads(q.get("headers")), "queryString": [], "cookies": [], "headersSize": -1, "bodySize": b.get("out") or -1,
                        **({"postData": {"mimeType": "", "text": str(q["body"])}} if q.get("body") else {})},
            "response": {"status": int(b.get("status") or 0), "statusText": "", "httpVersion": "HTTP/1.1", "headers": heads(s.get("headers")),
                         "cookies": [], "content": {"size": b.get("in") or 0, "mimeType": str(b.get("type") or ""), "text": str(s.get("body") or "")},
                         "redirectURL": "", "headersSize": -1, "bodySize": b.get("in") or -1},
            "cache": {}, "timings": {"send": 0, "wait": b.get("ms") or 0, "receive": 0}, "comment": str(r["id"])})
    return json.dumps({"log": {"version": "1.2", "creator": {"name": "Backchatter", "version": "1"}, "entries": entries}}, indent=2).encode()


def bundle(c: dict, records: list[dict]) -> bytes:
    files: dict[str, bytes] = {"findings.sarif": sarif(c), "report.pdf": pdf(c, records)}
    for r in records:
        files[f"records/{r['id']}.json"] = json.dumps(
            {k: r[k] for k in ("id", "device", "kind", "at", "app", "host", "body", "contents", "title", "note")}, default=str, indent=2).encode()
        for f in r["files"]:
            files[f"files/{f['sha']}"] = (config.FILES / f["sha"][:2] / f["sha"]).read_bytes()
    if any(r["kind"] == "http" for r in records):
        files["requests.har"] = har(records)
    listing = "".join(f"{hashlib.sha256(d).hexdigest()}  {n}\n" for n, d in sorted(files.items())).encode()
    key = ed25519.Ed25519PrivateKey.from_private_bytes(crypto._key_file("export.key"))
    files["SHA256SUMS"] = listing
    files["SHA256SUMS.sig"] = key.sign(listing)
    files["signing-key.pem"] = key.public_key().public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo)
    files["README.txt"] = (b"Check the list against the files:  sha256sum -c SHA256SUMS\n"
                           b"Check the signature:  openssl pkeyutl -verify -pubin -inkey signing-key.pem -rawin -in SHA256SUMS -sigfile SHA256SUMS.sig\n")
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for n, d in files.items():
            z.writestr(n, d)
    return out.getvalue()


def pdf(c: dict, records: list[dict]) -> bytes:
    page = Paper(c["name"])
    dim = {"size": 9, "leading": 12, "grey": True}
    h2 = {"size": 13, "leading": 17, "bold": True, "before": 14}
    h3 = {"bold": True, "before": 9}
    when = lambda t: t.astimezone(UTC).strftime("%-d %b %Y %H:%M:%S UTC")  # noqa: E731
    page.text(c["name"], size=20, leading=25, bold=True)
    page.text(f"Backchatter report, {when(datetime.now(UTC))}", **dim)
    if c["why"]:
        page.text(c["why"], before=6)
    if c["scope"]:
        page.text("Scope", **h2)
        for k, v in c["scope"].items():
            page.row((k, EDGE, 105), (v, EDGE + 113, WIDE - 2 * EDGE - 113), before=4)
    page.text(f"Findings ({len(c['findings'])})", **h2)
    if not c["findings"]:
        page.text("None recorded.", before=4)
    for f in c["findings"]:
        page.text(f["title"], **h3)
        page.text(", ".join(x for x in (WORD[f["severity"]], f["state"], f["area"], f["app"]) if x), **dim)
        for line in (f["detail"], *(f"{k}: {v}" for k, v in f["facts"].items()), f["next"] and f"Next: {f['next']}"):
            if line:
                page.text(line)
        if f["by"] == "ai":
            page.text(f"Suggested by {f['model']}, kept by the owner.", **dim)
        if f["evidence"]:
            page.text("Evidence: " + ", ".join(str(e) for e in f["evidence"]), **dim)
    page.text(f"Evidence ({len(records)} records)", **h2)
    for r in records:
        changed = r["was"] and r["was"] != r["sha"]
        page.text(r["title"], **h3)
        page.text(f"{r['kind']}, {when(r['at'])}, {r['device']}", **dim)
        if r["note"]:
            page.text(r["note"])
        page.text(f"SHA-256 {r['sha']}" + (" (CHANGED since it was added)" if changed else ""), **dim)
    return page.done()
