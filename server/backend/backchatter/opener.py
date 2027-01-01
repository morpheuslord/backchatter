"""Opens and reads one stored connection in a process of its own. A hostile site chooses those bytes, so the process gets a
time and a memory limit, can't open a file, make a connection or start a program, and is killed when it runs over.

What it needs comes through a pipe, the secrets too. Nothing of it stands in arguments, the environment, a file or a log.
"""

import asyncio
import contextlib
import json
import logging
import os
import sys
import time
from collections import OrderedDict

from . import plain, tls

log = logging.getLogger("opener")
PLACES = 2  # processes at once in each service
SECONDS = 10
MEMORY = 1024 * 1024 * 1024
ANSWER = 64 * 1024 * 1024
GIVEN_UP = {"state": "heavy", "why": "Too much work to open this connection."}
places = asyncio.Semaphore(PLACES)


# What pages asked for lately. In memory only, and only while its packets and secrets are stored: both are in the name.
KEPT, FOR = 32 * 1024 * 1024, 300
_kept: OrderedDict[tuple, tuple[float, bytes]] = OrderedDict()


def known(ident: tuple) -> dict | None:
    now = time.monotonic()
    for k in [k for k, (at, _) in _kept.items() if now - at > FOR]:
        del _kept[k]
    return json.loads(_kept[ident][1]) if ident in _kept else None


def keep(ident: tuple, answer: dict) -> None:
    _kept[ident] = time.monotonic(), json.dumps(answer).encode()
    while sum(len(x) for _, x in _kept.values()) > KEPT:
        _kept.popitem(last=False)


async def run(packets: bytes, secrets: dict[str, bytes] | None, view: dict | None, command: tuple[str, ...] = ("-m", "backchatter.opener")) -> dict:
    """State and reason, and with `view` what a page shows. The state alone if there was no time for the rest."""
    ask = json.dumps({"secrets": secrets and {k: v.hex() for k, v in secrets.items()}, "view": view}).encode() + b"\n"
    p = await asyncio.create_subprocess_exec(
        sys.executable, *command, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        env={"PATH": "/usr/bin:/bin", "PYTHONPATH": os.pathsep.join(sys.path)})
    out = bytearray()

    async def give() -> None:
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):  # it ended early. What it said tells why
            p.stdin.write(ask)
            p.stdin.write(packets)
            await p.stdin.drain()
            p.stdin.close()

    giving = asyncio.create_task(give())
    try:
        with contextlib.suppress(TimeoutError):
            async with asyncio.timeout(SECONDS):
                while len(out) < ANSWER and (part := await p.stdout.read(1 << 16)):
                    out += part
    finally:  # also when whoever asked went away
        giving.cancel()
        with contextlib.suppress(ProcessLookupError):
            p.kill()
        await p.wait()
    try:
        lines = [json.loads(x) for x in out.split(b"\n")[:-1]]  # one that is cut short has no end
    except ValueError:
        lines = []
    if lines and "error" in lines[-1]:
        log.warning("A connection could not be read: %s", str(lines[-1]["error"])[:60])
        return lines[0] | {"note": "What it said could not be read"} if len(lines) > 1 else {"state": "misfit", "why": "This connection could not be read."}
    if not lines:
        return GIVEN_UP
    return lines[0] | (lines[1] if len(lines) > 1 else {"note": plain.ENOUGH} if view else {})


# Inside the process ---------------------------------------------------------------------------


def parts(side: tls.Side) -> list[tls.Part]:
    """An unencrypted stream in the shape of an opened one."""
    out, end = [], 0
    for p in side.pieces():
        for i, at in enumerate(p.at):
            stop = p.at[i + 1] if i + 1 < len(p.at) else len(p.data)
            out.append(tls.Part(p.us[i], bytes(p.data[at:stop]), 0 if i else max(0, p.start - end)))
        end = p.start + len(p.data)
    return out


def head(x: dict | None) -> dict | None:
    return x and {"size": len(x["body"]), "type": plain.get(x["headers"], "content-type")[:200], "cut": x["cut"]}


def full(x: dict | None) -> dict | None:
    return x and {"headers": [[k[:1000], v[:16_000]] for k, v in x["headers"][:500]], "missing": x["cut"], "body": plain.show(x["body"], plain.get(x["headers"], "content-encoding"))}


def line(x: dict, i: int) -> dict:
    return {"at": x["at"], "method": x["method"] and x["method"][:40], "url": x["url"] and x["url"][:4000], "status": x["status"], "i": i}


def page(o: tls.Opened, skip: int, one: int | None) -> dict:
    r = plain.read(o.up, o.down)
    if one is not None:
        x = r["requests"][one] if one < len(r["requests"]) else None
        return {"found": x and line(x, one) | {"req": full(x["req"]), "res": full(x["res"])}}
    return {"protocol": r["protocol"], "note": r["note"],
            "requests": [line(x, skip + i) | {"req": head(x["req"]), "res": head(x["res"])} for i, x in enumerate(r["requests"][skip:skip + 50])],
            "turns": [{"at": x["at"], "out": x["out"], "lost": x["lost"], **plain.show(bytes(x["data"]))} for x in r["turns"][skip:skip + 50]],
            "more": max(len(r["requests"]), len(r["turns"])) > skip + 50}


def seal() -> None:
    import resource

    for what, most in ((resource.RLIMIT_CORE, 0), (resource.RLIMIT_CPU, SECONDS), (resource.RLIMIT_AS, MEMORY), (resource.RLIMIT_NOFILE, 0)):
        resource.setrlimit(what, (most, most))


def say(x: dict) -> None:
    sys.stdout.write(json.dumps(x) + "\n")
    sys.stdout.flush()


def main() -> None:
    seal()
    ask = json.loads(sys.stdin.buffer.readline())
    packets = tls.unpack(sys.stdin.buffer.read())
    if ask["secrets"]:
        o = tls.decrypt(packets, {k: bytes.fromhex(v) for k, v in ask["secrets"].items()})
        say({"state": o.state, "why": o.why, "version": o.version, "cipher": o.cipher})
    else:
        o, t = tls.Opened("other"), tls.talk(packets)
        if t:
            o.up, o.down = parts(t.up), parts(t.down)
        say({"state": o.state, "why": o.why})
    if ask["view"]:
        say(page(o, **ask["view"]))


if __name__ == "__main__":
    try:
        main()
    except MemoryError:
        sys.exit(1)  # too much work, which the one who asked sees from the missing answer
    except Exception as e:  # its name only: the text could hold what was being read
        say({"error": type(e).__name__})
