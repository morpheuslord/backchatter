#!/usr/bin/env python3
"""Checks the app against the guardrails in the spec that a program can check.

  python3 -I security/guardrails.py                     the source
  python3 -I security/guardrails.py --manifest FILE     a merged manifest, which also shows what libraries added
"""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
A = "{http://schemas.android.com/apk/res/android}"
MAIN = ROOT / "android/app/src/main"

# "Considered and left out", "Why ADB is ruled out" and "Tampered update" in the spec.
NEVER = {
    "BIND_ACCESSIBILITY_SERVICE": "accessibility access", "SYSTEM_ALERT_WINDOW": "drawing over other apps",
    "BIND_INPUT_METHOD": "a custom keyboard", "BIND_AUTOFILL_SERVICE": "autofill", "BIND_CREDENTIAL_PROVIDER_SERVICE": "autofill",
    "RECEIVE_SMS": "text messages", "READ_SMS": "text messages", "SEND_SMS": "text messages", "BROADCAST_SMS": "the default SMS app",
    "WRITE_SECURE_SETTINGS": "ADB-level settings", "READ_LOGS": "other apps' logs", "MANAGE_EXTERNAL_STORAGE": "all files",
    # REQUEST_INSTALL_PACKAGES stood here until the owner asked for test copies (1.0.0-test4). Android still asks before each install.
    "INSTALL_PACKAGES": "installing packages without asking",
    "moe.shizuku": "Shizuku", "rikka.shizuku": "Shizuku",
}
DOMAINS = {"root", "file", "database", "sharedpref", "external", "device_root", "device_file", "device_database", "device_sharedpref"}

# Open to other apps on purpose: name, and the only thing it may take.
OPEN = {"ShareActivity": ("android.intent.action.SEND", "text/plain")}


def only_takes(e, action: str, kind: str) -> bool:
    f = e.findall("intent-filter")
    return len(f) == 1 and [a.get(A + "name") for a in f[0].findall("action")] == [action] \
        and [d.attrib for d in f[0].findall("data")] == [{A + "mimeType": kind}]


def manifest(path: Path) -> list[str]:
    tree = ET.parse(path).getroot()
    app = tree.find("application")
    out = []
    asked = {e.get(A + "name", "") for e in tree if e.tag.startswith("uses-permission")}
    held = {e.get(A + "permission", "") for e in app.iter() if e.get(A + "permission")}
    for p in sorted(asked | held):
        for bad, what in NEVER.items():
            if p.rsplit(".", 1)[-1] == bad or p.startswith(bad):
                out.append(f"{p}: the spec leaves out {what}")
    for name, want, why in (("allowBackup", "false", "the record must stay out of backups"),
                            ("usesCleartextTraffic", "false", "unencrypted connections must be off")):
        if app.get(A + name) != want:
            out.append(f'android:{name} must be "{want}": {why}')
    for name in ("debuggable", "testOnly"):
        if app.get(A + name) == "true":
            out.append(f"android:{name} must not be set in a release")
    for e in app:
        if e.tag not in ("activity", "activity-alias", "service", "receiver", "provider"):
            continue
        name, filters = e.get(A + "name"), e.findall("intent-filter")
        if filters and e.get(A + "exported") is None:
            out.append(f"{name}: say android:exported, because it has an intent filter")
        launcher = any(c.get(A + "name") == "android.intent.category.LAUNCHER" for f in filters for c in f.findall("category"))
        if e.get(A + "exported") == "true" and not launcher and not e.get(A + "permission") and e.get(A + "enabled") != "false" \
                and not ((o := OPEN.get(name.rsplit(".", 1)[-1])) and only_takes(e, *o)):
            out.append(f"{name}: any app on the phone can open it. Set exported to false, or require a permission")
        if e.tag == "provider" and e.get(A + "grantUriPermissions") == "true" and e.get(A + "exported") == "true":
            out.append(f"{name}: an open provider that grants access to files")
    return out


def source() -> list[str]:
    m = MAIN / "AndroidManifest.xml"
    out = manifest(m)
    app = ET.parse(m).getroot().find("application")

    rules = app.get(A + "dataExtractionRules", "").removeprefix("@xml/")
    f = MAIN / f"res/xml/{rules}.xml"
    if not rules or not f.exists():
        out.append("android:dataExtractionRules is missing: Android may copy the record to a new phone")
    else:
        for part in ("cloud-backup", "device-transfer"):
            e = ET.parse(f).getroot().find(part)
            gone = set() if e is None else {x.get("domain") for x in e.findall("exclude")}
            # Android compares paths exactly and walks each domain by itself, so excluding "root" leaves the database in.
            if missing := sorted(DOMAINS - gone):
                out.append(f"{rules}.xml, {part}: also exclude {', '.join(missing)}")

    net = app.get(A + "networkSecurityConfig", "").removeprefix("@xml/")
    if net:
        text = (MAIN / f"res/xml/{net}.xml").read_text()
        if 'cleartextTrafficPermitted="true"' in text or re.search(r'src="user"', text):
            out.append(f"{net}.xml: our own connections must not accept user certificates or go unencrypted")

    code = {p: p.read_text() for p in (MAIN / "kotlin").rglob("*.kt")}
    if any(re.search(r"\b(NfcAdapter|UsbManager)\b", t) for t in code.values()):
        if not any(e.get(A + "isolatedProcess") == "true" for e in app.iter("service")):
            out.append("NFC or USB is used, but no service has android:isolatedProcess: untrusted data must be decoded there")
    return out


def main() -> int:
    found = manifest(Path(sys.argv[2])) if sys.argv[1:2] == ["--manifest"] else source()
    for x in found:
        print(f"- {x}")
    print(f"{len(found)} guardrails broken" if found else "The guardrails that can be checked by a program hold")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main())
