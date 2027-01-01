"""A passkey in Python, for tests without a browser."""

import hashlib
import json
import os

import cbor2
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

from backchatter.crypto import b64


class Passkey:
    def __init__(self, origin: str):
        self.origin, self.key, self.id, self.n = origin, ec.generate_private_key(ec.SECP256R1()), os.urandom(16), 0

    def _client(self, kind, options):
        return json.dumps({"type": kind, "challenge": options["challenge"], "origin": self.origin, "crossOrigin": False}).encode()

    def _auth(self, rp: str, flags: int) -> bytes:
        self.n += 1
        return hashlib.sha256(rp.encode()).digest() + bytes([flags]) + self.n.to_bytes(4, "big")

    def create(self, o: dict) -> dict:
        p = self.key.public_key().public_numbers()
        cose = cbor2.dumps({1: 2, 3: -7, -1: 1, -2: p.x.to_bytes(32, "big"), -3: p.y.to_bytes(32, "big")})
        auth = self._auth(o["rp"]["id"], 0x45) + bytes(16) + len(self.id).to_bytes(2, "big") + self.id + cose
        return {"id": b64(self.id), "rawId": b64(self.id), "type": "public-key", "clientExtensionResults": {}, "response": {
            "clientDataJSON": b64(self._client("webauthn.create", o)), "transports": ["internal"],
            "attestationObject": b64(cbor2.dumps({"fmt": "none", "attStmt": {}, "authData": auth}))}}

    def get(self, o: dict) -> dict:
        client, auth = self._client("webauthn.get", o), self._auth(o["rpId"], 0x05)
        sig = self.key.sign(auth + hashlib.sha256(client).digest(), ec.ECDSA(hashes.SHA256()))
        return {"id": b64(self.id), "rawId": b64(self.id), "type": "public-key", "clientExtensionResults": {}, "response": {
            "clientDataJSON": b64(client), "authenticatorData": b64(auth), "signature": b64(sig), "userHandle": None}}
