#!/usr/bin/env python3
"""Runs the app in an Android emulator and checks what the guardrails promise, from the outside.

  python3 -I security/device/test.py FOLDER [tour] [soak]   needs a booted emulator with the debug app and android/probe installed
  python3 -I security/device/test.py FOLDER release         the release build, freshly installed
  python3 -I security/device/test.py FOLDER over APK        then another release build with the same number and key over it

Runs on a machine of your own, never on GitHub. Emulator 35.6, 36.3 or 36.4 with `-gpu swiftshader_indirect`: with Android 12,
37.3 and those up to 35.3 draw a closed window once more after its picture is gone ("Failed to find ColorBuffer").

Pictures and Android's log go to FOLDER. With "tour" it also opens every page and runs the tools, which takes long. Needs the debug build, because only that lets adb look into the app's files.
"""

import base64
import html
import re
import subprocess
import sys
import time
from pathlib import Path

APP, PROBE, PIN = "app.backchatter", "app.probe", "2580"
OUT = Path(sys.argv[1])
SITE = "example.com"
MARK = "probe-7f3a91"  # travels in the test traffic, and must not turn up in Android's log or readable on disk
done, failed, taps = [], [], []
boxes = {}  # from the middle of a text to its edges: left, top, right, bottom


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


def other(seen: list[tuple[str, int, int]]) -> tuple[int, int] | None:
    """Where to tap to close Android's message that another app hangs or stopped. The same message about Backchatter stays, and fails the test."""
    who = next((m[1] for w, _, _ in seen if (m := re.fullmatch(r"(.+?) (?:isn.t responding|keeps stopping|has stopped)", w))), None)
    if not who or who in ("Backchatter", "Probe"):
        return None
    at = next(((x, y) for w, x, y in seen if w == "Close app"), None)
    if at:
        print(f"      Not the app's: {who} hung or stopped, and its message was closed", flush=True)
    return at


def screen() -> list[tuple[str, int, int]]:
    """Every text on the screen and where its middle is."""
    for _ in range(4):
        sh("rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml")
        x = sh("cat /sdcard/ui.xml")
        if "<hierarchy" in x:
            out = []
            for n in re.findall(r"<node [^>]*>", x):
                words = " ".join(filter(None, (html.unescape(v) for v in re.findall(r'(?:text|content-desc)="([^"]*)"', n))))
                if 'class="android.widget.EditText"' in n:
                    words = (words + " [field]").strip()  # older Android doesn't tell a field's hint
                b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', n)
                if words and b:
                    x1, y1, x2, y2 = map(int, b.groups())
                    spot = ((x1 + x2) // 2, (y1 + y2) // 2)
                    boxes[spot] = (x1, y1, x2, y2)
                    out.append((words, *spot))
            if at := other(out):
                sh(f"input tap {at[0]} {at[1]}")
                time.sleep(2)
                continue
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
                taps.append(f"{what} at {hit}")
                time.sleep(1.5)
                return True
        time.sleep(1)
    return False


def press(what: str, worked, s: int = 3) -> bool:
    """Taps a button until it worked. Android may be told one text for a whole row, with the button somewhere in it, so
    this tries the middle first and then places along the row, from the bottom up."""
    for _ in range(4):
        spot = next(((x, y) for w, x, y in screen() if what in w.split("\n")), None)
        if spot:
            x1, y1, x2, y2 = boxes[spot]
            ys = [spot[1]] + [y for y in range(y2 - 50, y1, -55) if abs(y - spot[1]) > 20]
            for y in ys[:12]:
                for x in dict.fromkeys((spot[0], min(x1 + 90, spot[0]), min(x1 + 210, spot[0]), max(x2 - 90, spot[0]))):
                    sh(f"input tap {x} {y}")
                    taps.append(f"{what} at {(x, y)}")
                    if wait(worked, s):
                        return True
            return False
        time.sleep(1)
    return False


def pid(name: str = APP) -> str:
    return sh(f"pidof {name}").strip()


def ours(log: str) -> str:
    """The lines of a log that tell of a fault in the app. Crashes of Android's own apps are left out, but one without a name counts."""
    lines = log.splitlines()
    out = []
    for i, x in enumerate(lines):
        # The emulator's graphics driver reports "EGL Error: Success", which isn't the app's.
        if "EGL Error: Success" in x or "ImpellerValidationBreak" in x:
            continue
        if "FATAL EXCEPTION" in x:
            tag = x.split(":", 1)[0]  # level, name and process number, the same on every line of one crash
            block = [y for y in lines[i:i + 60] if y.startswith(tag + ":")][:12]
            who = re.search(r"Process: ([\w.:]+)", "\n".join(block))
            if who and who[1].split(":")[0] != APP:
                print(f"      Not the app's: {who[1]} crashed. " + " | ".join(y.split(": ", 1)[-1] for y in block[2:4])[:200])
                continue
            out += block
        elif "Fatal signal" in x and (who := re.search(r"pid \d+ \((.+?)\)", x)) and "chatter" not in who[1]:
            # Android keeps the last 15 letters of a program's name, so the app's own programs all hold "chatter".
            print(f"      Not the app's: the program {who[1]} crashed")
        elif re.search(r"Fatal signal|ANR in app\.backchatter(?![.\w])|E/flutter|Unhandled Exception", x):
            out.append(x)
    return "\n".join(out)


def crashes() -> str:
    return ours(adb("logcat", "-d", "-b", "crash,main,system", "-v", "brief", t=90))


def watching() -> bool:
    """The app's own tunnel. Emulators also have a tunl0 that is always there."""
    return bool(re.search(r"\btun\d+:", sh("ip addr")))


def why() -> None:
    """What Android and the app said about the tunnel, and the last lines about the app."""
    print("      taps: " + "; ".join(taps[-6:]))
    uid = re.search(rf"package:{re.escape(APP)} uid:(\d+)", sh("cmd package list packages -U"))
    print(f"      uid {uid and uid[1]}, pid {pid()}")
    mine = adb("logcat", "-d", "-v", "time", "--pid", pid() or "1", t=90).splitlines()
    print("      " + "\n      ".join(x[:260] for x in mine[-40:]), flush=True)
    events = adb("logcat", "-d", "-b", "events", "-v", "time", t=90).splitlines()
    print("      " + "\n      ".join(x[:260] for x in events if APP in x and "service" in x.lower())[-3000:], flush=True)
    for f in sorted(OUT.glob("2-*.png")) + sorted(OUT.glob("4-lab*.png")):
        print(f"PICTURE {f.name} {base64.b64encode(f.read_bytes()).decode()}", flush=True)


def say(line: str) -> None:
    sh("input text '" + line.replace(" ", "%s") + "'")


def probe(url: str, n: int = 1, body: str | None = None) -> None:
    """Traffic from another app. The flags open a new one each time, because Android only brings the old one back for the same order."""
    sh(f"am start -f 0x18000000 -n {PROBE}/.ProbeActivity --es url '{url}' --ei n {n} --ei every 400 --es host {MARK}" + (f" --es body '{body}'" if body else ""))


def threads() -> None:
    """Where the app's threads stand right now, or stood in the last files that Android wrote."""
    adb("root")
    time.sleep(4)
    print(sh("""cd /data/anr && for f in $(ls -t | head -3); do echo "== $f"; grep -m1 '^Cmd line' $f; grep -E -A32 '^"(main|1.ui|pool-[0-9]+-thread-[0-9]+)"' $f | cut -c1-170 | head -260; done"""), flush=True)


def frozen() -> None:
    """If Android called the app frozen: why, and where its main thread stood."""
    log = adb("logcat", "-d", "-v", "brief", t=90)
    if "ANR in " + APP in log:
        print("\n".join(x[:240] for x in re.findall(r"(?:ANR in app|Reason:|Load:).*", log)[:6]))
        threads()


# The emulator's own apps that go online by themselves and would bury the test's traffic. They come back at the end.
CHATTY = ("com.google.android.apps.messaging", "com.google.android.googlequicksearchbox", "com.google.android.youtube", "com.google.android.apps.youtube.music",
          "com.google.android.apps.maps", "com.google.android.apps.photos", "com.google.android.gm", "com.google.android.calendar", "com.android.chrome")


def online() -> bool:
    """A name resolves and a connection opens. GitHub's machines let no ping out."""
    return sh(f"echo | nc -w 4 {SITE} 80 > /dev/null 2>&1; echo $?").strip() == "0"


def ready() -> bool:
    """A clean start: the emulator itself is online, no lock or window is left from before, and its own apps are quiet."""
    there = sh("pm list packages -e").split()
    for a in CHATTY:
        if "package:" + a in there:
            sh(f"pm disable-user --user 0 {a}")
    sh(f"am force-stop {PROBE}; am force-stop {APP}; locksettings clear --old {PIN}; input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard; input keyevent KEYCODE_HOME")
    adb("logcat", "-G", "4M")
    adb("logcat", "-c")
    good = wait(online, 120)
    check("The emulator is online before the test starts", good, sh(f"echo | nc -w 4 {SITE} 80; ip addr | grep inet; dumpsys connectivity | grep -m6 -o 'NetworkAgentInfo.\\{{0,300\\}}'"))
    return good


def tidy() -> None:
    """Puts back what the test changed, whether it passed or not. Faults were read before this."""
    sh(f"am task lock stop; am force-stop {PROBE}; am force-stop {APP}; locksettings clear --old {PIN}; rm -f /sdcard/ui.xml; input keyevent KEYCODE_HOME")
    off = sh("pm list packages -d").split()
    for a in CHATTY:
        if "package:" + a in off:
            sh(f"pm enable {a}")


def listed() -> bool:
    """Whether the open Traffic page holds the test app's connections. It shows every app, newest first, so this searches, as an owner would."""
    field = next(((x, y) for w, x, y in screen() if "[field]" in w), (540, 700))
    sh(f"input tap {field[0]} {field[1]}")
    time.sleep(1)
    say("Probe")
    return wait(lambda: bool(re.search(rf"{re.escape(SITE)}\nProbe", words())), 20)


def again() -> None:
    """Closes the app with all its windows and opens it, so that the next part starts from the first page."""
    sh(f"am force-stop {APP}")
    sh(f"am start -W -n {APP}/.MainActivity", t=120)
    time.sleep(7)


def away_and_back() -> None:
    """Leaves the app and returns to it, again and again, and taps at once. It must come back with a window that takes the tap."""
    adb("logcat", "-c")
    slow = []
    for i in range(15):
        sh("input keyevent KEYCODE_HOME")
        time.sleep(1)
        sh(f"am start -n {APP}/.MainActivity; input tap 540 1200")
        if not wait(lambda: f" {APP}/" in sh("dumpsys window | grep mCurrentFocus"), 5):
            slow.append(f"{i}: " + sh("dumpsys window | grep mCurrentFocus").strip())
    check("It comes back to the front 15 times", not slow and not crashes(), "\n".join(slow) + crashes())
    frozen()


def random_taps(seed: int) -> None:
    """Random taps, the same ones for a seed, so that a fault can be repeated. Android's own lock-in keeps the taps in the
    app: a tap on the home button would otherwise spend the rest of them on other apps."""
    again()
    home([])
    adb("logcat", "-c")
    task = re.search(rf"ActivityRecord\{{\S+ u0 {re.escape(APP)}/\.MainActivity t(\d+)", sh("dumpsys activity activities"))
    sh(f"am task lock {task[1]}" if task else "true")
    try:
        said = sh(f"monkey -p {APP} -s {seed} --pct-syskeys 0 --pct-appswitch 0 --pct-majornav 0 --throttle 60 --kill-process-after-error -v -v 4000", t=420)
        bad = crashes()
        check(f"4,000 random taps don't crash it, set {seed}", bool(task) and not bad and "Events injected: 4000" in said, bad or said[-500:])
        if bad:
            print("      the last taps: " + "\n      ".join(said.splitlines()[-30:])[:3000])
            print("      in front: " + sh("dumpsys window | grep -E 'mCurrentFocus|mFocusedApp'; dumpsys activity activities | grep -m3 ResumedActivity"))
            log = adb("logcat", "-d", "-v", "time", t=90).splitlines()
            print("      windows: " + "\n      ".join(x[:240] for x in log if re.search(r"ActivityTaskManager|no window has focus|ANR in|E/flutter|Fatal signal|FATAL", x))[-5000:], flush=True)
            frozen()
    finally:
        sh("am task lock stop")


def outside() -> None:
    """Another app tries the parts that are meant to be closed."""
    for part in ("StepActivity", "ScanActivity"):
        said = sh(f"am start -n {APP}/.{part}")
        check(f"Another app can't open {part}", "Permission Denial" in said or "SecurityException" in said, said)
    for part in ("CaptureService", "GuardService", "ShellService", "SendJob"):
        said = sh(f"am start-foreground-service -n {APP}/.{part}")
        check(f"Another app can't start {part}", "Error" in said or "Permission Denial" in said or "SecurityException" in said, said)
    for intent in ("--es android.intent.extra.TEXT ''", "--ei android.intent.extra.TEXT 5", "--es android.intent.extra.TEXT '" + "A" * 9000 + "'",
                   "--es android.intent.extra.TEXT 'https://a%00b@[::1]:99999/..%2f'", "--es other x"):
        sh(f"am start -a android.intent.action.SEND -t text/plain -n {APP}/.ShareActivity {intent}")
        time.sleep(1.2)
    check("Odd shared texts don't stop the app", bool(pid()), crashes())


def open_lab() -> None:
    press("Open the Lab", lambda: "The Lab is locked" not in words(), 5)
    time.sleep(2)
    shot("4-lab-asks")
    print("      The Lab asks: " + words()[:200].replace("\n", " | "), flush=True)
    say(PIN)
    sh("input keyevent 66")
    time.sleep(4)


def shell() -> None:
    """The Lab's command line: what it reaches, and whether Stop ends what it started."""
    tap("Tools")
    for _ in range(8):
        if "Shell" in words():
            break
        sh("input swipe 540 1700 540 700 300")
        time.sleep(1)
    check("The Shell asks for the lock first", tap("Shell") and "The Lab is locked" in words(), words())
    open_lab()
    s = screen()
    run = next(((x, y) for w, x, y in s if w == "Run"), None)
    field = next(((x, y) for w, x, y in s if "[field]" in w), None)
    check("The PIN opens the Shell", bool(run and field), "\n".join(w for w, _, _ in s))
    if not run or not field:
        why()
        return

    def type_in(line: str) -> None:
        sh(f"input tap {field[0]} {field[1]}")
        time.sleep(1)
        say(line)
        sh("input keyevent 66")
        time.sleep(3)

    type_in("id")
    w = words()
    uid = re.search(r"uid=(\d+)", w)
    check("Its commands run as a user without rights", bool(uid) and int(uid[1]) % 100000 >= 90000, w)
    type_in(f"ls /data/data/{APP}")
    w = words()
    check("It can't list the app's own files", "Permission denied" in w or "No such file" in w, w)
    sh(f"input tap {field[0]} {field[1]}")
    time.sleep(1)
    places = {run[1], *(y for w, _, y in screen() if w == "Run")}  # with the keyboard open, and closed
    say("sleep 100")
    sh("input keyevent 66")
    time.sleep(3)
    ran = "sleep 100" in sh("ps -A -o ARGS")
    # A turning circle keeps uiautomator from reading the screen, so this taps by place: Stop takes the place of Run.
    for y in places:
        sh(f"input tap {run[0]} {y}")
        time.sleep(1.5)
    check("Stop ends a running command", ran and "sleep 100" not in sh("ps -A -o ARGS"), f"ran: {ran}\n" + words())


TOOLS = ("Wi-Fi", "Bluetooth", "Cell towers", "Satellites", "Home network", "Honeypot", "Links and QR", "Console", "Phone checkup",
         "Device proof", "Calls and SIM", "Notifications", "Planted files", "Package", "Quarantine", "NFC", "Aux board", "USB-C", "Shell")


def find(what: str) -> bool:
    """Scrolls down to a text that is or starts with this, and taps it."""
    for _ in range(9):
        if any(w == what or w.startswith((what + "\n", what + " ", what + ".")) for w, _, y in screen() if y < 2050):
            return tap(what, 1)
        sh("input swipe 540 1700 540 1000 400")
        time.sleep(1)
    return False


def unlocked() -> None:
    """Starts the app with its own lock turned off, because a locked app can't be photographed."""
    sh(f"am force-stop {APP}")
    sh(f"""run-as {APP} sed -i 's#</map>#<string name="lock">off</string></map>#' shared_prefs/app.xml""")
    sh(f"am start -W -n {APP}/.MainActivity")
    time.sleep(8)


def home(tabs: list) -> None:
    """Goes back until the tabs are there again."""
    for _ in range(6):
        if "mCurrentFocus" in (now := sh("dumpsys window | grep mCurrentFocus")) and APP not in now:
            sh(f"am start -n {APP}/.MainActivity")
            time.sleep(2)
        w = screen()
        if sum(1 for t, _, y in w if y > 2100 and t.startswith(("Home", "Apps", "Traffic", "Tools"))) >= 4:
            return
        sh("input keyevent 4")
        time.sleep(1)


def soak(minutes: int = 20) -> None:
    """Long use: it records, scans and watches a busy app while the tabs are changed. A tab that no longer changes the picture is a freeze."""
    unlocked()
    bar = {w: (x, y) for w, x, y in screen() if y > 2100}
    tabs = [next((at for w, at in bar.items() if w.startswith(t)), None) for t in ("Home", "Apps", "Traffic", "Tools")]
    check("The tabs are there for the long run", None not in tabs, str(bar))
    if None in tabs:
        return
    for tool in ("Wi-Fi", "Cell towers", "Satellites"):
        sh(f"input tap {tabs[3][0]} {tabs[3][1]}; input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100")
        time.sleep(1)
        going = find(tool) and (tap("Start", 2) or tap("Run", 1))
        print(f"      {tool}: {'started' if going else 'not started: ' + words()[:200]}", flush=True)
        sh("input keyevent 4")
        time.sleep(1)
    sh(f"input tap {tabs[0][0]} {tabs[0][1]}")
    time.sleep(2)
    going = find("Record") and tap("New capture", 3) and tap("Start recording", 3)
    time.sleep(4)
    going = going and "Watching connections" not in (note := sh("dumpsys notification --noredact | grep -m3 -i 'android.title.*ecording'")) and "ecording" in note
    print(f"      recording: {bool(going)}", flush=True)
    shot("6-recording")
    end, stuck, round_ = time.time() + minutes * 60, 0, 0
    while time.time() < end and pid() and stuck < 3:
        probe("https://example.com/", 40)
        # Most of the time is spent on the live recording, as an owner would.
        time.sleep(25)
        home(tabs)
        seen = []
        for x, y in tabs:
            sh(f"input tap {x} {y}")
            time.sleep(2)
            # Without the status bar, whose clock would hide a freeze.
            seen.append(subprocess.run(["adb", "exec-out", "screencap"], capture_output=True, timeout=60).stdout[1080 * 4 * 140:])
        stuck = stuck + 1 if len(set(seen)) < 2 else 0
        round_ += 1
        if round_ % 5 == 0:
            print(f"      round {round_}: {len(set(seen))} of 4 tabs differ, " + sh(f"dumpsys meminfo {APP} | grep -m1 'TOTAL PSS'").strip()[:60], flush=True)
        sh(f"input tap {tabs[0][0]} {tabs[0][1]}")
        find("Record")
    shot("6-end")
    check(f"It still answers after {minutes} minutes of use", bool(pid()) and stuck < 3, crashes())
    check("No crash or freeze in long use", not crashes(), crashes())
    sh(f"am start -n {APP}/.MainActivity")
    adb("root")
    time.sleep(4)
    sh(f"kill -3 {pid()}")
    time.sleep(6)
    threads()


def tour() -> None:
    """Opens every page."""
    unlocked()
    missing = []

    def page(name: str, *path: str, run: bool = False) -> None:
        if not all(find(p) for p in path):
            missing.append(name)
            print(f"      no way to {name}: " + words()[:300].replace("\n", " | "), flush=True)
            return
        time.sleep(2)
        if "The Lab is locked" in words():
            open_lab()
        slug = re.sub(r"[^a-z0-9]+", "-", name.lower())
        shot(f"5-{slug}")
        if run and any(w.startswith(("Run", "Start", "Check")) and w != "Running" for w, _, _ in screen()):
            tap("Run", 1) or tap("Start", 1) or tap("Check", 1)
            time.sleep(9)
            shot(f"5-{slug}-run")
            tap("Stop", 1)
        if not pid():
            check(f"{name} doesn't stop the app", False, crashes())
            sh(f"am start -W -n {APP}/.MainActivity")
            time.sleep(6)

    for tab in ("Connections", "Requests", "Held", "Endpoints", "Personal"):
        tap("Traffic", 2) if tab == "Connections" else None
        page(f"Traffic {tab}", tab)
    tap("Home", 2)
    page("Interception", "Interception")
    sh("input keyevent 4")
    for tool in TOOLS:
        tap("Tools", 2)
        sh("input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100")
        time.sleep(1)
        page(tool, tool, run=tool not in ("Package", "Quarantine", "Calls and SIM", "NFC", "Aux board", "USB-C", "Shell"))
        sh("input keyevent 4")
        time.sleep(1)
    tap("Tools", 2)
    sh("input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100")
    page("Settings", "Settings")
    page("Your server", "Your server")
    check("Every page opens", not missing, ", ".join(missing))
    check("No crash on any page", not crashes(), crashes())
    sh(f"am force-stop {APP}")
    sh(f"am start -W -n {APP}/.MainActivity")
    time.sleep(6)


def release() -> int:
    """The build that people get, where unused code is taken out: does it open, watch, and open again?"""
    OUT.mkdir(parents=True, exist_ok=True)
    if not ready():
        return 1
    sh(f"appops set {APP} ACTIVATE_VPN allow; appops set {APP} GET_USAGE_STATS allow; pm grant {APP} android.permission.POST_NOTIFICATIONS")
    sh(f"am start -W -n {APP}/.MainActivity", t=120)
    time.sleep(8)
    shot("0-release")
    w = words()
    check("The release build opens", "See which apps use the internet" in w, w + crashes())
    press("Turn on", watching)
    check("The release build watches", watching(), words())
    tap("Start", 2) or tap("Skip all", 2)
    for t in ("Apps", "Traffic", "Tools", "Home"):
        check(f"The release build opens {t}", tap(t) and bool(pid()), words())
    for tool in ("Wi-Fi", "Cell towers", "Satellites"):
        tap("Tools", 2)
        sh("input swipe 540 700 540 2000 100; input swipe 540 700 540 2000 100")
        check(f"The release build scans {tool}", find(tool) and tap("Start", 3) and bool(pid()), words())
        time.sleep(6)
        shot(f"0-release-{tool.split()[0].lower()}")
        sh("input keyevent 4")
        time.sleep(1)
    sh(f"am force-stop {APP}")
    sh(f"am start -W -n {APP}/.MainActivity", t=120)
    time.sleep(6)
    check("The release build opens again", bool(pid()) and "Home" in words(), words())
    check("The release build doesn't crash", not crashes(), crashes())
    return bool(failed)


def over(apk: str) -> int:
    """An APK with the same number and key but another name goes over the installed one, and everything stays."""
    def about() -> dict:
        return dict(re.findall(r"(versionCode|versionName|firstInstallTime)=(\S+)", sh(f"dumpsys package {APP}")))

    again()
    check("The installed build watches", wait(watching, 30), words())
    probe(f"https://{SITE}/", 4)
    time.sleep(8)
    again()
    tap("Traffic")
    check("The installed build has traffic recorded", listed(), words())
    old, said = about(), adb("install", "-r", apk, t=180)
    new = about()
    print(f"      before: {old}\n      after:  {new}", flush=True)
    check("A build with the same number installs over it", "Success" in said and old["versionName"] != new["versionName"] and old["versionCode"] == new["versionCode"], said)
    again()
    w = words()
    check("It opens without a new setup", "Home" in w and "See which apps use the internet" not in w, w)
    check("It goes on watching", wait(watching, 30), words())
    sh(f"am force-stop {PROBE}")
    tap("Traffic")
    check("The traffic from before is still there", listed(), words())
    check("The build that went over the old one doesn't crash", not crashes(), crashes())
    return bool(failed)


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    if not ready():
        return 1
    sh("settings put global window_animation_scale 0; settings put global transition_animation_scale 0")
    sh(f"appops set {APP} ACTIVATE_VPN allow; appops set {APP} GET_USAGE_STATS allow; dumpsys deviceidle whitelist +{APP}")
    sh(f"pm grant {APP} android.permission.POST_NOTIFICATIONS")

    sh(f"am start -W -n {APP}/.MainActivity", t=120)
    time.sleep(12)
    shot("1-welcome")
    w = words()
    check("The first screen shows", "See which apps use the internet" in w, w)
    check("Nothing watches before the owner turns it on", not watching())
    # The lock has to cover the setup page too. Afterwards the PIN is gone again and setup goes on.
    sh(f"locksettings set-pin {PIN}")
    asks = lambda w: "locked" in w or "PIN" in w or "Open Backchatter" in w
    sh("input keyevent 26; sleep 2; input keyevent 26; wm dismiss-keyguard; sleep 1; " + f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("It locks with the screen during setup", asks(w), w)
    sh(f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("The PIN brings setup back", "See which apps use the internet" in w and not asks(w), w)
    sh(f"locksettings clear --old {PIN}")
    # Usage access and background use are granted above, so this is the step that is open.
    press("Turn on", lambda: watching() or any(w == "OK" for w, _, _ in screen()))
    if not watching():
        tap("OK", 2)  # Android's own question about the VPN slot
    good = wait(watching)
    check("Watching can be turned on", good, words())
    if not good:
        shot("2-not-on")
        why()
    shot("2-allowed")
    tap("Start", 3) or tap("Skip all", 2)

    if not good:
        press("Turn on", watching)
        check("Watching can be turned on from the home screen", wait(watching), words())
        why()
    for _ in range(2):
        probe("https://example.com/", 6, f'{{"mail":"{MARK}@example.com"}}')
        time.sleep(7)
    probe("http://example.com/plain", 3)
    time.sleep(5)
    seen = adb("logcat", "-d", "-s", "Probe:W")
    check("Other apps stay online while it watches", len(re.findall(r" 200 |FileNotFoundException", seen)) >= 12, f"{len(seen.splitlines())} lines\n{seen[-500:]}")  # FileNotFound: the server answered, with a refusal

    # The phone moves between networks while it watches, as it does on the way out of the house.
    def reach(what: str) -> None:
        sh(f"am force-stop {PROBE}")
        before = len(adb("logcat", "-d", "-s", "Probe:W").splitlines())
        probe(f"https://{SITE}/", 4)
        new = lambda: "\n".join(adb("logcat", "-d", "-s", "Probe:W").splitlines()[before:])
        check(what, wait(lambda: len(re.findall(r" 200 ", new())) >= 2, 40), new()[-500:])

    sh("svc wifi disable")
    try:
        wait(lambda: "state DOWN" in (w := sh("ip addr show wlan0")) or "does not exist" in w or "inet " not in w, 20)
        reach("Other apps stay online when Wi-Fi goes off")
    finally:
        sh("svc wifi enable")
    wait(lambda: "inet " in sh("ip addr show wlan0"), 40)
    time.sleep(5)
    reach("Other apps stay online when Wi-Fi is back")

    sh(f"am start -n {APP}/.MainActivity")
    time.sleep(3)
    for tab in ("Home", "Apps", "Traffic", "Tools"):
        check(f"{tab} opens", tap(tab) and bool(pid()), words())
        time.sleep(1.5)
        shot(f"3-{tab.lower()}")
        if tab == "Traffic":
            check("The test traffic is on the Traffic screen", listed(), words())
            shot("3-traffic-found")
            again()
    check("No crash so far", not crashes(), crashes())

    # What is on disk. The debug build lets adb look.
    head = sh(f"run-as {APP} sh -c 'head -c 15 databases/backchatter.db | od -c | head -1'")
    check("The database is encrypted", bool(head.strip()) and "S   Q   L" not in head and "No such" not in head, head)
    found = sh(f"run-as {APP} sh -c 'grep -rlE \"{MARK}|{SITE}\" . 2>/dev/null'")
    check("No traffic is readable on disk", not [x for x in found.splitlines() if x.startswith("./") and "packets/" not in x and "/flutter_assets/" not in x], found)
    log = "\n".join(x for x in adb("logcat", "-d", "-v", "brief", t=90).splitlines() if "Probe" not in x and "ActivityTaskManager" not in x and "ActivityManager" not in x and "adbd" not in x)
    check("No traffic in Android's log", MARK not in log, "\n".join(x for x in log.splitlines() if MARK in x))

    uid = re.search(rf"package:{re.escape(APP)} uid:(\d+)", sh("cmd package list packages -U"))[1]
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
    check("With a screen lock, it asks before it shows anything", SITE not in w and ("locked" in w or "PIN" in w or "Open Backchatter" in w), w)
    shot("4-locked")
    flags = sh("dumpsys window windows")
    mine = flags[flags.find(f"{APP}/{APP}.MainActivity"):][:3000]
    check("Its screen can't be captured", "SECURE" in mine, mine)
    sh(f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("The phone's PIN opens it", "Home" in w and "locked" not in w, w)
    shell()
    sh("input keyevent 26; sleep 2; input keyevent 26; wm dismiss-keyguard; sleep 1; " + f"input text {PIN}; input keyevent 66")
    time.sleep(4)
    w = words()
    check("It locks with the screen", "locked" in w or "PIN" in w or "Open Backchatter" in w, w)
    sh(f"input text {PIN}; input keyevent 66")
    time.sleep(3)
    if "tour" in sys.argv[2:]:
        tour()
    if "soak" in sys.argv[2:]:
        soak()
    sh(f"locksettings clear --old {PIN}")
    check("Watching goes on after the app was stopped and opened again", wait(watching))

    away_and_back()
    for seed in (7, 8, 9):
        random_taps(seed)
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
    part = (sys.argv[2:] or [""])[0]
    try:
        sys.exit(release() if part == "release" else over(sys.argv[3]) if part == "over" else main())
    finally:
        tidy()
