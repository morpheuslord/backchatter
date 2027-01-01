"""The AI worker: the only service that can read provider keys. It reads packs, never the records themselves.

Each adapter speaks to one provider and keeps that provider's own message history. They all offer the same tools.
"""

import asyncio
import json
import logging
import os
from datetime import UTC, datetime

import httpx
from psycopg.types.json import Jsonb

from . import ai_tools, config, crypto, db

log = logging.getLogger("backchatter.ai")
MAX_TURNS = 60
MAX_TOKENS_WITHOUT_PRICE = 400_000
# Dollars per million tokens, in and out, checked on 1 January 2027. Models not listed run with a token limit instead.
PRICES = {
    "claude-opus-5-6": (4, 20), "claude-sonnet-5-6": (2, 10), "claude-haiku-5-5": (0.5, 2.5),  # Haiku's price above 100K tokens
    "gpt-6.3-astra": (8, 40), "gpt-6.2-sol": (2, 10), "gpt-6-luna": (0.1, 0.5), "gemini-3.8-flash": (1.5, 7.5),
}


class Stop(Exception):
    """Ends a run with a reason the owner can read."""


class Turn:
    def __init__(self, text="", calls=(), tokens_in=0, tokens_out=0):
        self.text, self.calls, self.tokens_in, self.tokens_out = text, list(calls), tokens_in, tokens_out


class Ollama:
    def __init__(self, key, model):
        self.http, self.model, self.history = httpx.AsyncClient(base_url=config.OLLAMA_URL, timeout=1800), model, []
        self.context = int(os.environ.get("OLLAMA_CONTEXT", "64000"))

    @staticmethod
    async def models(key) -> list[str]:
        if not config.OLLAMA_URL:
            raise Stop("Set OLLAMA_URL in the server's .env file")
        async with httpx.AsyncClient(base_url=config.OLLAMA_URL, timeout=20) as h:
            names, out = [m["name"] for m in (await h.get("/api/tags")).raise_for_status().json()["models"]], []
            for n in names[:40]:
                info = (await h.post("/api/show", json={"model": n})).json()
                if "tools" in (info.get("capabilities") or []):
                    out.append(n)
        if names and not out:
            raise Stop("None of the installed models can use tools")
        return out

    def user(self, text):
        self.history = [{"role": "system", "content": ai_tools.SYSTEM}, {"role": "user", "content": text}]

    def results(self, done):
        self.history += [{"role": "tool", "tool_name": c["name"], "content": out} for c, _, out in done]

    async def turn(self) -> Turn:
        r = await self.http.post("/api/chat", json={
            "model": self.model, "messages": self.history, "stream": False, "options": {"num_ctx": self.context},
            "tools": [{"type": "function", "function": t} for t in ai_tools.TOOLS]})
        if r.status_code != 200:
            raise Stop(f"Ollama answered {r.status_code}: {r.text[:200]}")
        d = r.json()
        m = d["message"]
        self.history.append(m)
        calls = [{"id": str(i), "name": c["function"]["name"], "args": c["function"].get("arguments") or {}} for i, c in enumerate(m.get("tool_calls") or [])]
        return Turn(m.get("content") or "", calls, d.get("prompt_eval_count", 0), d.get("eval_count", 0))

    async def close(self):
        await self.http.aclose()


class Claude:
    def __init__(self, key, model):
        import anthropic

        self.client, self.model, self.history = anthropic.AsyncAnthropic(api_key=key), model, []

    @staticmethod
    async def models(key) -> list[str]:
        import anthropic

        async with anthropic.AsyncAnthropic(api_key=key) as c:
            return [m.id async for m in c.models.list(limit=100)]

    def user(self, text):
        self.history = [{"role": "user", "content": text}]

    def results(self, done):
        self.history.append({"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": c["id"], "content": out, "is_error": not ok} for c, ok, out in done]})

    async def turn(self) -> Turn:
        more = {}
        if not self.model.startswith("claude-haiku"):
            # Lets another Claude model answer when a safety filter declines security work by mistake.
            more = {"betas": ["server-side-fallback-2026-07-01"], "extra_body": {"fallbacks": "default"}}
        async with self.client.beta.messages.stream(
            model=self.model, max_tokens=16_000, system=ai_tools.SYSTEM, messages=self.history, cache_control={"type": "ephemeral"},
            tools=[{"name": t["name"], "description": t["description"], "input_schema": t["parameters"]} for t in ai_tools.TOOLS], **more) as s:
            m = await s.get_final_message()
        if m.stop_reason == "refusal":
            raise Stop("Claude declined this question")
        # The blocks go back exactly as they came, thinking included.
        self.history.append({"role": "assistant", "content": m.content})
        calls = [{"id": b.id, "name": b.name, "args": b.input} for b in m.content if b.type == "tool_use"]
        u = m.usage
        # Cached tokens are counted at the full price, so the cost shown is never too low.
        return Turn("".join(b.text for b in m.content if b.type == "text"), calls if m.stop_reason == "tool_use" else [],
                    u.input_tokens + (u.cache_read_input_tokens or 0) + int((u.cache_creation_input_tokens or 0) * 1.25), u.output_tokens)

    async def close(self):
        await self.client.close()


class OpenAI:
    def __init__(self, key, model):
        import openai

        self.client, self.model, self.history = openai.AsyncOpenAI(api_key=key), model, []

    @staticmethod
    async def models(key) -> list[str]:
        import openai

        async with openai.AsyncOpenAI(api_key=key) as c:
            return sorted([m.id async for m in c.models.list() if m.id.startswith("gpt-")], reverse=True)

    def user(self, text):
        self.history = [{"role": "user", "content": text}]

    def results(self, done):
        self.history += [{"type": "function_call_output", "call_id": c["id"], "output": out} for c, _, out in done]

    async def turn(self) -> Turn:
        r = await self.client.responses.create(
            model=self.model, instructions=ai_tools.SYSTEM, input=self.history, store=False, include=["reasoning.encrypted_content"],
            tools=[{"type": "function", "name": t["name"], "description": t["description"], "parameters": t["parameters"], "strict": False}
                   for t in ai_tools.TOOLS])
        self.history += [o.model_dump(exclude_none=True) for o in r.output]
        calls = []
        for o in r.output:
            if o.type == "function_call":
                try:
                    calls.append({"id": o.call_id, "name": o.name, "args": json.loads(o.arguments or "{}")})
                except ValueError:
                    calls.append({"id": o.call_id, "name": o.name, "args": {}})
        return Turn(r.output_text or "", calls, r.usage.input_tokens if r.usage else 0, r.usage.output_tokens if r.usage else 0)

    async def close(self):
        await self.client.close()


class Gemini:
    def __init__(self, key, model):
        from google import genai

        self.client, self.model, self.history = genai.Client(api_key=key), model, []

    @staticmethod
    async def models(key) -> list[str]:
        from google import genai

        c = genai.Client(api_key=key)
        return [m.name.removeprefix("models/") async for m in await c.aio.models.list() if (m.name or "").startswith("models/gemini")
                and "generateContent" in (m.supported_actions or [])]

    def user(self, text):
        from google.genai import types

        self.history = [types.Content(role="user", parts=[types.Part(text=text)])]

    def results(self, done):
        from google.genai import types

        self.history.append(types.Content(role="user", parts=[
            types.Part(function_response=types.FunctionResponse(id=c["id"] or None, name=c["name"], response={"result" if ok else "error": out}))
            for c, ok, out in done]))

    async def turn(self) -> Turn:
        from google.genai import types

        r = await self.client.aio.models.generate_content(model=self.model, contents=self.history, config=types.GenerateContentConfig(
            system_instruction=ai_tools.SYSTEM, automatic_function_calling=types.AutomaticFunctionCallingConfig(disable=True),
            tools=[types.Tool(function_declarations=[types.FunctionDeclaration(
                name=t["name"], description=t["description"], parameters_json_schema=t["parameters"]) for t in ai_tools.TOOLS])]))
        if not r.candidates or not r.candidates[0].content:
            raise Stop("Gemini gave no answer to this question")
        content = r.candidates[0].content
        self.history.append(content)
        parts, u = content.parts or [], r.usage_metadata
        calls = [{"id": p.function_call.id or "", "name": p.function_call.name, "args": dict(p.function_call.args or {})} for p in parts if p.function_call]
        out = ((u.candidates_token_count or 0) + (u.thoughts_token_count or 0)) if u else 0
        return Turn("".join(p.text for p in parts if p.text and not p.thought), calls, (u.prompt_token_count or 0) if u else 0, out)

    async def close(self):
        await self.client.aio.aclose()


ADAPTERS = {"ollama": Ollama, "claude": Claude, "openai": OpenAI, "gemini": Gemini}


def open_key(p: dict) -> str | None:
    if not p["key"]:
        return None
    return crypto.unseal(bytes(p["key"]), crypto.private_key("ai.key"), f"backchatter/1 key {p['id']}").decode()


def reason(e: Exception) -> str:
    """Something readable, and never a key."""
    if isinstance(e, Stop):
        return str(e)
    status = getattr(e, "status_code", None) or getattr(e, "code", None)
    if status in (401, 403):
        return "The provider refused this key"
    if status == 429:
        return "The provider's limit was reached. Try again later."
    if status == 404:
        return "The provider does not know this model"
    if isinstance(e, (httpx.ConnectError, httpx.TimeoutException)) or "onnect" in type(e).__name__:
        return "The provider could not be reached"
    return f"The provider answered with an error ({status or type(e).__name__})"


async def refresh_providers() -> None:
    """Ask each provider for its models, so the list is never fixed in code."""
    for p in await db.rows("SELECT * FROM ai_providers"):
        if p["id"] != "ollama" and not p["key"]:
            await db.redis.delete(f"models:{p['id']}")
            continue
        try:
            names = await ADAPTERS[p["id"]].models(open_key(p))
            await db.redis.set(f"models:{p['id']}", json.dumps(names))
            note = None if names else "No model is installed"
            if p["id"] == "ollama":
                await db.run("UPDATE ai_providers SET enabled=%s WHERE id='ollama'", bool(names))
            if names and p["model"] not in names:
                known = [n for n in PRICES if n in names]
                await db.run("UPDATE ai_providers SET model=%s WHERE id=%s", known[0] if known else names[0], p["id"])
        except Exception as e:  # noqa: BLE001
            note = reason(e)
            if p["id"] == "ollama":
                await db.run("UPDATE ai_providers SET enabled=false WHERE id='ollama'")
        await db.run("UPDATE ai_providers SET checked=now(), note=%s WHERE id=%s", note, p["id"])
    await db.redis.publish("live", json.dumps({"type": "providers"}))


async def analyse(run: dict) -> None:
    p = await db.row("SELECT * FROM ai_providers WHERE id=%s", run["provider"])
    price = (0, 0) if p["id"] == "ollama" else PRICES.get(run["model"])
    spent = (await db.row("SELECT coalesce(sum(cost),0) AS n FROM ai_runs WHERE provider=%s AND at>=date_trunc('month',now()) AND id<>%s",
                          p["id"], run["id"]))["n"]
    if p["id"] != "ollama" and spent >= p["monthly_cap"]:
        raise Stop("This provider's monthly limit is used up")
    left = min(float(run["cap"]), float(p["monthly_cap"]) - float(spent))
    model = ADAPTERS[p["id"]](open_key(p), run["model"])
    tin = tout = step = 0
    try:
        model.user(f"The pack holds {run['records']} records. The owner asks:\n\n{run['question']}")
        for _ in range(MAX_TURNS):
            t = await model.turn()
            tin, tout = tin + t.tokens_in, tout + t.tokens_out
            cost = (tin * price[0] + tout * price[1]) / 1e6 if price else None
            await db.run("UPDATE ai_runs SET tokens_in=%s, tokens_out=%s, cost=%s, price_in=%s, price_out=%s WHERE id=%s", tin, tout, cost,
                         price and price[0], price and price[1], run["id"])
            done = []
            for c in t.calls:
                args = c["args"] if isinstance(c["args"], dict) else {}
                ok, out = await ai_tools.call(run, c["name"], args)
                step += 1
                title = ai_tools.TITLES.get(c["name"], "Tried something else")
                if c["name"] == "suggest_finding" and not ok:
                    title = "A suggested finding was rejected"
                await db.run("INSERT INTO ai_steps (run,n,title,tool,args,result,ok) VALUES (%s,%s,%s,%s,%s,%s,%s)", run["id"], step, title,
                             c["name"][:60], Jsonb(args), out, ok)
                done.append((c, ok, out))
            await db.redis.publish("live", json.dumps({"type": "run", "id": str(run["id"])}))
            now = await db.row("SELECT state FROM ai_runs WHERE id=%s", run["id"])
            if not now or now["state"] != "running":
                return  # stopped by the owner, or waiting for one
            if not t.calls:
                await db.run("UPDATE ai_runs SET state='finished', answer=%s, ended=now() WHERE id=%s", t.text[:20_000], run["id"])
                return
            if cost is not None and p["id"] != "ollama" and cost >= left:
                raise Stop(f"Stopped at the limit of ${left:.2f}")
            if cost is None and tin + tout > MAX_TOKENS_WITHOUT_PRICE:
                raise Stop("Stopped after 400,000 tokens, because this model's price is not known here")
            model.results(done)
        raise Stop(f"Stopped after {MAX_TURNS} turns without an answer")
    finally:
        await model.close()


async def work() -> None:
    while run := await db.row("UPDATE ai_runs SET state='running', started=now() WHERE id=(SELECT id FROM ai_runs WHERE state='queued' "
                              "ORDER BY at LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING *"):
        try:
            await analyse(run)
        except Exception as e:  # noqa: BLE001
            log.warning("run %s ended: %s", run["id"], type(e).__name__)
            await db.run("UPDATE ai_runs SET state='failed', why=%s, ended=now() WHERE id=%s AND state='running'", reason(e), run["id"])
        await db.redis.publish("live", json.dumps({"type": "run", "id": str(run["id"])}))


async def stay_known() -> None:
    """The pages say that AI is off when this stops."""
    while True:
        await db.redis.set("ai:on", "1", ex=60)
        await asyncio.sleep(20)


async def main() -> None:
    logging.basicConfig(level="INFO")
    logging.getLogger("httpx").setLevel("WARNING")
    async with db.lifespan():
        await db.set_setting("ai_key", crypto.b64(crypto.public_raw(crypto.private_key("ai.key"))))
        # A run that was cut off by a restart can't continue, because the model's memory of it is gone.
        await db.run("UPDATE ai_runs SET state='failed', why='The server restarted during this run', ended=now() WHERE state='running'")
        checked = datetime.min.replace(tzinfo=UTC)
        async with db.redis.pubsub() as p:
            await p.subscribe("ai")
            alive = asyncio.create_task(stay_known())
            while not alive.done():
                if (datetime.now(UTC) - checked).total_seconds() > 3600:
                    checked = datetime.now(UTC)
                    await refresh_providers()
                await work()
                m = await p.get_message(ignore_subscribe_messages=True, timeout=10)
                if m and m["data"] == b"providers":
                    checked = datetime.min.replace(tzinfo=UTC)


if __name__ == "__main__":
    asyncio.run(main())
