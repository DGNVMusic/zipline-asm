"""Writes tests/unit/certs.inc: small certificate hierarchies, each with what
verifying it has to answer. Made with the `cryptography` package, an
independent implementation. Run again only to change the cases:

    python3 -I tests/unit/gen_certs.py tests/unit/certs.inc
"""

import datetime
import ipaddress
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

UTC = datetime.timezone.utc
NOW = datetime.datetime(2030, 1, 1, tzinfo=UTC)
LONG = (datetime.datetime(2020, 1, 1, tzinfo=UTC), datetime.datetime(2120, 1, 1, tzinfo=UTC))
PAST = (datetime.datetime(2001, 1, 1, tzinfo=UTC), datetime.datetime(2002, 1, 1, tzinfo=UTC))
FUTURE = (datetime.datetime(2090, 1, 1, tzinfo=UTC), datetime.datetime(2091, 1, 1, tzinfo=UTC))


def new_key(kind="p256"):
    if kind == "rsa":
        return rsa.generate_private_key(65537, 2048)
    return ec.generate_private_key(ec.SECP384R1() if kind == "p384" else ec.SECP256R1())


class Authority:
    def __init__(self, name, key, cert):
        self.name, self.key, self.cert = name, key, cert


def certificate(common_name, issuer=None, *, key="p256", dates=LONG, ca=False, path=None, names=(),
                eku=None, usage=True, constraints=None, extra=None, digest=None, pss=False, basic=True):
    private = new_key(key)
    name = x509.Name([x509.NameAttribute(NameOID.ORGANIZATION_NAME, "zipline-asm test"),
                      x509.NameAttribute(NameOID.COMMON_NAME, common_name)])
    signer = issuer.key if issuer else private
    builder = (x509.CertificateBuilder()
               .subject_name(name)
               .issuer_name(issuer.name if issuer else name)
               .public_key(private.public_key())
               .serial_number(x509.random_serial_number())
               .not_valid_before(dates[0])
               .not_valid_after(dates[1]))
    if basic:
        builder = builder.add_extension(x509.BasicConstraints(ca=ca, path_length=path), critical=True)
    if usage:
        builder = builder.add_extension(x509.KeyUsage(
            digital_signature=not ca, content_commitment=False, key_encipherment=False, data_encipherment=False,
            key_agreement=False, key_cert_sign=ca, crl_sign=ca, encipher_only=False, decipher_only=False),
            critical=True)
    if names:
        general = []
        for item in names:
            try:
                general.append(x509.IPAddress(ipaddress.ip_address(item)))
            except ValueError:
                general.append(x509.DNSName(item))
        builder = builder.add_extension(x509.SubjectAlternativeName(general), critical=False)
    if eku:
        builder = builder.add_extension(x509.ExtendedKeyUsage(eku), critical=False)
    if constraints:
        builder = builder.add_extension(x509.NameConstraints(*constraints), critical=True)
    if extra:
        builder = builder.add_extension(x509.UnrecognizedExtension(x509.ObjectIdentifier("1.3.6.1.4.1.99999.1"),
                                                                   b"\x05\x00"), critical=extra == "critical")
    if digest is None:
        digest = hashes.SHA384() if isinstance(signer, ec.EllipticCurvePrivateKey) \
            and signer.curve.key_size == 384 else hashes.SHA256()
    if pss:
        cert = builder.sign(signer, digest,
                            rsa_padding=padding.PSS(mgf=padding.MGF1(digest), salt_length=digest.digest_size))
    else:
        cert = builder.sign(signer, digest)
    return Authority(name, private, cert)


certs = {}
cases = []


def add(label, authority):
    certs[label] = authority.cert.public_bytes(serialization.Encoding.DER)
    return authority


def case(chain, store, host, expected):
    cases.append((chain, store, host, expected))


SERVER = [ExtendedKeyUsageOID.SERVER_AUTH]

root = add("root", certificate("root", key="rsa", ca=True))
other = add("other_root", certificate("root", key="rsa", ca=True))        # the same name, another key
inter = add("inter", certificate("intermediate", root, ca=True, path=0, eku=SERVER))
leaf = add("leaf", certificate("leaf", inter, names=["www.example.test", "*.wild.example.test", "10.1.2.3"],
                               eku=SERVER))

good = ["leaf", "inter"]
case(good, ["root"], "www.example.test", "XE_OK")
case(good, ["root"], "WWW.Example.TEST.", "XE_OK")
case(good + ["root"], ["root"], "www.example.test", "XE_OK")
case(good, ["other_root", "root"], "www.example.test", "XE_OK")
case(good, ["root"], "example.test", "XE_HOST")
case(good, ["root"], "www.example.test.evil", "XE_HOST")
case(good, ["root"], "a.wild.example.test", "XE_OK")
case(good, ["root"], "a.b.wild.example.test", "XE_HOST")
case(good, ["root"], "wild.example.test", "XE_HOST")
case(good, ["root"], ".wild.example.test", "XE_HOST")
case(good, ["root"], "10.1.2.3", "XE_OK")
case(good, ["root"], "10.1.2.4", "XE_HOST")
case(good, ["other_root"], "www.example.test", "XE_SIGNATURE")
case(good, [], "www.example.test", "XE_UNTRUSTED")
case(good + ["root"], [], "www.example.test", "XE_UNTRUSTED")
case(["leaf"], ["root"], "www.example.test", "XE_UNTRUSTED")

add("leaf_old", certificate("old", inter, names=["a.test"], dates=PAST))
add("leaf_new", certificate("new", inter, names=["a.test"], dates=FUTURE))
case(["leaf_old", "inter"], ["root"], "a.test", "XE_EXPIRED")
case(["leaf_new", "inter"], ["root"], "a.test", "XE_EARLY")

old_inter = add("inter_old", certificate("old intermediate", root, ca=True, dates=PAST))
add("under_old", certificate("under old", old_inter, names=["a.test"]))
case(["under_old", "inter_old"], ["root"], "a.test", "XE_EXPIRED")

old_root = add("root_old", certificate("old root", ca=True, dates=PAST))
add("under_old_root", certificate("under old root", old_root, names=["a.test"]))
case(["under_old_root"], ["root_old"], "a.test", "XE_EXPIRED")

not_ca = add("not_ca", certificate("not a ca", root, ca=False, usage=False))
add("under_not_ca", certificate("forged", not_ca, names=["a.test"]))
case(["under_not_ca", "not_ca"], ["root"], "a.test", "XE_NOT_CA")
no_basic = add("no_basic", certificate("no constraints", root, basic=False, usage=False))
add("under_no_basic", certificate("forged too", no_basic, names=["a.test"]))
case(["under_no_basic", "no_basic"], ["root"], "a.test", "XE_NOT_CA")

# a path length of 0 allows no intermediate below it
deeper = add("deeper", certificate("deeper", inter, ca=True))
add("deep_leaf", certificate("deep", deeper, names=["a.test"]))
case(["deep_leaf", "deeper", "inter"], ["root"], "a.test", "XE_NOT_CA")

add("leaf_client", certificate("client only", inter, names=["a.test"], eku=[ExtendedKeyUsageOID.CLIENT_AUTH]))
case(["leaf_client", "inter"], ["root"], "a.test", "XE_PURPOSE")
add("leaf_critical", certificate("critical", inter, names=["a.test"], extra="critical"))
case(["leaf_critical", "inter"], ["root"], "a.test", "XE_CRITICAL")
add("leaf_extra", certificate("extra", inter, names=["a.test"], extra="ignorable"))
case(["leaf_extra", "inter"], ["root"], "a.test", "XE_OK")

fenced = add("fenced", certificate("fenced", root, ca=True, constraints=(
    [x509.DNSName("corp.test"), x509.IPAddress(ipaddress.ip_network("10.0.0.0/8"))],
    [x509.DNSName("secret.corp.test")])))
add("inside", certificate("inside", fenced, names=["a.corp.test", "corp.test", "10.9.9.9"]))
add("outside", certificate("outside", fenced, names=["a.corp.test", "elsewhere.test"]))
add("excluded", certificate("excluded", fenced, names=["x.secret.corp.test"]))
add("outside_ip", certificate("outside ip", fenced, names=["192.168.0.1"]))
add("lookalike", certificate("lookalike", fenced, names=["evilcorp.test"]))
case(["inside", "fenced"], ["root"], "a.corp.test", "XE_OK")
case(["outside", "fenced"], ["root"], "a.corp.test", "XE_NAMES")
case(["excluded", "fenced"], ["root"], "x.secret.corp.test", "XE_NAMES")
case(["outside_ip", "fenced"], ["root"], "192.168.0.1", "XE_NAMES")
case(["lookalike", "fenced"], ["root"], "evilcorp.test", "XE_NAMES")

tampered = bytearray(certs["leaf"])
tampered[-5] ^= 1
certs["tampered"] = bytes(tampered)
case(["tampered", "inter"], ["root"], "www.example.test", "XE_SIGNATURE")

add("self", certificate("self signed", names=["self.test"]))
case(["self"], ["self"], "self.test", "XE_OK")
case(["self"], ["root"], "self.test", "XE_UNTRUSTED")

# P-384 under P-384 under RSA-PSS
root384 = add("root_pss", certificate("pss root", key="rsa", ca=True, pss=True, digest=hashes.SHA384()))
inter384 = add("inter384", certificate("p384", root384, key="p384", ca=True, pss=True, digest=hashes.SHA384()))
add("leaf384", certificate("leaf384", inter384, key="rsa", names=["p384.test"]))
case(["leaf384", "inter384"], ["root_pss"], "p384.test", "XE_OK")
add("leaf512", certificate("leaf512", inter384, names=["p384.test"], digest=hashes.SHA512()))
case(["leaf512", "inter384"], ["root_pss"], "p384.test", "XE_OK")

# garbage among the intermediates is passed over, a garbage leaf is not
certs["garbage"] = b"\x30\x03\x02\x01\x05"
case(["leaf", "garbage", "inter"], ["root"], "www.example.test", "XE_OK")
case(["garbage", "inter"], ["root"], "www.example.test", "XE_PARSE")

out = ["; Generated by gen_certs.py. Do not edit.", ""]


def data(name, value):
    out.append(f"{name}:")
    for i in range(0, len(value), 20):
        out.append("    db " + ",".join(str(b) for b in value[i:i + 20]))
    out.append(f"{name}_len equ $ - {name}")


for label, der in certs.items():
    data(f"crt_{label}", der)
for label in sorted({name for _, store, _, _ in cases for name in store}):
    pem = x509.load_der_x509_certificate(certs[label]).public_bytes(serialization.Encoding.PEM)
    data(f"pem_{label}", pem)

table = []
for n, (chain, store, host, expected) in enumerate(cases):
    out.append(f'host{n}: db "{host}"')
    out.append(f"host{n}_len equ $ - host{n}")
    out.append("align 8")
    out.append(f"chain{n}: dq " + ", ".join(f"crt_{label}, crt_{label}_len" for label in chain))
    pems = ", ".join(f"pem_{label}, pem_{label}_len" for label in store)
    out.append(f"store{n}: dq {pems + ', ' if pems else ''}0, 0")
    table.append(f"    dq chain{n}, {len(chain)}, store{n}, host{n}, host{n}_len, {expected}")

out += ["", "align 8", "chain_cases:"] + table + [f"CHAIN_CASES equ {len(cases)}",
                                                  f"CHAIN_NOW equ {int(NOW.timestamp())}", ""]
with open(sys.argv[1], "w", newline="\n") as f:
    f.write("\n".join(out))
print(f"{len(cases)} cases")
