#!/usr/bin/env python3
"""Runs the app in an Android emulator and checks what the guardrails promise, from the outside.

  python3 -I security/device/test.py FOLDER     needs a booted emulator with the debug app and android/probe installed

Pictures and Android's log go to FOLDER. Needs the debug build, because only that lets adb look into the app's files.
"""

import html
import re
import subprocess
import sys
import time
from pathlib import Path

APP, PROBE, PIN = "app.backchatter", "app.probe", "2580"
OUT = Path(sys.argv[1])
MARK = "probe-7f3a91"  # travels in the test traffic, and must not turn up in Android's log or readable on disk
done, failed = [], []


def adb(*a: str, t: int = 60) -> str:
    r = subprocess.run(["adb", *a], capture_output=True, timeout=t)
    return (r.stdout + r.stderr).decode(errors="replace")


def sh(line: str, t: int = 60) -> str:
    return adb("shell", line, t=t)


def check(name: str, good: bool, more: str = "") -> None:
    (done if good else failed).append(name)
    print(("ok    " if good else "FAIL  ") + name + (f"\n      {more.strip()[:600]}" if more and not good else ""), flush=True)


def shot(name: str) -> bytes:
    b = subprocess.run(["adb", "exec-out", "screencap", "-p"], capture_output=True, timeout=60).stdout
    (OUT / f"{name}.png").write_bytes(b)
    return b


def screen() -> list[tuple[str, int, int]]:
    """Every text on the screen and where its middle is."""
    for _ in range(4):
        sh("rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml")
        x = sh("cat /sdcard/ui.xml")
        if "<hierarchy" in x:
            out = []
            for n in re.findall(r"<node [^>]*>", x):
                words = " ".join(filter(None, (html.unescape(v) for v in re.findall(r'(?:text|content-desc)="([^"]*)"', n))))
                b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', n)
                if words and b:
                    x1, y1, x2, y2 = map(int, b.groups())
                    out.append((words, (x1 + x2) // 2, (y1 + y2) // 2))
            return out
        time.sleep(1)
    return []


def words() -> str:
    return "\n".join(w for w, _, _ in screen())


def tap(what: str, tries: int = 8) -> bool:
    """Taps the first thing whose text is, starts with or holds this."""
    for _ in range(tries):
        s = screen()
        for fits in (lambda w: w == what, lambda w: w.startswith(what), lambda w: what in w):
            if hit := next(((x, y) for w, x, y in s if fits(w)), None):
                sh(f"input tap {hit[0]} {hit[1]}")
                time.sleep(1.5)
                return True
        time.sleep(1)
    return False


def pid(name: str = APP) -> str:
    return sh(f"pidof {name}").strip()


def crashes() -> str:
    log = adb("logcat", "-d", "-b", "crash,main", "-v", "brief", t=90)
    return "\n".join(x for x in log.splitlines() if re.search(r"FATAL EXCEPTION|Fatal signal|Process: app\.backchatter|ANR in app\.backchatter|E/flutter|Unhandled Exception", x))


def probe(url: str, n: int = 1, body: str | None = None) -> None:
    sh(f"am start -n {PROBE}/.ProbeActivity --es url '{url}' --ei n {n} --ei every 400 --es host {MARK}" + (f" --es body '{body}'" if body else ""))


def outside() -> None:
    """Another app tries the parts that are meant to be closed."""
    for part in ("StepActivity", "ScanActivity"):
        said = sh(f"am start -n {APP}/.{part}")
        check(f"Another app can't open {part}", "Permission Denial" in said or "SecurityException" in said, said)
    for part in ("CaptureService", "GuardService", "ShellService", "SendJob", "NoticeLog"):
        said = sh(f"am start-foreground-service -n {APP}/.{part}")
        check(f"Another app can't start {part}", "Error" in said or "Permission Denial" in said or "SecurityException" in said, said)
    for intent in ("--es android.intent.extra.TEXT ''", "--ei android.intent.extra.TEXT 5", "--es android.intent.extra.TEXT '" + "A" * 9000 + "'",
                   "--es android.intent.extra.TEXT 'https://a%00b@[::1]:99999/..%2f'", "--es other x"):
        sh(f"am start -a android.intent.action.SEND -t text/plain -n {APP}/.ShareActivity {intent}")
        time.sleep(1.2)
    check("Odd shared texts don't stop the app", bool(pid()), crashes())


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    adb("logcat", "-c")
    sh("settings put global window_animation_scale 0; settings put global transition_animation_scale 0")
    sh(f"appops set {APP} ACTIVATE_VPN allow; appops set {APP} GET_USAGE_STATS allow; dumpsys deviceidle whitelist +{APP}")
    sh(f"pm grant {APP} android.permission.POST_NOTIFICATIONS")

    sh(f"am start -W -n {APP}/.MainActivity", t=120)
    time.sleep(12)
    shot("1-welcome")
    w = words()
    check("The first screen shows", "See what your apps say" in w, w)
    check("Nothing watches before the owner turns it on", "tun" not in sh("ip addr"))
    check("Watching can be turned on", tap("Allow") and wait(lambda: "tun" in sh("ip addr")), words())
    shot("2-allowed")
    tap("Start")

    for _ in range(2):
        probe("https://example.com/", 6, f'{{"mail":"{MARK}@example.com"}}')
        time.sleep(7)
    probe("http://example.com/plain", 3)
    time.sleep(5)
    seen = adb("logcat", "-d", "-s", "Probe:W")
    check("Other apps stay online while it watches", "200 " in seen or "405 " in seen, seen)

    sh(f"am start -n {APP}/.MainActivity")
    time.sleep(3)
    for tab in ("Home", "Apps", "Traffic", "Tools"):
        check(f"{tab} opens", tap(tab) and bool(pid()), words())
        time.sleep(1.5)
        shot(f"3-{tab.lower()}")
        if tab == "Traffic":
            w = words()
            check("The test traffic is on the Traffic screen", "example.com" in w, w)
    check("No crash so far", not crashes(), crashes())

    # What is on disk. The debug build lets adb look.
    head = sh(f"run-as {APP} sh -c 'head -c 15 databases/backchatter.db | od -c | head -1'")
    check("The database is encrypted", bool(head.strip()) and "S   Q   L" not in head and "No such" not in head, head)
    found = sh(f"run-as {APP} sh -c 'grep -rlE \"{MARK}|example.com\" . 2>/dev/null'")
    check("No traffic is readable on disk", not [x for x in found.splitlines() if x.startswith("./") and "packets/" not in x], found)
    log = "\n".join(x for x in adb("logcat", "-d", "-v", "brief", t=90).splitlines() if "Probe" not in x and "ActivityTaskManager" not in x and "ActivityManager" not in x and "adbd" not in x)
    check("No traffic in Android's log", MARK not in log, "\n".join(x for x in log.splitlines() if MARK in x))

    uid = re.search(r"userId=(\d+)", sh(f"dumpsys package {APP}"))[1]
    def listening() -> list[str]:
        rows = [x.split() for x in sh("cat /proc/net/tcp /proc/net/tcp6").splitlines()]
        return [r[1] for r in rows if len(r) > 7 and r[3] == "0A" and r[7] == uid]
    local = ("0100007F", "0000000000000000FFFF00000100007F", "00000000000000000000000001000000")
    check("No port is open to the network", not [a for a in listening() if a.split(":")[0] not in local], " ".join(listening()))

    outside()

    # The lock.
    sh(f"am force-stop {APP}")
    sh(f"locksettings set-pin {PIN}")
    sh(f"am start -W -n {APP}/.MainActivity")
    time.sleep(8)
    w = words()
    check("With a screen lock, it asks before it shows anything", "example.com" not in w and ("locked" in w or "PIN" in w or "Open Backchatter" in w), w)
    shot("4-locked")
    flags = sh("dumpsys window windows")
    mine = flags[flags.find(f"{APP}/{APP}.MainActivity"):][:3000]
    check("Its screen can't be captured", "SECURE" in mine, mine)
    sh(f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("The phone's PIN opens it", "Home" in w and "locked" not in w, w)
    sh("input keyevent 26; sleep 2; input keyevent 26; wm dismiss-keyguard; sleep 1; " + f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("It locks with the screen", "locked" in w or "PIN" in w or "Open Backchatter" in w, w)
    sh(f"input text {PIN}; input keyevent 66")
    time.sleep(3)
    sh(f"locksettings clear --old {PIN}")
    check("Watching goes on after the app was stopped and opened again", "tun" in sh("ip addr"))

    # Random taps, always the same ones, so that a crash can be repeated.
    sh(f"monkey -p {APP} -s 7 --pct-syskeys 0 --pct-appswitch 0 --pct-majornav 0 --throttle 60 --kill-process-after-error -v 4000", t=420)
    check("4,000 random taps don't crash it", not crashes(), crashes())
    (OUT / "log.txt").write_text(adb("logcat", "-d", t=90))
    print(f"\n{len(done)} ok, {len(failed)} failed")
    return bool(failed)


def wait(good, s: int = 15) -> bool:
    end = time.time() + s
    while time.time() < end:
        if good():
            return True
        time.sleep(1)
    return False


if __name__ == "__main__":
    sys.exit(main())
