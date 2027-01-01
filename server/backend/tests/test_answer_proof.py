"""The proof in front of a live answer, made by the server's own code and kept in answer-proof.json.

The app's tests (AnswerProofTest.kt) read the same file, so neither side can change how a proof looks without the other noticing.
To write it anew after an intended change: UPDATE_PROOF=1 pytest tests/test_answer_proof.py
"""

import json
import os
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric import x25519

FILE = Path(__file__).with_name("answer-proof.json")


def test_the_app_is_tested_against_our_own_proofs(monkeypatch):
    from backchatter import crypto, ingest

    # Made-up keys: the bytes 0 to 31 and 32 to 63. The app's test makes the same ones.
    phone, server = (x25519.X25519PrivateKey.from_private_bytes(bytes(range(a, a + 32))) for a in (0, 32))
    monkeypatch.setattr(crypto, "private_key", lambda name: server)
    d = {"id": "ph_test", "seal_key": crypto.public_raw(phone)}
    ident, when = "11111111-2222-3333-4444-555555555555", "1798781095646"
    answers = {}
    for purpose, body in (("live", {"id": ident, "stored": 1, "duplicate": 0, "refused": []}), ("packets", {"id": ident, "run": "run", "have": 3})):
        text = json.dumps(body)
        answers[purpose] = {"json": text, "answer": f"{ingest.mac(d, purpose, ident, when, 200, text.encode())}.{text}"}
    made = {"device": d["id"], "id": ident, "time": int(when), "answers": answers}
    if os.environ.get("UPDATE_PROOF"):
        FILE.write_text(json.dumps(made, indent=2) + "\n")
    assert json.loads(FILE.read_text()) == made
