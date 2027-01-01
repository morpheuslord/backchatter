"""Secrets that apps send, in the shapes they send them in. No database needed."""

import json
import time

import pytest

from backchatter.cleaning import Cleaner

SECRETS = {"mpin": "482911", "upiPin": "771122", "accessToken": "k3yk3yk3y", "accountNumber": "50100234567890", "TPIN": "9911", "userPassword": "hunter2x",
           "pass phrase": "correct horse battery", "panNumber": "ABCDE1234F", "aadhaarNo": "234123412346", "ifscCode": "HDFC0001234", "cvv2": "737", "CVC": "737",
           "securityAnswer": "Rex the dog", "seed": "abandon ability able", "mnemonic": "abandon ability able", "loginOTP": "664422", "new_pin": "4455",
           "refresh-token": "r3fr3sh", "sessionId": "s3ss10n", "X-Api-Key": "apik3y", "cardPin": "1357", "acct_no": "9988776655", "useraccesstoken": "zzz999zzz", "accNo": "9988776655",
           "backupCode": "55443322"}
HARMLESS = {"spin": "fast", "japan": "Tokyo", "pinned": "yes please", "company": "Acme", "tokens_used": "512 in total", "passenger": "Ana",
            "author": "Ana", "amount": "1500.00", "accountType": "savings", "design": "plain", "shipping": "express"}


@pytest.fixture
def clean():
    return Cleaner({"labels": False})


SHAPES = {
    "object": lambda d: d,
    "json body": json.dumps,
    "json in json": lambda d: {"body": json.dumps({"payload": json.dumps(d)})},
    "cut off": lambda d: json.dumps(d)[:-2],
    "escaped in a log line": lambda d: "sent " + json.dumps(json.dumps(d)),
    "json lines": lambda d: json.dumps(d) + "\n" + json.dumps(d),
    **{f"{a} and {b}": (lambda d, a=a, b=b: [{a: k, b: v} for k, v in d.items()])
       for a, b in (("name", "value"), ("key", "value"), ("id", "value"), ("field", "value"), ("type", "value"), ("name", "val"), ("Key", "Value"))},
    "list, cut off": lambda d: json.dumps([{"key": k, "value": v} for k, v in d.items()])[:-3],
    "list, escaped": lambda d: "x " + json.dumps(json.dumps([{"key": k, "value": v} for k, v in d.items()])),
    "tags": lambda d: "".join(f'<input name="{k}" value="{v}"/>' for k, v in d.items()),
}


@pytest.mark.parametrize("shape", SHAPES)
@pytest.mark.parametrize("name", [n for n in SECRETS if " " not in n])
def test_secret_goes_in_every_shape(clean, shape, name):
    out = json.dumps(clean.value(SHAPES[shape]({"a": 1, name: SECRETS[name], "b": 2})))
    assert SECRETS[name] not in out and "removed" in out, out


def test_other_shapes(clean):
    for name, secret in SECRETS.items():
        assert secret not in json.dumps(clean.value({name: secret})), name
        part = f'--x\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{secret}\r\n--x--'
        assert secret not in clean.value(part), name
        if " " not in name + secret:
            assert secret not in clean.value(f"a=1&{name}={secret}&b=2"), name
            assert secret not in clean.value(f"data=%7B%22{name}%22%3A%22{secret}%22%7D"), name
    for d in ({"mpin": 482911}, {"otp": {"value": "482911"}}, {"pin": ["482911"]}, '{"mpin":482911', '{"mpin": 482911, "a": 1} x', "url=\"https://a.b/?mpin=482911\" ok",
              "see https://a.b/?x=1&mpin=482911", "user[pin]=482911&a=1", "user%5Bpin%5D=482911", '<s:mpin type="x">482911</s:mpin>'):
        assert "482911" not in json.dumps(clean.value(d)), d
    assert clean.value({"cardNumber": 4111111111111111}) == {"cardNumber": "[card 1111]"}


def test_harmless_stays(clean):
    for shape in SHAPES.values():
        given = shape(HARMLESS)
        assert clean.value(given) == given
    body = '{ "amount": 12.50,\n  "to": "Ana" }'
    assert clean.value(body) == body and clean.count == 0
    assert clean.value("a=1&author=ana&b=2 at 10:15:22, see https://x.org/a?page=2") == "a=1&author=ana&b=2 at 10:15:22, see https://x.org/a?page=2"


def test_hostile_shapes_are_quick(clean):
    t = time.monotonic()
    for part in ('a="', "a='", 'a=\\"', "a:", 'name="', 'name="a"\r\n', '{"a":', "[", "a=\"b='", "%22", "a=%22", "a" * 64 + "=", "\\", "pin_", "aA", "<a", "<a ", "<a>", "a[", "https://a:", 'key="a" ', 'key="', '"key":"a",'):
        clean.value(part * (256_000 // len(part)))
    assert time.monotonic() - t < 4
