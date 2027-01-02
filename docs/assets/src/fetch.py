"""Gets what the flasher page needs and the repository doesn't hold. Run before mkdocs: python3 -I docs/assets/src/fetch.py

Two libraries from npm, pinned by checksum, and the board's firmware from the newest release that has it. The site needs its
own copy of the firmware, because browsers may not read release files from another site.
"""

import base64
import hashlib
import io
import json
import os
import re
import struct
import sys
import tarfile
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
LIBRARIES = {
    "esptool.js": ("https://registry.npmjs.org/esptool-js/-/esptool-js-0.8.1.tgz", "package/bundle.js", "pr+CruYIBWisdrM+BkmG7RY67Torfp3dXzjUvmFdbg1Wga5n8KkH062JoFf/YOO/Gx4MRPHYyG5uejMXwSunrQ=="),
    "web-serial-polyfill.js": ("https://registry.npmjs.org/web-serial-polyfill/-/web-serial-polyfill-1.0.15.tgz", "package/dist/serial.js", "usZN7kGRkEWr8DzRWxW+og55L1fHo4hNIwxCSCfWKpM+i0L+2AwzupMvkDFxnJNqUFOhLaD3PlgAOJxUOUrAoA=="),
}
NAME = re.compile(r"backchatter-board-(\d[\w.-]*)-(rev1|rev3)\.bin")


# Knows https only, so an odd address in a release can't make it read a local file.
WEB = urllib.request.OpenerDirector()
for part in ("ProxyHandler", "HTTPSHandler", "HTTPRedirectHandler", "HTTPErrorProcessor", "HTTPDefaultErrorHandler"):
    WEB.add_handler(getattr(urllib.request, part)())


def get(url, **headers):
    with WEB.open(urllib.request.Request(url, headers=headers), timeout=60) as r:
        return r.read()


def libraries():
    to = HERE / "vendor"
    to.mkdir(exist_ok=True)
    for name, (url, member, want) in LIBRARIES.items():
        package = get(url)
        if base64.b64encode(hashlib.sha512(package).digest()).decode() != want:
            sys.exit(f"{url} isn't the file we checked")
        with tarfile.open(fileobj=io.BytesIO(package)) as tar:
            (to / name).write_bytes(tar.extractfile(member).read())
            licence = tar.extractfile("package/LICENSE").read()
        (to / f"{name}.LICENSE.txt").write_bytes(licence)


def revisions(data):
    found = [struct.unpack_from("<HH", data, at + 15) for at in (0x2000, 0x10000)]
    return max(f[0] for f in found), min(f[1] for f in found)


def firmware(repo):
    token = os.environ.get("GITHUB_TOKEN")
    auth = {"Authorization": f"Bearer {token}"} if token else {}
    for release in json.loads(get(f"https://api.github.com/repos/{repo}/releases?per_page=30", **auth)):
        assets = {a["name"]: a["browser_download_url"] for a in release["assets"]}
        names = sorted(n for n in assets if NAME.fullmatch(n))
        if release["draft"] or release["prerelease"] or not names:
            continue
        version = NAME.fullmatch(names[0])[1]
        sums = dict(reversed(line.split()) for line in get(assets[f"backchatter-board-{version}-SHA256SUMS"]).decode().splitlines())
        to, files = HERE / "firmware", []
        to.mkdir(exist_ok=True)
        for name in names:
            data = get(assets[name])
            sha = hashlib.sha256(data).hexdigest()
            if sums.get(name) != sha:
                sys.exit(f"{name} doesn't match its checksum")
            (to / name).write_bytes(data)
            low, high = revisions(data)
            files.append({"name": name, "size": len(data), "sha256": sha, "min": low, "max": high})
        (to / "files.json").write_text(json.dumps({"version": version, "files": files}))
        return print(f"Board firmware {version}: {', '.join(names)}")
    print("No release has files for the board yet")


libraries()
firmware(os.environ.get("GITHUB_REPOSITORY", "morpheuslord/backchatter"))
