"""Exports of a collection: a PDF for people, a ZIP with the evidence, SARIF for other tools."""

import hashlib
import io
import json
import re
import zipfile
from datetime import UTC, datetime
from xml.sax.saxutils import escape

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

from . import config, crypto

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
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle
    from reportlab.lib.units import mm
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table

    base = ParagraphStyle("p", fontName="Helvetica", fontSize=10, leading=14, wordWrap="CJK")
    dim = ParagraphStyle("d", parent=base, textColor="#555555", fontSize=9, leading=12)
    h1 = ParagraphStyle("h1", parent=base, fontName="Helvetica-Bold", fontSize=20, leading=25)
    h2 = ParagraphStyle("h2", parent=base, fontName="Helvetica-Bold", fontSize=13, leading=17, spaceBefore=14, spaceAfter=4)
    h3 = ParagraphStyle("h3", parent=base, fontName="Helvetica-Bold", spaceBefore=9)
    P = lambda t, s=base: Paragraph(escape(str(t)).encode("latin1", "replace").decode("latin1").replace("\n", "<br/>"), s)  # noqa: E731
    when = lambda t: t.astimezone(UTC).strftime("%-d %b %Y %H:%M:%S UTC")  # noqa: E731
    s = [P(c["name"], h1), P(f"Backchatter report, {when(datetime.now(UTC))}", dim), Spacer(1, 6)]
    if c["why"]:
        s.append(P(c["why"]))
    if c["scope"]:
        s += [P("Scope", h2), Table([[P(k, dim), P(v)] for k, v in c["scope"].items()], colWidths=[40 * mm, 130 * mm], hAlign="LEFT")]
    s.append(P(f"Findings ({len(c['findings'])})", h2))
    if not c["findings"]:
        s.append(P("None recorded."))
    for f in c["findings"]:
        s += [P(f["title"], h3), P(", ".join(x for x in (WORD[f["severity"]], f["state"], f["area"], f["app"]) if x), dim)]
        s += [P(f["detail"])] if f["detail"] else []
        s += [P(f"{k}: {v}") for k, v in f["facts"].items()]
        s += [P(f"Next: {f['next']}")] if f["next"] else []
        if f["by"] == "ai":
            s.append(P(f"Suggested by {f['model']}, kept by the owner.", dim))
        if f["evidence"]:
            s.append(P("Evidence: " + ", ".join(str(e) for e in f["evidence"]), dim))
    s.append(P(f"Evidence ({len(records)} records)", h2))
    for r in records:
        changed = r["was"] and r["was"] != r["sha"]
        s += [P(r["title"], h3), P(f"{r['kind']}, {when(r['at'])}, {r['device']}", dim)]
        s += [P(r["note"])] if r["note"] else []
        s.append(P(f"SHA-256 {r['sha']}" + (" (CHANGED since it was added)" if changed else ""), dim))
    out = io.BytesIO()
    SimpleDocTemplate(out, pagesize=A4, title=c["name"], author="Backchatter", leftMargin=20 * mm, rightMargin=20 * mm).build(s)
    return out.getvalue()
