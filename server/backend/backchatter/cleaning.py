"""What is removed from records, on arrival and every night.

The phone cleans first. This is the second check, so a bug on the phone doesn't put a password in the archive.
"""

import hmac
import json
import re

from . import crypto, db

SECRET_HEADERS = {
    "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token", "x-csrf-token",
    "x-xsrf-token", "x-access-token", "x-amz-security-token",
}
# Names whose value is removed. They are compared as lower-case words joined by _, so upiPin, upi-pin and UPI_PIN are one name.
SECRET_NAMES = re.compile(
    # These mean a secret even when glued to other words, as in "useraccesstoken".
    r"(?:.*(?:password|passwd|passcode|pass_?phrase|secret|token|mnemonic|api_?key|private_?key|aadhaa?r|account_?(?:number|no|num)|"
    r"security_?(?:answer|code)|(?:seed|recovery|backup)_?(?:phrase|words?|codes?|key)|session_?(?:id|key)|(?:upi|login|txn|transaction|atm|card|user)_?pin)"
    # These only as a whole word, or the last one: "spin" and "japan" are not secrets.
    r"|(?:.*_)?(?:pwd|pass|auth|sid|csrf|xsrf|otp|t?otp|[mt]?pin|cvv2?|cvc2?|cvn|csc|sig|signature|seed|pan|ssn|iban|ifsc|acc(?:(?:oun)?t)?_?(?:no|num|nbr)|acct))"
    r"(?:_?(?:value|code|no|num|number|hash|enc|encrypted|confirm|confirmation|old|new|\d{1,2}))?"
)
WORDS = re.compile(r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])|[^A-Za-z0-9]+")
# Lists of fields: {"key": "mpin", "value": "1234"}. The first set names the field, the second holds what was typed.
LABEL_KEYS = ("name", "key", "id", "field", "type", "label", "param", "code")
VALUE_KEYS = ("value", "val", "data", "text", "content", "answer", "input")
# What sits under a secret name when the value is an object, as in {"otp": {"value": "1234"}}
INNER = {"value", "data", "code", "text", "number", "raw"}
JWT = re.compile(r"(?<![\w-])eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]*")
BEARER = re.compile(r"(?i)\b(bearer|basic)\s+[\w\-.~+/]{8,}=*")
# name=value, name: value and "name":"value", also with the quotes escaped, and when the text was cut off before the closing quote.
NAME = re.compile(r"(?<![\w\-.])([\w\-.]{1,64})(?:\[(\w{0,32})\]|%5B(\w{0,32})%5D)?(?:\\*[\"'])?\s{0,3}[=:]\s{0,3}")
VALUE = re.compile(r"(\\+[\"'])[^\"'\\]*|(\")(?:\\.|[^\"\\])*\"?|(')(?:\\.|[^'\\])*'?|[^\s&;\"',}<\\]{3,}")
# The same lists in text that isn't whole JSON, and in tags: name="mpin" value="1234"
LISTED = re.compile(
    r"(?i)((?<![\w\-.])(?:%s)\\*[\"']?\s{0,3}[=:]\s{0,3}\\*[\"']([^\"'\\]{1,64})\\*[\"'][\s,]{1,20}\\*[\"']?(?:%s)\\*[\"']?\s{0,3}[=:]\s{0,3})"
    r"(\\*[\"'][^\"'\\]*|[^\s&;,}<>]+)" % ("|".join(LABEL_KEYS), "|".join(VALUE_KEYS))
)
# The same for JSON inside a form: %22pin%22%3A%221234%22
ENCODED = re.compile(r"(?i)(%22([\w\-.]{1,64}?)%22(?:%20|\+)?%3A(?:%20|\+)?(?:%22)?)((?:(?!%22|%2C|%7D)[^&\s\[])+)")
TAG = re.compile(r"(<(?:\w{1,32}:)?([\w\-.]{1,64})(?:\s[^<>]{0,300})?>)([^<\[]+)")
# A form field in a multipart body: the value is on its own line.
FIELD = re.compile(r'(\bname="([^"\r\n]{1,64})"[^\r\n]{0,200}(?:\r?\n[^\r\n]{1,200}){0,3}\r?\n\r?\n)([^\r\n]+)')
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
    "Wi-Fi networks": (["wifi.seen", "wifi.link", "wifi.alert"], None),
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
        s = FIELD.sub(lambda m: self._hit(m[1] + GONE) if self._secret(m[2]) else m[0], s)
        s = ENCODED.sub(lambda m: self._hit(m[1] + GONE) if self._secret(m[2]) else m[0], s)
        s = LISTED.sub(
            lambda m: self._hit(m[1] + re.match(r"(?:\\*[\"'])?", m[3])[0] + GONE) if self._secret(m[2]) and GONE not in m[3] else m[0], s
        )
        s = TAG.sub(lambda m: self._hit(m[1] + GONE) if m[3].strip() and self._secret(m[2]) else m[0], s)
        s = self._pairs(s)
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

    def _pairs(self, s: str) -> str:
        """Look at the value only after a secret name, and go on right behind every other name: in https://a.b/?pin=1234 the first is https."""
        out, done = [], 0
        for m in NAME.finditer(s):
            if m.start() < done or not any(n and self._secret(n) for n in m.groups()):
                continue
            v = VALUE.match(s, m.end())
            quote = v and (v[1] or v[2] or v[3]) or ""
            inside = v and v[0][len(quote):]
            if not inside or inside == quote or inside.startswith("["):
                continue
            out += s[done:m.end()], self._hit(quote + GONE + (quote if len(quote) == 1 and inside.endswith(quote) else ""))
            done = v.end()
        return "".join(out) + s[done:]

    def _body(self, s: str) -> str:
        """A string that is itself JSON is cleaned as what it holds, and kept as it was if nothing had to go."""
        if s.lstrip()[:1] not in ("{", "["):
            return self.text(s)
        try:
            held = json.loads(s)
            before = self.count
            clean = self.value(held)
            return s if self.count == before else json.dumps(clean, ensure_ascii=False, separators=(",", ":"))
        except (ValueError, RecursionError):
            return self.text(s)

    def value(self, v, name: str = ""):
        """Clean anything JSON can hold. Names such as `password` lose their value whatever it is."""
        if isinstance(v, dict):
            low = {k.lower(): k for k in v}
            if any(isinstance(v[low[k]], str) and self._secret(v[low[k]]) for k in LABEL_KEYS if k in low):
                held = {low[k] for k in VALUE_KEYS if k in low}
                v = {k: self._hit(GONE) if k in held and x not in (None, "", GONE) else x for k, x in v.items()}
            under = name if name and self._secret(name) else ""
            return {k: self.value(x, under if under and k.lower() in INNER else k) for k, x in v.items()}
        if isinstance(v, list):
            return [self.value(x, name) for x in v]
        if name and v not in (None, "", GONE) and not isinstance(v, bool) and self._secret(name):
            return self._hit(GONE)
        if isinstance(v, int) and not isinstance(v, bool) and "card" in name.lower():
            clean = self.text(str(v))
            return clean if clean != str(v) else v
        return self._body(v) if isinstance(v, str) else v

    @staticmethod
    def _secret(name: str) -> bool:
        if len(name) > 200:
            return False
        return name.lower() in SECRET_HEADERS or bool(SECRET_NAMES.fullmatch(WORDS.sub("_", name).strip("_").lower()))

    def macs(self, v):
        """Remove hardware addresses from records that may hold a stranger's."""
        if isinstance(v, str):
            return MAC.sub(lambda _: self._hit("[device]"), v)
        if isinstance(v, dict):
            return {k: self.macs(x) for k, x in v.items()}
        return [self.macs(x) for x in v] if isinstance(v, list) else v


async def files_anywhere() -> bool:
    """Whether phones may send files through the tunnel. Yes, unless the owner turned it off."""
    return await db.setting("files_through_tunnel", True)


async def periods() -> dict[str, int | None]:
    saved = await db.setting("keep", {})
    return {name: saved.get(name, days) for name, (_, days) in KEEP_GROUPS.items()}
