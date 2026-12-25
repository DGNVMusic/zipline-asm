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
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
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


def p256():
    order = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551
    uncompressed = (serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    scalars = [1, 2, 3, order - 1, order - 2] + [RANDOM.randrange(1, order) for _ in range(150)]
    for n, value in enumerate(scalars):
        key = ec.derive_private_key(value, ec.SECP256R1())
        scalar = value.to_bytes(32, "big")
        check(f"p256 public {n}", run("K", scalar), key.public_key().public_bytes(*uncompressed))
        peer = ec.generate_private_key(ec.SECP256R1()).public_key()
        check(f"p256 exchange {n}", run("k", scalar, peer.public_bytes(*uncompressed)),
              key.exchange(ec.ECDH(), peer))
    for value in (0, order, order + 1, 2 ** 256 - 1):
        check(f"p256 scalar out of range {value:x}", run("K", value.to_bytes(32, "big")), None)
    good = ec.generate_private_key(ec.SECP256R1()).public_key().public_bytes(*uncompressed)
    one = (1).to_bytes(32, "big")
    off_curve = good[:64] + bytes([good[64] ^ 1])
    for bad in (off_curve, good[:64], good + b"\0", b"\x02" + good[1:33], bytes(65),
                b"\x04" + b"\xff" * 64):
        check(f"p256 bad point {bad[:4].hex()}", run("k", one, bad), None)
    if VECTORS:
        for _, test in vectors("ecdh_secp256r1_ecpoint_test"):
            scalar = int(test["private"], 16).to_bytes(32, "big")
            point = bytes.fromhex(test["public"])
            got = run("k", scalar, point)
            if test["result"] == "valid":
                check(f"wycheproof p256 {test['tcId']}", got, bytes.fromhex(test["shared"]))
            elif test["result"] == "invalid":
                check(f"wycheproof p256 {test['tcId']}", got, None)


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


def signatures():
    hashes_by_name = {"SHA-256": (b"2", hashes.SHA256()), "SHA-384": (b"3", hashes.SHA384()),
                      "SHA-512": (b"5", hashes.SHA512())}
    none = serialization.NoEncryption()
    # freshly made keys, so that signing is the other implementation's
    for curve, letter in ((ec.SECP256R1(), b"2"), (ec.SECP384R1(), b"3")):
        for n in range(24):
            key = ec.generate_private_key(curve)
            public = key.public_key().public_bytes(
                serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
            identifier, algorithm = list(hashes_by_name.values())[n % 3]
            message = RANDOM.randbytes(n * 7)
            signature = key.sign(message, ec.ECDSA(algorithm))
            name = f"ecdsa {curve.name} {n}"
            check(name, run("V", identifier, letter, public, message, signature), b"")
            check(f"{name} other message", run("V", identifier, letter, public, message + b"x", signature), None)
    for bits in (2048, 3072, 4096, 8192):
        key = rsa.generate_private_key(public_exponent=65537, key_size=bits)
        numbers = key.public_key().public_numbers()
        n = numbers.n.to_bytes(bits // 8, "big")
        e = numbers.e.to_bytes(3, "big")
        for identifier, algorithm in hashes_by_name.values():
            message = RANDOM.randbytes(100)
            zero = struct.pack("<I", 0)
            signature = key.sign(message, padding.PKCS1v15(), algorithm)
            check(f"pkcs1 {bits}", run("R", identifier, b"1", n, e, message, signature, zero), b"")
            check(f"pkcs1 {bits} bad", run("R", identifier, b"1", n, e, message + b"x", signature, zero), None)
            for salt in (0, algorithm.digest_size, bits // 8 - algorithm.digest_size - 2):
                pss = padding.PSS(mgf=padding.MGF1(algorithm), salt_length=salt)
                signature = key.sign(message, pss, algorithm)
                length = struct.pack("<I", salt)
                check(f"pss {bits} {salt}", run("R", identifier, b"P", n, e, message, signature, length), b"")
                check(f"pss {bits} {salt} bad",
                      run("R", identifier, b"P", n, e, message + b"x", signature, length), None)
    if not VECTORS:
        return
    for name in ("ecdsa_secp256r1_sha256", "ecdsa_secp256r1_sha512", "ecdsa_secp384r1_sha384",
                 "ecdsa_secp384r1_sha256"):
        for group, test in vectors(name + "_test"):
            public = bytes.fromhex(group["publicKey"]["uncompressed"])
            letter = b"2" if "256r1" in name else b"3"
            got = run("V", hashes_by_name[group["sha"]][0], letter, public, bytes.fromhex(test["msg"]),
                      bytes.fromhex(test["sig"]))
            check(f"wycheproof {name} {test['tcId']} {test['comment']}", got is not None, test["result"] == "valid")
    for name, scheme in (("rsa_signature_2048_sha256", b"1"), ("rsa_signature_3072_sha384", b"1"),
                         ("rsa_signature_4096_sha512", b"1"), ("rsa_signature_8192_sha256", b"1"),
                         ("rsa_pss_2048_sha256_mgf1_32", b"P"), ("rsa_pss_3072_sha256_mgf1_32", b"P"),
                         ("rsa_pss_4096_sha512_mgf1_64", b"P")):
        for group, test in vectors(name + "_test"):
            key = group["publicKey"]
            got = run("R", hashes_by_name[group["sha"]][0], scheme, bytes.fromhex(key["modulus"]),
                      bytes.fromhex(key["publicExponent"]), bytes.fromhex(test["msg"]), bytes.fromhex(test["sig"]),
                      struct.pack("<I", group.get("sLen", 0)))
            # "acceptable" marks encodings a verifier may refuse; this one does
            check(f"wycheproof {name} {test['tcId']} {test['comment']}", got is not None, test["result"] == "valid")


x25519()
p256()
chacha20_poly1305()
signatures()

for failure in failures[:20]:
    print("FAIL", failure)
if failures:
    print(f"TLS crypto differential tests FAILED ({len(failures)} of {checks})")
    sys.exit(1)
print(f"TLS crypto differential tests passed ({checks} checks)" + ("" if VECTORS else ", without Wycheproof"))
