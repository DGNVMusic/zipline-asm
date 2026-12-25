"""TOTP and passkeys against upstream and the rewrite: the same authenticator
(made here) answers both servers' challenges, and replies and rows are compared.
"""

import base64
import hashlib
import hmac
import json
import os
import re
import struct
import time

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, padding, rsa

from oauth import Browser, settle

RP_ID, ORIGIN = "localhost", "http://localhost:3000"
ENV = {
    "MFA_TOTP_ENABLED": "true",
    "MFA_TOTP_ISSUER": "Zipline: compared",
    "MFA_PASSKEYS_ENABLED": "true",
    "MFA_PASSKEYS_RP_ID": RP_ID,
    "MFA_PASSKEYS_ORIGIN": ORIGIN,
}
KIND = {"content-type": "application/json"}
PASSWORD = {"username": "admin", "password": "correct horse battery"}
SECRET = "JBSWY3DPEHPK3PXPJBSWY3DPEA"


def b64u(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def totp(secret, offset=0):
    key = base64.b32decode(secret + "=" * (-len(secret) % 8))
    mac = hmac.new(key, struct.pack(">Q", int(time.time()) // 30 + offset), hashlib.sha1).digest()
    at = mac[-1] & 15
    return f"{(struct.unpack('>I', mac[at:at + 4])[0] & 0x7fffffff) % 1000000:06d}"


def cbor(value):
    def head(major, n):
        if n < 24:
            return bytes([major << 5 | n])
        for extra, size in ((24, 1), (25, 2), (26, 4)):
            if n < 1 << 8 * size:
                return bytes([major << 5 | extra]) + n.to_bytes(size, "big")
        raise ValueError(n)

    if isinstance(value, int):
        return head(0, value) if value >= 0 else head(1, -1 - value)
    if isinstance(value, bytes):
        return head(2, len(value)) + value
    if isinstance(value, str):
        return head(3, len(value.encode())) + value.encode()
    if isinstance(value, list):
        return head(4, len(value)) + b"".join(map(cbor, value))
    return head(5, len(value)) + b"".join(cbor(k) + cbor(v) for k, v in value.items())


class Key:
    def __init__(self, alg):
        self.alg = alg
        self.credential = os.urandom(32)
        if alg == -8:
            self.private = ed25519.Ed25519PrivateKey.generate()
            raw = self.private.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
            self.cose = cbor({1: 1, 3: alg, -1: 6, -2: raw})
        elif alg == -257:
            self.private = rsa.generate_private_key(65537, 2048)
            numbers = self.private.public_key().public_numbers()
            self.cose = cbor({1: 3, 3: alg, -1: numbers.n.to_bytes(256, "big"), -2: b"\x01\x00\x01"})
        else:
            curve, size, crv = (ec.SECP256R1(), 32, 1) if alg == -7 else (ec.SECP384R1(), 48, 2)
            self.private = ec.generate_private_key(curve)
            numbers = self.private.public_key().public_numbers()
            self.cose = cbor({1: 2, 3: alg, -1: crv, -2: numbers.x.to_bytes(size, "big"),
                              -3: numbers.y.to_bytes(size, "big")})

    def sign(self, data):
        if self.alg == -8:
            return self.private.sign(data)
        if self.alg == -257:
            return self.private.sign(data, padding.PKCS1v15(), hashes.SHA256())
        return self.private.sign(data, ec.ECDSA(hashes.SHA384() if self.alg == -35 else hashes.SHA256()))


def client_data(kind, challenge, origin=ORIGIN):
    return json.dumps({"type": kind, "challenge": challenge, "origin": origin, "crossOrigin": False},
                      separators=(",", ":")).encode()


def authenticator_data(flags, counter, attested=b""):
    return hashlib.sha256(RP_ID.encode()).digest() + bytes([flags]) + struct.pack(">I", counter) + attested


def credential(key, response):
    return {"id": b64u(key.credential), "rawId": b64u(key.credential), "type": "public-key", "response": response,
            "clientExtensionResults": {}, "authenticatorAttachment": "platform"}


def registration(key, challenge, fmt="none", origin=ORIGIN, flags=0x45, transports=("internal",), spoil=False):
    data = client_data("webauthn.create", challenge, origin)
    attested = bytes(16) + struct.pack(">H", len(key.credential)) + key.credential + key.cose
    auth = authenticator_data(flags, 1, attested)
    statement = {}
    if fmt == "packed":
        signature = key.sign(auth + hashlib.sha256(data).digest())
        if spoil:
            signature = key.sign(b"something else")
        statement = {"alg": key.alg, "sig": signature}
    response = {"clientDataJSON": b64u(data),
                "attestationObject": b64u(cbor({"fmt": fmt, "attStmt": statement, "authData": auth}))}
    if transports is not None:
        response["transports"] = list(transports)
    return credential(key, response)


def assertion(key, challenge, counter, origin=ORIGIN, flags=0x05, spoil=False):
    data = client_data("webauthn.get", challenge, origin)
    auth = authenticator_data(flags, counter)
    signature = key.sign(auth + hashlib.sha256(data).digest())
    if spoil:
        signature = key.sign(b"something else")
    return credential(key, {"clientDataJSON": b64u(data), "authenticatorData": b64u(auth),
                            "signature": b64u(signature), "userHandle": b64u(b"someone")})


def view(side, status, headers, raw):
    answer = {"status": status}
    if headers.get("content-type", "").startswith("application/json") and raw:
        body = json.loads(raw)
        text = json.dumps(body)
        text = re.sub(r'"webAuthnUserID": "[^"]*"', '"webAuthnUserID": "USER"', text)
        answer["body"] = settle(json.loads(text), side, NoMock)
        if isinstance(answer["body"], dict) and answer["body"].get("code") == 1000:
            answer["body"] = 1000  # upstream also says which part the schema refused
    cookie = headers.get("set-cookie")
    if cookie:
        name, *attributes = [part.strip() for part in cookie.split(";")]
        answer["cookie"] = [name.split("=")[0]] + [a.split("=")[0] if a.startswith("Expires") else a for a in attributes]
    return answer


class NoMock:
    url = "http://no-mock.invalid"


def mfa_off(d):
    """With neither configured, as the other runs are."""
    admins = [Browser(side) for side in d.sides]
    for admin in admins:
        assert admin.request("POST", "/api/auth/login", json.dumps(PASSWORD), KIND)[0] == 200, admin.side.output()
    for label, method, path, body in (
            ("totp off", "GET", "/api/user/mfa/totp", None),
            ("totp off, enabling", "POST", "/api/user/mfa/totp", {"code": "123456", "secret": SECRET}),
            ("totp off, a bad body", "POST", "/api/user/mfa/totp", {"code": "1", "secret": SECRET}),
            ("totp off, disabling", "DELETE", "/api/user/mfa/totp", {"code": "123456"}),
            ("passkeys off", "GET", "/api/user/mfa/passkey", None),
            ("passkeys off, options", "GET", "/api/user/mfa/passkey/options", None),
            ("passkeys off, signing in", "GET", "/api/auth/webauthn/options", None),
            ("passkeys off, answering", "POST", "/api/auth/webauthn", {"response": {}})):
        data = None if body is None else json.dumps(body)
        d.compare(f"mfa: {label}: {method}",
                  *(view(a.side, *a.request(method, path, data, KIND if body is not None else None)) for a in admins))


def mfa(d):
    admins = [Browser(side) for side in d.sides]
    for admin in admins:
        assert admin.request("POST", "/api/setup", json.dumps(PASSWORD), KIND)[0] == 200, admin.side.output()
        assert admin.request("POST", "/api/auth/login", json.dumps(PASSWORD), KIND)[0] == 200, admin.side.output()

    def visit(label, browsers, method, path, body=None):
        """body: the same for both, or a function of the side's index."""
        answers, views = [], []
        for index, browser in enumerate(browsers):
            sent = body(index) if callable(body) else body
            data = sent if sent is None or isinstance(sent, str) else json.dumps(sent)
            answer = browser.request(method, path, data, KIND if sent is not None else None)
            answers.append(answer)
            views.append(view(browser.side, *answer))
        d.compare(f"mfa: {label}: {method}", *views)
        return answers

    def differs(label, browsers, method, path, body, ours, why):
        """A documented difference: ours answers `ours`, upstream something else."""
        statuses = [b.request(method, path, json.dumps(body), KIND)[0] for b in browsers]
        d.compared += 1
        if statuses[0] != ours:
            d.failures.append(f"mfa: {label}: rewrite answered {statuses[0]}, not {ours}")
        d.known.append(f"mfa: {label}: {why}" + ("" if statuses[0] != statuses[1] else " (now identical)"))

    def fresh():
        return [Browser(side) for side in d.sides]

    nobody = fresh()
    path = "/api/user/mfa/totp"

    # -------------------------------------------------------------- TOTP ----
    visit("totp signed out", nobody, "GET", path)
    visit("enabling signed out, a good body", nobody, "POST", path, {"code": "123456", "secret": SECRET})
    visit("enabling signed out, a bad body", nobody, "POST", path, {"secret": SECRET})
    enrolments = [json.loads(a.request("GET", path)[2]) for a in admins]
    d.compare("mfa: enrolment", *(
        [sorted(e), len(e["secret"]), re.fullmatch("[A-Z2-7]{26}", e["secret"]) is not None,
         e["qrcode"].startswith("data:image/")] for e in enrolments))
    for label, body in (
            ("no code", {"secret": SECRET}), ("a short code", {"code": "12345", "secret": SECRET}),
            ("a long code", {"code": "1234567", "secret": SECRET}), ("a number for a code", {"code": 123456, "secret": SECRET}),
            ("no secret", {"code": "123456"}), ("a number for a secret", {"code": "123456", "secret": 7})):
        visit(f"enabling: {label}", admins, "POST", path, body)
    visit("enabling: not an object", admins, "POST", path, "[1]")
    wrong = "000000" if totp(SECRET) != "000000" else "000001"
    visit("enabling: a wrong code", admins, "POST", path, {"code": wrong, "secret": SECRET})
    visit("enabling: an old code", admins, "POST", path, {"code": totp(SECRET, -3), "secret": SECRET})
    differs("enabling: letters for a code", admins, "POST", path, {"code": "abcdef", "secret": SECRET}, 400,
            "upstream's library throws on a code that is not digits (500)")
    differs("enabling: a short secret", admins, "POST", path, {"code": "123456", "secret": "JBSWY3DPEHPK3PXP"}, 400,
            "upstream's library throws on a secret under 16 bytes (500)")
    differs("enabling: a secret that is not base32", admins, "POST", path, {"code": "123456", "secret": "0" * 26}, 400,
            "upstream's library throws on a secret that is not base32 (500)")
    visit("disabling what is not on", admins, "DELETE", path, {"code": "123456"})
    visit("enabling", admins, "POST", path, lambda i: {"code": totp(SECRET, -1), "secret": SECRET})
    d.rows("mfa: totp stored", 'SELECT "totpSecret" FROM "User" ORDER BY username')
    visit("enabled", admins, "GET", path)
    visit("enabling again", admins, "POST", path, {"code": totp(SECRET), "secret": SECRET})
    visit("the user", admins, "GET", "/api/user")
    visitors = fresh()
    visit("signing in without a code", visitors, "POST", "/api/auth/login", PASSWORD)
    visit("signing in with a wrong code", visitors, "POST", "/api/auth/login", {**PASSWORD, "code": wrong})
    visit("signing in with a code", visitors, "POST", "/api/auth/login", lambda i: {**PASSWORD, "code": totp(SECRET)})
    visit("disabling: no code", admins, "DELETE", path, {})
    visit("disabling: a wrong code", admins, "DELETE", path, {"code": wrong})
    visit("disabling", admins, "DELETE", path, lambda i: {"code": totp(SECRET, 1)})
    d.rows("mfa: totp gone", 'SELECT "totpSecret" FROM "User" ORDER BY username')

    # ---------------------------------------------------------- passkeys ----
    listing, options_path = "/api/user/mfa/passkey", "/api/user/mfa/passkey/options"
    visit("passkeys signed out", nobody, "GET", listing)
    visit("options signed out", nobody, "GET", options_path)
    visit("no passkeys yet", admins, "GET", listing)

    def register_options(label):
        found = []
        for browser in admins:
            first = json.loads(browser.request("GET", options_path)[2])
            again = json.loads(browser.request("GET", options_path)[2])
            assert first == again, f"{browser.side.name}: other options the second time"
            found.append(first)
        shown = []
        for browser, options in zip(admins, found):
            copy = json.loads(json.dumps(options))
            copy["challenge"] = len(copy["challenge"])
            copy["user"]["id"] = len(copy["user"]["id"])
            # upstream also offers ML-DSA-44, which is not verified here
            copy["pubKeyCredParams"] = [p for p in copy["pubKeyCredParams"] if p["alg"] != -48]
            shown.append(copy)
        d.compare(f"mfa: {label}", *shown)
        return found

    def register(label, key, name, **changes):
        options = register_options(f"{label}: options")
        return visit(label, admins, "POST", listing, lambda i: {
            "response": registration(key, options[i]["challenge"], **changes), "name": name})

    key = Key(-7)
    visit("registering: no name", admins, "POST", listing, {"response": {}})
    visit("registering: an empty name", admins, "POST", listing, {"response": {}, "name": "  "})
    visit("registering: no options", admins, "POST", listing, {"response": {}, "name": "x"})
    register_options("first options")
    visit("registering: nonsense", admins, "POST", listing, {"response": {"id": "x"}, "name": "x"})
    visit("registering: the challenge is spent", admins, "POST", listing, {"response": {}, "name": "x"})
    register_options("options again")
    visit("registering: no response", admins, "POST", listing, {"name": "x"})
    register("registering: another origin", key, "x", origin="http://localhost:3001")
    register("registering: no user verification", key, "x", flags=0x41)
    register("registering: a bad attestation signature", key, "x", fmt="packed", spoil=True)
    register("registering", key, "  laptop  ", fmt="packed")
    register("registering without transports", Key(-8), "phone", transports=None)
    keys = {"laptop": key}
    for name, alg, fmt in (("ed", -8, "packed"), ("p384", -35, "packed"), ("rsa", -257, "none"), ("usb", -257, "packed")):
        keys[name] = Key(alg)
        register(f"registering {name}", keys[name], name, fmt=fmt, transports=("usb", "nfc"))
    d.rows("mfa: passkeys stored",
           'SELECT name, (reg->\'webauthn\') - \'webAuthnUserID\' - \'publicKey\' - \'id\', '
           'length(reg->\'webauthn\'->>\'publicKey\') > 40 FROM "UserPasskey" ORDER BY name')
    d.compare("mfa: the keys themselves", *(
        side.sql('SELECT name, reg->\'webauthn\'->>\'publicKey\', reg->\'webauthn\'->>\'id\' '
                 'FROM "UserPasskey" WHERE name <> \'phone\' ORDER BY name') for side in d.sides))
    visit("the passkeys", admins, "GET", listing)
    visit("the user with passkeys", admins, "GET", "/api/user")
    register_options("options that exclude them")

    # -------------------------------------------------------- signing in ----
    start = "/api/auth/webauthn/options"
    finish = "/api/auth/webauthn"

    def signing_options(label, browsers):
        answers = [b.request("GET", start) for b in browsers]
        shown = []
        for browser, (status, headers, raw) in zip(browsers, answers):
            body = json.loads(raw)
            body["id"] = re.sub("[A-Za-z0-9]", "x", body["id"])[:10]
            body["options"]["challenge"] = len(body["options"]["challenge"])
            seen = view(browser.side, status, {k: v for k, v in headers.items() if k == "set-cookie"}, b"")
            shown.append([status, body, seen.get("cookie")])
        d.compare(f"mfa: {label}: options", *shown)
        return [json.loads(raw) for _, _, raw in answers]

    visit("answering without a cookie", fresh(), "POST", finish, {"response": {}})
    visitors = fresh()
    options = signing_options("first", visitors)
    for browser, first in zip(visitors, options):
        assert json.loads(browser.request("GET", start)[2]) == first, f"{browser.side.name}: other options"
    visit("answering with nothing", visitors, "POST", finish, {})
    visit("answering with null", visitors, "POST", finish, {"response": None})
    visit("answering with an unknown credential", visitors, "POST", finish,
          lambda i: {"response": assertion(Key(-7), options[i]["options"]["challenge"], 5)})
    visit("answering with another origin", visitors, "POST", finish,
          lambda i: {"response": assertion(key, options[i]["options"]["challenge"], 5, origin="http://evil.example")})
    visit("the challenge is spent", visitors, "POST", finish,
          lambda i: {"response": assertion(key, options[i]["options"]["challenge"], 5)})

    def sign_in(label, signer, counter, browsers=None, **changes):
        browsers = browsers or fresh()
        given = signing_options(label, browsers)
        visit(label, browsers, "POST", finish,
              lambda i: {"response": assertion(signer, given[i]["options"]["challenge"], counter, **changes)})
        return browsers

    sign_in("a bad signature", key, 5, spoil=True)
    sign_in("no user presence", key, 5, flags=0x04)
    signed = sign_in("signing in", key, 5)
    visit("signed in", signed, "GET", "/api/user")
    d.rows("mfa: the counter", 'SELECT name, reg->\'webauthn\'->>\'counter\' FROM "UserPasskey" ORDER BY name')
    sign_in("a counter replayed", key, 5)
    sign_in("a counter behind", key, 2)
    sign_in("a counter ahead", key, 6)
    for name, signer in keys.items():
        if name != "laptop":
            sign_in(f"signing in with {name}", signer, 9)
    d.rows("mfa: sessions", 'SELECT count(*) FROM "UserSession"')

    # ----------------------------------------------------------- removing ----
    visit("removing: no id", admins, "DELETE", listing, {})
    visit("removing: a stranger's", admins, "DELETE", listing, {"id": "nothing"})
    ids = [side.sql('SELECT id FROM "UserPasskey" WHERE name = \'laptop\'') for side in d.sides]
    visit("removing", admins, "DELETE", listing, lambda i: {"id": ids[i]})
    visit("removing again", admins, "DELETE", listing, lambda i: {"id": ids[i]})
    sign_in("a removed passkey", key, 50)

    # a registration from before the format changed
    for side in d.sides:
        side.sql('UPDATE "UserPasskey" SET reg = \'{"webauthn":{"id":"' + b64u(keys["ed"].credential) +
                 '"}}\' WHERE name = \'ed\'')
    sign_in("an unreadable registration", keys["ed"], 20)
    # upstream keeps the options it made before the changes; spend them
    visit("spending the options", admins, "POST", listing, {"response": {}, "name": "x"})
    register_options("options skip an unreadable one")
