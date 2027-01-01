"""AI analysis with the real SDKs, against a stand-in for each provider. Real keys are not needed or used."""

import json
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from .conftest import free_port
from .phone import now, rec

KEY = "sk-test-1234567890abcd"
seen: list[tuple[str, dict]] = []


def brain(results: list[str]) -> tuple[str, list[tuple[str, dict]]]:
    """A model that looks, makes one false claim, then one true one, then answers."""
    if not results:
        return "", [("overview", {}), ("records", {"kind": "flow", "host": "tracker.io"})]
    if len(results) == 2:
        n = json.loads(results[1])["records"][0]["n"]
        return "", [("suggest_finding", {"title": "Made up", "detail": "", "severity": "stop", "area": "NETWORK", "next": "", "evidence": [{"n": n, "quote": "evil.example.com"}]})]
    if len(results) == 3:
        assert "Rejected" in results[2]
        n = json.loads(results[1])["records"][0]["n"]
        return "", [("suggest_finding", {"title": "Talks to a tracker", "detail": "With the screen off.", "severity": "leak", "area": "PRIVACY", "next": "Check the SDK",
                                         "evidence": [{"n": n, "quote": "x.tracker.io"}]})]
    return "The app contacts one tracker.", []


class Fake(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def out(self, v, status=200):
        data = json.dumps(v).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        p = self.path.split("?")[0]
        if p == "/api/tags":
            return self.out({"models": [{"name": "small:1b"}, {"name": "tools:8b"}]})
        if self.headers.get("x-api-key", self.headers.get("x-goog-api-key", self.headers.get("authorization", ""))).endswith("wrong"):
            return self.out({"error": {"message": "bad key", "code": 401, "status": "UNAUTHENTICATED", "type": "authentication_error"}}, 401)
        if self.headers.get("x-goog-api-key"):
            return self.out({"models": [{"name": "models/gemini-3.8-flash", "supportedGenerationMethods": ["generateContent"]}]})
        if p == "/v1/models":
            return self.out({"data": [{"id": "claude-opus-5-6", "type": "model", "display_name": "x", "created_at": "2026-11-01T00:00:00Z"}], "has_more": False, "first_id": None, "last_id": None})
        if p == "/openai/models":
            return self.out({"object": "list", "data": [{"id": "gpt-6.2-sol", "object": "model", "created": 1, "owned_by": "x"}, {"id": "whisper", "object": "model", "created": 1, "owned_by": "x"}]})
        self.out({}, 404)

    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers["content-length"])))
        p = self.path.split("?")[0]
        seen.append((p, b))
        if p == "/api/show":
            return self.out({"capabilities": ["completion", "tools"] if b["model"] == "tools:8b" else ["completion"]})
        if p == "/api/chat":
            text, calls = brain([m["content"] for m in b["messages"] if m["role"] == "tool"])
            return self.out({"message": {"role": "assistant", "content": text, "tool_calls": [{"function": {"name": n, "arguments": a}} for n, a in calls]},
                             "prompt_eval_count": 100, "eval_count": 10})
        if p == "/v1/messages":
            text, calls = brain([c["content"] for m in b["messages"] if isinstance(m["content"], list) for c in m["content"] if c["type"] == "tool_result"])
            return self.claude(text, calls, len(b["messages"]))
        if p == "/openai/responses":
            text, calls = brain([x["output"] for x in b["input"] if x.get("type") == "function_call_output"])
            out = [{"type": "reasoning", "id": f"rs_{len(b['input'])}", "summary": [], "encrypted_content": "zzz"}]
            out += [{"type": "function_call", "id": f"fc_{i}", "call_id": f"c{len(b['input'])}_{i}", "name": n, "arguments": json.dumps(a), "status": "completed"} for i, (n, a) in enumerate(calls)]
            if text:
                out.append({"type": "message", "id": "m", "role": "assistant", "status": "completed", "content": [{"type": "output_text", "text": text, "annotations": []}]})
            return self.out({"id": "r", "object": "response", "created_at": 1, "model": b["model"], "status": "completed", "output": out, "parallel_tool_calls": True, "tool_choice": "auto", "tools": [],
                             "usage": {"input_tokens": 1000, "output_tokens": 100, "total_tokens": 1100, "input_tokens_details": {"cached_tokens": 0}, "output_tokens_details": {"reasoning_tokens": 0}}})
        if ":generateContent" in p:
            res = [x["functionResponse"]["response"] for c in b["contents"] for x in c["parts"] if "functionResponse" in x]
            text, calls = brain([r.get("result") or r.get("error") for r in res])
            parts = [{"functionCall": {"id": str(i), "name": n, "args": a}, "thoughtSignature": "c2ln"} for i, (n, a) in enumerate(calls)] + ([{"text": text}] if text else [])
            return self.out({"candidates": [{"content": {"role": "model", "parts": parts}, "finishReason": "STOP"}], "usageMetadata": {"promptTokenCount": 1000, "candidatesTokenCount": 50, "thoughtsTokenCount": 50}})
        self.out({}, 404)

    def claude(self, text, calls, turn):
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        ev = lambda t, **d: self.wfile.write(f"event: {t}\ndata: {json.dumps({'type': t, **d})}\n\n".encode())  # noqa: E731
        ev("message_start", message={"id": "m", "type": "message", "role": "assistant", "model": "claude-opus-5-6", "content": [], "stop_reason": None, "stop_sequence": None,
                                     "usage": {"input_tokens": 1000, "output_tokens": 1}})
        i = 0
        ev("content_block_start", index=i, content_block={"type": "thinking", "thinking": "", "signature": ""})
        ev("content_block_delta", index=i, delta={"type": "signature_delta", "signature": f"sig{turn}"})
        ev("content_block_stop", index=i)
        for n, a in calls:
            i += 1
            ev("content_block_start", index=i, content_block={"type": "tool_use", "id": f"toolu_{turn}_{i}", "name": n, "input": {}})
            ev("content_block_delta", index=i, delta={"type": "input_json_delta", "partial_json": json.dumps(a)})
            ev("content_block_stop", index=i)
        if text:
            ev("content_block_start", index=1, content_block={"type": "text", "text": ""})
            ev("content_block_delta", index=1, delta={"type": "text_delta", "text": text})
            ev("content_block_stop", index=1)
        ev("message_delta", delta={"stop_reason": "tool_use" if calls else "end_turn", "stop_sequence": None}, usage={"output_tokens": 100})
        ev("message_stop")


@pytest.fixture(scope="module")
def ai(owner, tmp_path_factory):
    port = free_port()
    s = ThreadingHTTPServer(("127.0.0.1", port), Fake)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    base, log = f"http://127.0.0.1:{port}", tmp_path_factory.mktemp("ai") / "log"
    clean = {k: v for k, v in os.environ.items() if "proxy" not in k.lower()}
    with open(log, "wb") as out:
        p = subprocess.Popen([sys.executable, "-m", "backchatter.ai"], stdout=out, stderr=out, env={
            **clean, "OLLAMA_URL": base, "ANTHROPIC_BASE_URL": base, "OPENAI_BASE_URL": f"{base}/openai", "GOOGLE_GEMINI_BASE_URL": base})
    wait(lambda: provider(owner, "ollama")["models"])
    yield log
    p.terminate()
    p.wait(10)
    text = log.read_text()
    assert KEY not in text and "Traceback" not in text, text


def wait(f, seconds=40):
    for _ in range(seconds * 5):
        if v := f():
            return v
        time.sleep(0.2)
    raise AssertionError("nothing happened")


def provider(owner, ident):
    return next(p for p in owner.get("/api/ai/providers").json()["providers"] if p["id"] == ident)


@pytest.fixture(scope="module")
def session(phone):
    t = now() - 60_000
    s = rec("session", {"name": "Night", "start": t, "end": t + 50_000, "analyse": False}, t)
    flows = [rec("flow", {"app": "com.night", "host": "x.tracker.io", "screen": False, "note": "mail me at eve@example.com"}, t + i, session=s["id"]) for i in range(5)]
    assert phone.send([s, *flows]).json()["refused"] == 0
    return s["id"]


@pytest.mark.parametrize("name", ["ollama", "claude", "openai", "gemini"])
def test_a_whole_analysis(owner, ai, session, name):
    if name != "ollama":
        assert owner.put(f"/api/ai/providers/{name}", json={"key": KEY}).status_code == 200
        assert KEY not in owner.get("/api/ai/providers").text
    p = wait(lambda: (x := provider(owner, name))["model"] and x["checked"] and x)
    assert p["note"] is None and p["enabled"], p
    if name == "ollama":
        assert p["models"] == ["tools:8b"]
    r = owner.post("/api/ai/runs", json={"question": "Who does it talk to?", "source": {"session": session}, "provider": name, "cap": 5}).json()
    assert r["records"] == 6
    pack = owner.get(f"/api/ai/runs/{r['id']}/pack", params={"q": "tracker"}).json()
    assert pack["matching"] == 5 and "eve@example.com" not in json.dumps(pack)
    assert owner.post(f"/api/ai/runs/{r['id']}/start").status_code == 200
    run = wait(lambda: (x := owner.get(f"/api/ai/runs/{r['id']}").json())["state"] in ("finished", "failed") and x)
    assert run["state"] == "finished", run["why"]
    assert run["answer"] == "The app contacts one tracker."
    assert [(s["tool"], s["ok"]) for s in run["steps"]] == [("overview", True), ("records", True), ("suggest_finding", False), ("suggest_finding", True)]
    assert [f["title"] for f in run["findings"]] == ["Talks to a tracker"]
    f = run["findings"][0]
    assert f["state"] == "suggested" and f["model"] == p["model"] and len(f["evidence"]) == 1
    assert (float(run["cost"]) > 0) == (name != "ollama")


def test_claude_gets_its_thinking_back(ai):
    last = [b for p, b in seen if p == "/v1/messages"][-1]
    blocks = [c for m in last["messages"] if m["role"] == "assistant" for c in m["content"] if c["type"] == "thinking"]
    assert [b["signature"] for b in blocks] == ["sig1", "sig3", "sig5"] and last["fallbacks"] == "default"


def test_wrong_key_is_explained(owner, ai):
    owner.put("/api/ai/providers/claude", json={"key": "sk-wrong"})
    assert wait(lambda: provider(owner, "claude")["note"]) == "The provider refused this key"
    owner.put("/api/ai/providers/claude", json={"remove_key": True})
    assert not provider(owner, "claude")["has_key"]


def test_phone_can_ask_for_an_analysis(owner, phone, ai):
    t = now() - 120_000
    s = rec("session", {"name": "Asked", "start": t, "end": t + 1000, "analyse": True, "intent": "Anything odd?"}, t)
    phone.send([s, rec("flow", {"app": "com.night", "host": "x.tracker.io"}, t, session=s["id"])])
    from .conftest import inside
    inside("from backchatter import worker", f"await db.run(\"UPDATE records SET received=now()-interval '2 minutes' WHERE id=%s\", '{s['id']}')", "await worker.sequences()")
    got = wait(lambda: (x := next(x for x in phone.ask("sessions") if x["session"] == s["id"]))["state"] == "finished" and x)
    assert got["findings"] == 1


def test_keep_and_dismiss(owner, ai):
    f = next(x for x in owner.get("/api/findings").json() if x["state"] == "suggested")
    assert owner.patch(f"/api/findings/{f['id']}", json={"state": "open"}).status_code == 200
    assert re.search("Finding set to open", owner.get("/api/auth/access").text)
