"""What is removed from records, on arrival and every night.

The phone cleans first. This is the second check, so a bug on the phone doesn't put a password in the archive.
"""

import hmac
import re

from . import crypto, db

SECRET_HEADERS = {
    "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token", "x-csrf-token",
    "x-xsrf-token", "x-access-token", "x-amz-security-token",
}
SECRET_NAMES = re.compile(
    r"(?i)^(?:.*[_\-.])?(pass(?:word|wd|phrase|code)?|secret|token|access_?token|refresh_?token|id_?token|"
    r"auth|api_?key|session_?(?:id|key|token)|sid|csrf|otp|pin|cvv|cvc|signature|sig)$"
)
JWT = re.compile(r"(?<![\w-])eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]*")
BEARER = re.compile(r"(?i)\b(bearer|basic)\s+[\w\-.~+/]{8,}=*")
PAIR = re.compile(
    r"(?i)([?&;\s\"']|^)((?:[\w\-.]*[_\-.])?(?:password|passwd|secret|token|api_?key|session_?id|otp|cvv))"
    r"(\"?\s*[=:]\s*\"?)([^\s&;\"',}]{3,})"
)
EMAIL = re.compile(r"(?<![\w.+-])[\w.+-]{1,64}(?:@|%40)[\w-]+(?:\.[\w-]+)+")
PHONE = re.compile(r"(?<![\w.:/-])\+\d(?:[ \-().]?\d){7,14}(?![\w.-])")
CARD = re.compile(r"(?<![\w.-])\d(?:[ -]?\d){12,18}(?![\w.-])")
MAC = re.compile(r"(?i)\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b")

GONE = "[removed]"
RULES = {
    "secrets": ("Session tokens and passwords", False),
    "strangers": ("Other people's device addresses", False),
    "labels": ("Email addresses and phone numbers", True),
    "cards": ("Card numbers, except the last four digits", True),
    "round": ("Exact places older than 30 days, to about 100 m", True),
}
DEFAULT_RULES = {"secrets": True, "strangers": True, "labels": True, "cards": True, "round": False}

# Days each kind is kept. None means always.
KEEP_GROUPS = {
    "Network connections": (["flow"], None),
    "Decrypted requests": (["http"], 365),
    "App records": (["app", "app.change", "cert", "server"], None),
    "Towers": (["tower.seen", "tower.alert"], None),
    "Satellites": (["sat.seen", "sat.fix", "sat.alert"], None),
    "Wi-Fi networks": (["wifi.seen", "wifi.alert"], None),
    "NFC reads": (["nfc.read", "nfc.reader"], None),
    "Radio recordings": (["capture"], 730),
    "Capture sequences": (["session", "app.use"], 365),
    "Tool runs and timeline": (["tool.run", "event", "board.job"], 365),
    "Alerts": (["alert"], None),
}


def luhn(digits: str) -> bool:
    total = 0
    for i, ch in enumerate(reversed(digits)):
        n = int(ch)
        if i % 2:
            n = n * 2 - 9 if n > 4 else n * 2
        total += n
    return total % 10 == 0


class Cleaner:
    """Cleans strings. Collects addresses first, so that labels are looked up in one query."""

    def __init__(self, rules: dict[str, bool]):
        self.rules = DEFAULT_RULES | rules | {"secrets": True, "strangers": True}
        self.labels: dict[tuple[str, str], int] = {}
        self.wanted: set[tuple[str, str]] = set()
        self.count = 0

    @classmethod
    async def load(cls) -> "Cleaner":
        return cls(await db.setting("rules", {}))

    async def prepare(self, *values) -> None:
        """Give every address in these values a number."""
        if not self.rules["labels"]:
            return
        for v in values:
            self._find(v)
        todo = self.wanted - self.labels.keys()
        if not todo:
            return
        async with db.pool.connection() as c:
            await c.execute("SELECT pg_advisory_xact_lock(7266)")
            for kind, text in sorted(todo):
                # Keyed, so a copy of the database alone doesn't let anyone try out every phone number.
                h = hmac.digest(crypto.label_key(), f"{kind}:{text}".encode(), "sha256")
                r = await (await c.execute("SELECT n FROM labels WHERE kind=%s AND hash=%s", (kind, h))).fetchone()
                if not r:
                    r = await (
                        await c.execute(
                            "INSERT INTO labels SELECT %s,%s,coalesce(max(n),0)+1 FROM labels WHERE kind=%s RETURNING n",
                            (kind, h, kind),
                        )
                    ).fetchone()
                self.labels[(kind, text)] = r["n"]

    def _find(self, v) -> None:
        if isinstance(v, str):
            self.wanted.update(("email", self._email(m)) for m in EMAIL.findall(v))
            self.wanted.update(("phone", re.sub(r"\D", "", m)) for m in PHONE.findall(v))
        elif isinstance(v, dict):
            for x in v.values():
                self._find(x)
        elif isinstance(v, list):
            for x in v:
                self._find(x)

    @staticmethod
    def _email(text: str) -> str:
        return text.lower().replace("%40", "@")

    def _hit(self, text: str) -> str:
        self.count += 1
        return text

    def text(self, s: str) -> str:
        s = JWT.sub(lambda _: self._hit(GONE), s)
        s = BEARER.sub(lambda m: self._hit(f"{m[1]} {GONE}"), s)
        s = PAIR.sub(lambda m: m[0] if m[4].startswith("[") else self._hit(f"{m[1]}{m[2]}{m[3]}{GONE}"), s)
        if self.rules["cards"]:

            def card(m):
                d = re.sub(r"\D", "", m[0])
                return self._hit(f"[card {d[-4:]}]") if 13 <= len(d) <= 19 and luhn(d) else m[0]

            s = CARD.sub(card, s)
        if self.rules["labels"]:
            s = EMAIL.sub(lambda m: self._hit(f"[email {self.labels.get(('email', self._email(m[0])), '?')}]"), s)
            s = PHONE.sub(
                lambda m: self._hit(f"[phone {self.labels.get(('phone', re.sub(r'\D', '', m[0])), '?')}]"), s
            )
        return s

    def value(self, v, name: str = ""):
        """Clean anything JSON can hold. Names such as `password` lose their value whatever it is."""
        if isinstance(v, dict):
            # Headers are sometimes sent as {"name": ..., "value": ...}
            if set(v) >= {"name", "value"} and isinstance(v["name"], str) and self._secret(v["name"]):
                return {**v, "value": self._hit(GONE)}
            return {k: self.value(x, k) for k, x in v.items()}
        if isinstance(v, list):
            return [self.value(x, name) for x in v]
        if name and v not in (None, "", GONE) and not isinstance(v, bool) and self._secret(name):
            return self._hit(GONE)
        return self.text(v) if isinstance(v, str) else v

    @staticmethod
    def _secret(name: str) -> bool:
        return name.lower() in SECRET_HEADERS or bool(SECRET_NAMES.match(name))

    def macs(self, v):
        """Remove hardware addresses from records that may hold a stranger's."""
        if isinstance(v, str):
            return MAC.sub(lambda _: self._hit("[device]"), v)
        if isinstance(v, dict):
            return {k: self.macs(x) for k, x in v.items()}
        return [self.macs(x) for x in v] if isinstance(v, list) else v


async def periods() -> dict[str, int | None]:
    saved = await db.setting("keep", {})
    return {name: saved.get(name, days) for name, (_, days) in KEEP_GROUPS.items()}
