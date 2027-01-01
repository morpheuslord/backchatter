"""Sign-in: passkeys, trusted browsers, approval on the phone, recovery codes, and unlocking contents."""

import hashlib
import hmac
import json
import random
import secrets
import time
import uuid
from datetime import UTC, datetime, timedelta

import jwt
import webauthn
from cryptography.exceptions import InvalidTag
from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel
from webauthn.helpers import structs as wa
from webauthn.helpers.exceptions import WebAuthnException

from . import config, crypto, db
from .net import address_of, at_home, limit, phone_address, route_of, same_address, visitor

router = APIRouter(prefix="/api/auth")
COOKIE = "__Host-bc" if config.SECURE else "bc"
LAN_COOKIE = "bc-lan"  # browsers refuse a __Host- cookie over plain HTTP
IDLE = timedelta(hours=1)
ROTATE = timedelta(minutes=10)
GRACE = timedelta(minutes=1)
PROVED = timedelta(minutes=5)
UNLOCKED = 15 * 60
VERIFIED = wa.UserVerificationRequirement.REQUIRED


def sha(text: str | bytes) -> bytes:
    return hashlib.sha256(text.encode() if isinstance(text, str) else text).digest()


# Checks that run on every request ----------------------------------------------

_jwks: jwt.PyJWKClient | None = None


def through_tunnel(request: Request) -> None:
    """Cloudflare Access signs every request it lets through. No signature, no entry."""
    global _jwks
    if not (config.CF_TEAM and config.CF_AUD):
        raise HTTPException(403, "Cloudflare Access is only half set up: it needs CF_ACCESS_TEAM and CF_ACCESS_AUD")
    token = request.headers.get("cf-access-jwt-assertion", "")
    url = f"https://{config.CF_TEAM}.cloudflareaccess.com"
    _jwks = _jwks or jwt.PyJWKClient(f"{url}/cdn-cgi/access/certs", cache_keys=True)
    try:
        jwt.decode(token, _jwks.get_signing_key_from_jwt(token).key, algorithms=["RS256"], audience=config.CF_AUD,
                   issuer=url)
    except jwt.PyJWTError as e:
        raise HTTPException(403, "Cloudflare Access did not sign this request") from e


def gate(request: Request) -> None:
    """Everything under /api passes here, signed in or not."""
    if route_of(request) == "tunnel" and (config.CF_TEAM or config.CF_AUD):
        through_tunnel(request)
    if route_of(request) == "plain":  # Caddy sends browsers on to HTTPS before they get here
        raise HTTPException(403, f"Open this with https and port {config.HTTPS_PORT}")
    origin = request.headers.get("origin", "")
    ours = same_address(origin, request) if route_of(request) == "lan" else origin == config.ORIGIN
    if request.method not in ("GET", "HEAD") and not ours:
        raise HTTPException(403, "This request came from another site")


def domain_only(request: Request) -> None:
    """Steps that hand out secrets or let someone new in. At the bare address the browser can't tell this server from another
    one that answers in its place, because people click its certificate warning away."""
    if route_of(request) == "lan":
        raise HTTPException(403, f"Do this at {config.ORIGIN}")


def cookie_name(request: Request) -> str:
    return LAN_COOKIE if route_of(request) == "lan" else COOKIE


def set_cookie(request: Request, response: Response, browser, secret: str, days: int | None) -> None:
    # Encrypted under a key that never leaves this server, so writing to the database alone can't make a session that works.
    value = crypto.b64(crypto.box(f"{browser}.{secret}".encode(), b"cookie"))
    response.set_cookie(cookie_name(request), value, httponly=True, secure=config.SECURE,
                        samesite="strict", path="/", max_age=days * 86400 if days else None)


async def browser_of(request: Request, response: Response | None = None) -> dict | None:
    """The signed-in browser behind this request, if any. Changes its secret every 10 minutes."""
    try:
        ident, _, secret = crypto.unbox(crypto.unb64(request.cookies.get(cookie_name(request), "")), b"cookie").decode().partition(".")
        uuid.UUID(ident)
    except (ValueError, InvalidTag):
        return None
    b = await db.row("SELECT b.*, p.name AS passkey_name FROM browsers b LEFT JOIN passkeys p ON p.id=b.passkey "
                     "WHERE b.id=%s AND b.ended IS NULL", ident)
    # A session from the plain address works only there, and only from the same device. It never opens the domain.
    if not b or b["lan"] != (visitor(request) if route_of(request) == "lan" else None):
        return None
    now = datetime.now(UTC)
    age = timedelta(days=b["trusted_days"]) if b["trusted_days"] else IDLE
    if now - b["seen"] > age:
        await db.run("UPDATE browsers SET ended=now() WHERE id=%s", b["id"])
        return None
    given, age = sha(secret), now - b["rotated"]
    if hmac.compare_digest(given, bytes(b["secret"])):
        due = age > ROTATE
        if not b["confirmed"]:
            await db.run("UPDATE browsers SET confirmed=now() WHERE id=%s AND secret=%s", b["id"], given)
    elif b["previous"] and hmac.compare_digest(given, bytes(b["previous"])):
        # Two requests may cross while the secret changes, and the answer with the new one can get lost on the way.
        if b["confirmed"] and now - b["confirmed"] > GRACE:
            await db.run("UPDATE browsers SET ended=now() WHERE id=%s", b["id"])
            await db.audit(b["name"], "Signed out: an old session was used again", address=address_of(request))
            return None
        due = not b["confirmed"] and age > GRACE
    else:
        return None
    if response is not None and due:
        new = secrets.token_urlsafe(32)
        if await db.run("UPDATE browsers SET previous=%s, secret=%s, rotated=now(), confirmed=NULL WHERE id=%s AND secret=%s",
                        given, sha(new), b["id"], bytes(b["secret"])):
            request.state.cookie = (b["id"], new, b["trusted_days"])  # the middleware puts it on whatever answer follows
    if now - b["seen"] > timedelta(seconds=30):
        await db.run("UPDATE browsers SET seen=now(), route=%s, address=%s WHERE id=%s", route_of(request),
                     address_of(request), b["id"])
    return b


async def keep_cookie(request: Request, call_next):
    """A new session secret goes out with every kind of answer: files and refusals too."""
    response = await call_next(request)
    if fresh := getattr(request.state, "cookie", None):
        set_cookie(request, response, *fresh)
    return response


async def signed_in(request: Request, response: Response) -> dict:
    gate(request)
    b = await browser_of(request, response)
    if not b:
        raise HTTPException(401, "Sign in first")
    return b


async def proved(b: dict = Depends(signed_in)) -> dict:
    """For steps that matter: the passkey was used in the last 5 minutes."""
    if datetime.now(UTC) - b["proved"] > PROVED:
        raise HTTPException(428, "Use your passkey again")
    return b


# Passkeys ------------------------------------------------------------------------


class Finish(BaseModel):
    ticket: str
    credential: dict
    name: str = ""
    days: int | None = None


async def remember(purpose: str, challenge: bytes, **more) -> str:
    ticket = secrets.token_urlsafe(24)
    await db.redis.set(f"ticket:{ticket}", json.dumps({"for": purpose, "challenge": crypto.b64(challenge), **more}),
                       ex=300)
    return ticket


async def recall(ticket: str, purpose: str) -> dict:
    t = json.loads(await db.redis.getdel(f"ticket:{ticket}") or "null")
    if not t or t["for"] != purpose:
        raise HTTPException(400, "This took too long. Start again.")
    return t | {"challenge": crypto.unb64(t["challenge"])}


async def slow_down(request: Request, what: str, most: int = 20) -> None:
    """Per visitor only. A total for everyone would let a stranger use it up and keep the owner out."""
    await limit(f"{what}:{visitor(request)}", most, 300)


async def creation(purpose: str) -> dict:
    have = await db.rows("SELECT id FROM passkeys")
    o = webauthn.generate_registration_options(
        rp_id=config.RP_ID, rp_name="Backchatter", user_name="owner", user_display_name="Backchatter owner",
        user_id=sha("owner"), attestation=wa.AttestationConveyancePreference.NONE,
        authenticator_selection=wa.AuthenticatorSelectionCriteria(
            resident_key=wa.ResidentKeyRequirement.REQUIRED, user_verification=VERIFIED),
        exclude_credentials=[wa.PublicKeyCredentialDescriptor(id=bytes(p["id"])) for p in have])
    return {"ticket": await remember(purpose, o.challenge), "options": json.loads(webauthn.options_to_json(o))}


async def add_passkey(f: Finish, purpose: str) -> bytes:
    t = await recall(f.ticket, purpose)
    try:
        v = webauthn.verify_registration_response(
            credential=f.credential, expected_challenge=t["challenge"], expected_rp_id=config.RP_ID,
            expected_origin=config.ORIGIN, require_user_verification=True)
    except (WebAuthnException, ValueError, KeyError) as e:
        raise HTTPException(400, "The passkey could not be checked") from e
    await db.run(
        "INSERT INTO passkeys (id,name,public_key,sign_count,transports,synced) VALUES (%s,%s,%s,%s,%s,%s)",
        v.credential_id, f.name.strip()[:40] or "Passkey", v.credential_public_key, v.sign_count,
        [str(x) for x in (f.credential.get("response") or {}).get("transports") or []], v.credential_backed_up)
    return v.credential_id


async def assertion(purpose: str) -> dict:
    o = webauthn.generate_authentication_options(rp_id=config.RP_ID, user_verification=VERIFIED)
    wraps = await db.rows("SELECT id, wrap FROM passkeys WHERE wrap IS NOT NULL")
    return {"ticket": await remember(purpose, o.challenge), "options": json.loads(webauthn.options_to_json(o)),
            "wraps": {crypto.b64(bytes(w["id"])): w["wrap"] for w in wraps} if purpose == "prove" else {}}


async def check_passkey(f: Finish, purpose: str) -> dict:
    t = await recall(f.ticket, purpose)
    try:
        ident = crypto.unb64(f.credential["id"])
        p = await db.row("SELECT * FROM passkeys WHERE id=%s", ident)
        if not p:
            raise HTTPException(401, "This passkey is not registered here")
        v = webauthn.verify_authentication_response(
            credential=f.credential, expected_challenge=t["challenge"], expected_rp_id=config.RP_ID,
            expected_origin=config.ORIGIN, credential_public_key=bytes(p["public_key"]),
            credential_current_sign_count=p["sign_count"], require_user_verification=True)
    except (WebAuthnException, ValueError, KeyError, TypeError) as e:
        raise HTTPException(401, "The passkey could not be checked") from e
    await db.run("UPDATE passkeys SET sign_count=%s, used=now() WHERE id=%s", v.new_sign_count, ident)
    return p


def browser_name(request: Request) -> str:
    ua = request.headers.get("user-agent", "")
    what = next((n for k, n in (("Edg/", "Edge"), ("OPR/", "Opera"), ("Firefox/", "Firefox"), ("Chrome/", "Chrome"),
                                ("Safari/", "Safari")) if k in ua), "Browser")
    where = next((n for k, n in (("Android", "Android"), ("iPhone", "iPhone"), ("iPad", "iPad"), ("Windows", "Windows"),
                                 ("Mac OS", "Mac"), ("CrOS", "ChromeOS"), ("Linux", "Linux")) if k in ua), "")
    return f"{what} on {where}" if where else what


async def start(request: Request, response: Response, passkey: bytes | None, days: int | None) -> None:
    days = days if days in (7, 30, 90) else None
    secret = secrets.token_urlsafe(32)
    lan = route_of(request) == "lan"
    b = await db.row(
        "INSERT INTO browsers (secret,passkey,name,trusted_days,route,address,lan) VALUES (%s,%s,%s,%s,%s,%s,%s) RETURNING id",
        sha(secret), passkey, browser_name(request), days, route_of(request), address_of(request),
        visitor(request) if lan else None)
    if lan and not await db.setting("lan_address"):  # phones learn it from here
        await db.set_setting("lan_address", phone_address(request))
    set_cookie(request, response, b["id"], secret, days)
    await db.audit(browser_name(request), "Signed in", address=address_of(request), route=route_of(request),
                   trusted_days=days)


# Routes ----------------------------------------------------------------------------


@router.get("/ok")
async def ok(_=Depends(signed_in)):
    """Caddy asks this before it hands out the street map, which shows the area you live in."""
    return {}


@router.get("/state", dependencies=[Depends(gate)])
async def state(request: Request, response: Response):
    b = await browser_of(request, response)
    n = (await db.row("SELECT count(*) AS n FROM passkeys"))["n"]
    return {"setup": n == 0, "signed_in": bool(b), "route": route_of(request),
            "domain": config.ORIGIN, "phone": bool(await approver()),
            "codes_here": not config.SETUP_ON_LAB_ONLY or route_of(request) != "tunnel",
            "contents_here": route_of(request) == "lab" or route_of(request) == "tunnel" and config.CONTENTS_THROUGH_TUNNEL,
            "unlocked": bool(b and await db.redis.exists(f"unlock:{b['id']}")),
            "browser": b and {"id": b["id"], "name": b["name"]}}


async def approver() -> dict | None:
    return await db.row("SELECT 1 AS yes FROM devices WHERE state='active' AND approves LIMIT 1")


class Code(BaseModel):
    code: str


def setup_gate(request: Request) -> None:
    gate(request)
    if config.SETUP_ON_LAB_ONLY and route_of(request) == "tunnel":
        raise HTTPException(403, "This works on your own network only")


async def setup_code() -> str:
    """Made once and printed in the api container's log, so only someone with the machine can claim the server."""
    await db.run("INSERT INTO settings VALUES ('setup_code', to_jsonb(%s::text)) ON CONFLICT DO NOTHING",
                 "-".join(f"{secrets.randbelow(10000):04d}" for _ in range(4)))
    return await db.setting("setup_code")


@router.post("/setup/begin", dependencies=[Depends(setup_gate), Depends(domain_only)])
async def setup_begin(c: Code, request: Request):
    await slow_down(request, "setup", 10)
    if (await db.row("SELECT count(*) AS n FROM passkeys"))["n"]:
        raise HTTPException(409, "This server already has an owner")
    if not hmac.compare_digest(c.code.strip().encode(), (await setup_code()).encode()):
        raise HTTPException(403, "That is not the code from the log")
    return await creation("setup")


@router.post("/setup/finish", dependencies=[Depends(setup_gate), Depends(domain_only)])
async def setup_finish(f: Finish, request: Request, response: Response):
    """Makes the first passkey, the contents key and the recovery codes. The browser sees both secrets once."""
    async with db.pool.connection() as c:
        await c.execute("SELECT pg_advisory_xact_lock(7267)")
        if (await (await c.execute("SELECT count(*) AS n FROM passkeys")).fetchone())["n"]:
            raise HTTPException(409, "This server already has an owner")
        ident = await add_passkey(f, "setup")
    await db.run("DELETE FROM settings WHERE key='setup_code'")
    key = crypto.x25519.X25519PrivateKey.generate()
    await db.set_setting("contents_key", crypto.b64(crypto.public_raw(key)))
    await start(request, response, ident, f.days)
    return {"passkey": crypto.b64(ident), "contents_key": crypto.b64(key.private_bytes_raw()),
            "codes": await new_codes()}


async def new_codes() -> list[str]:
    """Eight codes of 100 bits. Only their hashes are kept."""
    alphabet = "abcdefghjkmnpqrstuvwxyz23456789"
    codes = ["-".join("".join(secrets.choice(alphabet) for _ in range(5)) for _ in range(4)) for _ in range(8)]
    async with db.pool.connection() as c:
        await c.execute("DELETE FROM recovery_codes")
        for x in codes:
            await c.execute("INSERT INTO recovery_codes VALUES (%s)", (sha(x),))
    return codes


@router.post("/login/begin", dependencies=[Depends(gate)])
async def login_begin(request: Request):
    await slow_down(request, "login")
    return await assertion("login")


@router.post("/login/finish", dependencies=[Depends(gate)])
async def login_finish(f: Finish, request: Request, response: Response):
    p = await check_passkey(f, "login")
    if not await approver():
        await start(request, response, bytes(p["id"]), f.days)
        return {"signed_in": True}
    return await ask_phone(request, passkey=crypto.b64(bytes(p["id"])), days=f.days)


async def one_each(a: dict) -> None:
    """On the LAN anyone can make the phone ask, without a passkey. So each device there has one question open, its newest,
    and all of them together three. The domain's questions come after a passkey and aren't counted."""
    for who, ident in (await db.redis.hgetall("asked:lan")).items():
        old = json.loads(await db.redis.get(f"approve:{ident.decode()}") or "null")
        if not old or old["state"] != "waiting" or who.decode() == a["visitor"]:
            await db.redis.hdel("asked:lan", who)
            if old and old["state"] == "waiting":
                await db.redis.delete(f"approve:{ident.decode()}")
    if await db.redis.hlen("asked:lan") >= 3:
        raise HTTPException(429, f"Your phone already has three questions open. Answer them there, wait 3 minutes, or sign in at {config.ORIGIN}.")
    await db.redis.hset("asked:lan", a["visitor"], a["id"])


async def ask_phone(request: Request, **more) -> dict:
    """Show a number here and three on the phone. Only someone who sees both can pick the right one."""
    numbers = random.SystemRandom().sample(range(10, 100), 3)
    a = {"id": secrets.token_urlsafe(18), "state": "waiting", "number": secrets.choice(numbers), "numbers": numbers,
         "name": browser_name(request), "address": address_of(request), "route": route_of(request),
         "at": int(time.time() * 1000), "visitor": visitor(request), **more}
    if a["route"] == "lan":
        async with db.redis.lock("asking", timeout=10, blocking_timeout=10):
            await one_each(a)
            await db.redis.set(f"approve:{a['id']}", json.dumps(a), ex=180)
    else:
        await db.redis.set(f"approve:{a['id']}", json.dumps(a), ex=180)
    await db.redis.publish("live", json.dumps({"type": "approval"}))
    return {"signed_in": False, "approval": a["id"], "number": a["number"]}


class ByPhone(BaseModel):
    days: int | None = None


@router.post("/phone", dependencies=[Depends(gate)])
async def by_phone(p: ByPhone, request: Request, response: Response):
    """Passkeys don't work at a bare IP address, so there the paired phone alone signs a browser in, or proves it's you."""
    if route_of(request) != "lan":
        raise HTTPException(403, "Use a passkey here")
    await slow_down(request, "phone", 10)
    if not await approver():
        raise HTTPException(409, f"No paired phone can approve this. Pair one at {config.ORIGIN}.")
    b = await browser_of(request, response)
    return await ask_phone(request, prove=str(b["id"]) if b else None, days=p.days)


@router.get("/approval/{ident}", dependencies=[Depends(gate)])
async def approval(ident: str, request: Request, response: Response):
    """The waiting browser asks here. The id is known only to that browser."""
    a = json.loads(await db.redis.get(f"approve:{ident}") or "null")
    # An approval counts only where it was asked for, and on the LAN only for the same device.
    lan = route_of(request) == "lan"
    if not a or (a["route"] == "lan") != lan or lan and a["visitor"] != visitor(request):
        return {"state": "expired"}
    if a["state"] == "approved" and await db.redis.delete(f"approve:{ident}"):
        if a.get("prove"):
            await db.run("UPDATE browsers SET proved=now() WHERE id=%s", a["prove"])
        else:
            await start(request, response, crypto.unb64(a["passkey"]) if a.get("passkey") else None, a["days"])
    return {"state": a["state"]}


@router.post("/recover", dependencies=[Depends(setup_gate), Depends(domain_only)])
async def recover(c: Code, request: Request, response: Response):
    await slow_down(request, "recover", 6)
    if not await db.run("UPDATE recovery_codes SET used=now() WHERE hash=%s AND used IS NULL", sha(c.code.strip().lower())):
        raise HTTPException(403, "That code is wrong or already used")
    await start(request, response, None, None)
    await db.audit(browser_name(request), "Signed in with a recovery code", address=address_of(request))
    return {"signed_in": True}


@router.post("/logout")
async def logout(request: Request, response: Response, b: dict = Depends(signed_in)):
    await db.run("UPDATE browsers SET ended=now() WHERE id=%s", b["id"])
    await db.redis.delete(f"unlock:{b['id']}")
    response.delete_cookie(cookie_name(request), path="/", httponly=True, samesite="strict",
                           secure=config.SECURE)
    return {"signed_in": False}


@router.post("/prove/begin")
async def prove_begin(b: dict = Depends(signed_in)):
    return await assertion("prove")


@router.post("/prove/finish")
async def prove_finish(f: Finish, b: dict = Depends(signed_in)):
    await check_passkey(f, "prove")
    await db.run("UPDATE browsers SET proved=now() WHERE id=%s", b["id"])
    return {"ok": True}


@router.get("/access")
async def access(b: dict = Depends(signed_in)):
    keys = await db.rows("SELECT id,name,synced,at,used,wrap IS NOT NULL AS unlocks FROM passkeys ORDER BY at")
    for k in keys:
        k["id"] = crypto.b64(bytes(k["id"]))
    browsers = await db.rows(
        "SELECT b.id,b.name,b.trusted_days,b.route,b.address,b.at,b.seen,p.name AS passkey FROM browsers b "
        "LEFT JOIN passkeys p ON p.id=b.passkey WHERE b.ended IS NULL "
        "AND b.seen > now() - make_interval(hours => coalesce(b.trusted_days*24,1)) ORDER BY b.seen DESC")
    return {"passkeys": keys, "browsers": [x | {"this": x["id"] == b["id"]} for x in browsers],
            "codes_left": (await db.row("SELECT count(*) AS n FROM recovery_codes WHERE used IS NULL"))["n"],
            "log": await db.rows("SELECT at,who,what,detail FROM audit ORDER BY id DESC LIMIT 200"),
            "tunnel": {"ready": bool(config.CF_TEAM and config.CF_AUD), "address": config.ORIGIN,
                       "contents": config.CONTENTS_THROUGH_TUNNEL, "codes": not config.SETUP_ON_LAB_ONLY},
            "lan": (lan := await db.setting("lan_address")),
            "home": f"https://{lan.removeprefix('http://').rpartition(':')[0] if lan else '192.168.x.x'}:{config.HTTPS_PORT}"}


class Lan(BaseModel):
    address: str


@router.put("/lan")
async def set_lan(a: Lan, b: dict = Depends(proved)):
    """Where phones find this server at home. They try it first and fall back to the domain."""
    text = a.address.strip().removeprefix("http://").rstrip("/")
    if text and not at_home(text):
        raise HTTPException(400, "Type this machine's own address and port, such as 192.168.1.5:3333")
    await db.set_setting("lan_address", f"http://{text}" if text else None)
    await db.audit(b["name"], "Changed the address on your network", address=text or "none")
    return {"lan": f"http://{text}" if text else None}


@router.post("/passkeys/begin", dependencies=[Depends(domain_only)])
async def passkey_begin(b: dict = Depends(signed_in)):
    # After a recovery there is no passkey to ask for, so that browser may add one.
    if b["passkey"]:
        await proved(b)
    return await creation("add")


@router.post("/passkeys/finish", dependencies=[Depends(domain_only)])
async def passkey_finish(f: Finish, b: dict = Depends(signed_in)):
    if b["passkey"]:
        await proved(b)
    ident = await add_passkey(f, "add")
    if not b["passkey"]:
        await db.run("UPDATE browsers SET passkey=%s, proved=now() WHERE id=%s", ident, b["id"])
    await db.audit(b["name"], "Added a passkey", name=f.name)
    return {"passkey": crypto.b64(ident)}


@router.delete("/passkeys/{ident}", dependencies=[Depends(domain_only)])
async def passkey_remove(ident: str, b: dict = Depends(proved)):
    if (await db.row("SELECT count(*) AS n FROM passkeys"))["n"] < 2:
        raise HTTPException(409, "This is the only passkey. Add another first.")
    await db.run("DELETE FROM passkeys WHERE id=%s", crypto.unb64(ident))
    await db.audit(b["name"], "Removed a passkey and signed out its browsers")
    return {"ok": True}


@router.delete("/browsers/{ident}")
async def browser_remove(ident: uuid.UUID, b: dict = Depends(signed_in)):
    await db.run("UPDATE browsers SET ended=now() WHERE id=%s", ident)
    await db.redis.delete(f"unlock:{ident}")
    await db.audit(b["name"], "Signed out a browser", browser=str(ident))
    return {"ok": True}


@router.post("/codes", dependencies=[Depends(domain_only)])
async def codes(b: dict = Depends(proved)):
    await db.audit(b["name"], "Made new recovery codes")
    return {"codes": await new_codes()}


# Contents: the key is opened in the browser, by the passkey --------------------------


class Wrap(BaseModel):
    passkey: str
    wrap: str


class Key(BaseModel):
    key: str


@router.put("/wrap", dependencies=[Depends(domain_only)])
async def save_wrap(w: Wrap, b: dict = Depends(proved)):
    """The contents key, encrypted in the browser with a secret only that passkey gives."""
    await db.run("UPDATE passkeys SET wrap=%s WHERE id=%s", w.wrap[:400], crypto.unb64(w.passkey))
    return {"ok": True}


@router.post("/unlock", dependencies=[Depends(domain_only)])
async def unlock(k: Key, request: Request, b: dict = Depends(proved)):
    if route_of(request) == "tunnel" and not config.CONTENTS_THROUGH_TUNNEL:
        raise HTTPException(403, "Contents open through the lab service only. CONTENTS_THROUGH_TUNNEL=true changes that.")
    try:
        raw = crypto.unb64(k.key)
        public = crypto.b64(crypto.public_raw(crypto.x25519.X25519PrivateKey.from_private_bytes(raw)))
    except ValueError as e:
        raise HTTPException(400, "That is not a key") from e
    if public != await db.setting("contents_key"):
        raise HTTPException(403, "That is not this server's contents key")
    await db.redis.set(f"unlock:{b['id']}", raw, ex=UNLOCKED)
    await db.audit(b["name"], "Unlocked decrypted contents for 15 minutes")
    return {"seconds": UNLOCKED}


@router.post("/lock")
async def lock(b: dict = Depends(signed_in)):
    await db.redis.delete(f"unlock:{b['id']}")
    return {"ok": True}


async def contents_key(b: dict, request: Request | None = None):
    """The open contents key for this browser, or None while locked."""
    if request is not None and route_of(request) == "tunnel" and not config.CONTENTS_THROUGH_TUNNEL:
        return None
    raw = await db.redis.get(f"unlock:{b['id']}")
    return crypto.x25519.X25519PrivateKey.from_private_bytes(raw) if raw else None
