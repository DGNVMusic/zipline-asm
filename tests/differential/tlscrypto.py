"""The primitives behind TLS against an independent implementation (the
`cryptography` package), and against Project Wycheproof's vectors when
WYCHEPROOF names a directory holding its testvectors_v1 JSON files.

    python3 -I tests/differential/tlscrypto.py build/cryptool
"""

import json
import os
import random
import struct
import subprocess
import sys

try:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
except ImportError:
    print("TLS crypto differential tests SKIPPED: need the python cryptography package")
    sys.exit(0)

TOOL = os.path.abspath(sys.argv[1])
VECTORS = os.environ.get("WYCHEPROOF")
RANDOM = random.Random(20261224)

checks = 0
failures = []


def run(op, *fields):
    """One cryptool operation; None when it reported an error."""
    data = op.encode()
    for field in fields:
        data += struct.pack("<I", len(field)) + field
    result = subprocess.run([TOOL], input=data, capture_output=True)
    if result.returncode < 0:
        raise AssertionError(f"cryptool died with signal {-result.returncode} on {op}")
    return result.stdout if result.returncode == 0 else None


def check(name, actual, expected):
    global checks
    checks += 1
    if actual != expected:
        failures.append(f"{name}: got {actual!r:.80}, expected {expected!r:.80}")


def vectors(name):
    path = os.path.join(VECTORS, name + ".json")
    with open(path) as f:
        for group in json.load(f)["testGroups"]:
            for test in group["tests"]:
                yield group, test


def x25519():
    for n in range(200):
        scalar = RANDOM.randbytes(32)
        key = X25519PrivateKey.from_private_bytes(scalar)
        peer = X25519PrivateKey.from_private_bytes(RANDOM.randbytes(32)).public_key()
        point = peer.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        check(f"x25519 exchange {n}", run("X", scalar, point), key.exchange(peer))
        # any 32 bytes are a point, on the curve or on its twist
        point = RANDOM.randbytes(32)
        try:
            want = key.exchange(X25519PublicKey.from_public_bytes(point))
        except ValueError:
            want = None
        check(f"x25519 random point {n}", run("X", scalar, point), want)
    if VECTORS:
        for _, test in vectors("x25519_test"):
            shared = bytes.fromhex(test["shared"])
            want = None if shared == bytes(32) else shared
            got = run("X", bytes.fromhex(test["private"]), bytes.fromhex(test["public"]))
            check(f"wycheproof x25519 {test['tcId']}", got, want)


def chacha20_poly1305():
    sizes = [0, 1, 15, 16, 17, 63, 64, 65, 127, 128, 129, 1000, 16384, 16385, 100000]
    for size in sizes:
        for aad_size in (0, 5, 13, 16, 40):
            key, nonce = RANDOM.randbytes(32), RANDOM.randbytes(12)
            aad, message = RANDOM.randbytes(aad_size), RANDOM.randbytes(size)
            sealed = ChaCha20Poly1305(key).encrypt(nonce, message, aad)
            name = f"chacha20-poly1305 {size}+{aad_size}"
            check(f"{name} seal", run("S", key, nonce, aad, message), sealed)
            check(f"{name} open", run("O", key, nonce, aad, sealed), message)
            bad = bytearray(sealed)
            bad[RANDOM.randrange(len(bad))] ^= 1
            check(f"{name} forged", run("O", key, nonce, aad, bytes(bad)), None)
    if VECTORS:
        for group, test in vectors("chacha20_poly1305_test"):
            if group["ivSize"] != 96:
                continue
            key, nonce, aad, message = (bytes.fromhex(test[k]) for k in ("key", "iv", "aad", "msg"))
            sealed = bytes.fromhex(test["ct"] + test["tag"])
            want = message if test["result"] == "valid" else None
            check(f"wycheproof chacha {test['tcId']}", run("O", key, nonce, aad, sealed), want)


x25519()
chacha20_poly1305()

for failure in failures[:20]:
    print("FAIL", failure)
if failures:
    print(f"TLS crypto differential tests FAILED ({len(failures)} of {checks})")
    sys.exit(1)
print(f"TLS crypto differential tests passed ({checks} checks)" + ("" if VECTORS else ", without Wycheproof"))
