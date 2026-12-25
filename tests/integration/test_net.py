"""The outgoing network code, driven through build/nettool against servers that
run in this process: no outside network is used.

    python3 -I tests/integration/test_net.py build/nettool
"""

import datetime
import hashlib
import ipaddress
import os
import random
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

TOOL = os.path.abspath(sys.argv.pop(1))


def tool(*args, env=None, timeout=60, **kwargs):
    result = subprocess.run([TOOL, *map(str, args)], capture_output=True, timeout=timeout,
                            env={**os.environ, **(env or {})}, **kwargs)
    if result.returncode < 0:
        raise AssertionError(f"nettool died with signal {-result.returncode}")
    return result


def encode_name(name):
    return b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0"


class MockDns:
    """Answers from a table: name -> list of addresses, or a behaviour."""

    def __init__(self, table):
        self.table = table
        self.asked = []
        # both protocols on one port: the port free for UDP may be taken for TCP
        for attempt in range(20):
            self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            self.udp.bind(("127.0.0.1", 0))
            self.port = self.udp.getsockname()[1]
            self.tcp = socket.socket()
            self.tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                self.tcp.bind(("127.0.0.1", self.port))
                break
            except OSError:
                self.udp.close()
                self.tcp.close()
                if attempt == 19:
                    raise
        self.tcp.listen()
        for target in (self.serve_udp, self.serve_tcp):
            threading.Thread(target=target, daemon=True).start()

    def answer(self, query, tcp):
        ident = query[:2]
        end = query.index(b"\0", 12)
        labels, position = [], 12
        while position < end:
            labels.append(query[position + 1:position + 1 + query[position]].decode())
            position += 1 + query[position]
        name = ".".join(labels).lower()
        question = query[12:end + 5]
        self.asked.append(name)
        entry = self.table.get(name)

        def reply(flags, records=(), question=question, ident=ident):
            return ident + struct.pack(">HHHHH", flags, 1, len(records), 0, 0) + question + b"".join(records)

        def record(kind, data, owner=b"\xc0\x0c"):
            return owner + struct.pack(">HHIH", kind, 1, 60, len(data)) + data

        if entry is None:
            return [reply(0x8183)]                                   # no such name
        if entry == "silent":
            return []
        if entry == "servfail":
            return [reply(0x8182)]
        if entry == "truncated" and not tcp:
            return [reply(0x8380)]
        if entry == "truncated":
            entry = ["10.0.0.99"]
        if entry == "spoofed":
            wrong_id = bytes([ident[0] ^ 1, ident[1]])
            other = encode_name("other.test") + b"\0\1\0\1"
            return [reply(0x8180, [record(1, socket.inet_aton("6.6.6.6"))], ident=wrong_id),
                    reply(0x8180, [record(1, socket.inet_aton("6.6.6.6"))], question=other),
                    reply(0x8180, [record(1, socket.inet_aton("10.0.0.7"))])]
        if entry == "alias":
            return [reply(0x8180, [record(5, encode_name("real.test")),
                                   record(28, bytes(16)),
                                   record(1, socket.inet_aton("10.0.0.8"), encode_name("real.test"))])]
        if entry == "overrun":
            return [reply(0x8180, [b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 60, 400) + b"\1\2\3\4"])]
        return [reply(0x8180, [record(1, socket.inet_aton(a)) for a in entry])]

    def serve_udp(self):
        while True:
            try:
                query, peer = self.udp.recvfrom(4096)
            except OSError:
                return
            for packet in self.answer(query, False):
                self.udp.sendto(packet, peer)

    def serve_tcp(self):
        while True:
            try:
                connection, _ = self.tcp.accept()
            except OSError:
                return
            with connection:
                data = connection.recv(4096)
                for packet in self.answer(data[2:], True):
                    connection.sendall(struct.pack(">H", len(packet)) + packet)

    def close(self):
        self.udp.close()
        self.tcp.close()


class Dns(unittest.TestCase):
    TABLE = {
        "plain.test": ["10.0.0.1", "10.0.0.2"],
        "short.cluster.test": ["10.0.0.3"],
        "db": ["10.0.0.4"],
        "a.b.cluster.test": ["10.0.0.5"],
        "a.b": ["10.0.0.6"],
        "quiet.test": "silent",
        "broken.test": "servfail",
        "big.test": "truncated",
        "spoof.test": "spoofed",
        "alias.test": "alias",
        "overrun.test": "overrun",
    }

    @classmethod
    def setUpClass(cls):
        cls.server = MockDns(cls.TABLE)
        cls.directory = tempfile.TemporaryDirectory()
        cls.hosts = cls.write("hosts", "# comment\n10.9.0.1\tfrom-hosts other-name # 10.9.0.2 nothere\n"
                                       "::1 v6only\nbad line\n127.0.0.1 localhost\n")
        cls.resolv = cls.write("resolv", "; comment\nnameserver ::1\nnameserver 127.0.0.1\n"
                                         "search cluster.test other.test\n")
        cls.dotted = cls.write("dotted", "nameserver 127.0.0.1\nsearch cluster.test\noptions timeout:1 ndots:3\n")

    @classmethod
    def tearDownClass(cls):
        cls.server.close()
        cls.directory.cleanup()

    @classmethod
    def write(cls, name, text):
        path = os.path.join(cls.directory.name, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    def resolve(self, name, resolv=None):
        self.server.asked.clear()
        result = tool("resolve", name, self.hosts, resolv or self.resolv, self.server.port)
        return result.stdout.decode().strip()

    def test_literals_and_hosts_need_no_server(self):
        for name, address in (("192.168.1.20", "192.168.1.20"), ("from-hosts", "10.9.0.1"),
                              ("OTHER-NAME", "10.9.0.1"), ("localhost", "127.0.0.1")):
            self.assertEqual(self.resolve(name), address, name)
            self.assertEqual(self.server.asked, [], name)

    def test_answers(self):
        self.assertEqual(self.resolve("plain.test"), "10.0.0.1")
        self.assertEqual(self.resolve("PLAIN.test."), "10.0.0.1")
        self.assertEqual(self.resolve("alias.test"), "10.0.0.8")
        self.assertEqual(self.resolve("big.test"), "10.0.0.99")

    def test_search_list(self):
        self.assertEqual(self.resolve("db"), "10.0.0.4")           # the bare name, after the suffixes
        self.assertEqual(self.server.asked, ["db.cluster.test", "db.other.test", "db"])
        self.assertEqual(self.resolve("short"), "10.0.0.3")
        self.assertEqual(self.server.asked, ["short.cluster.test"])
        self.assertEqual(self.resolve("a.b"), "10.0.0.6")          # a dot: tried as it is first
        self.assertEqual(self.resolve("a.b", self.dotted), "10.0.0.5")

    def test_failures(self):
        self.assertEqual(self.resolve("missing.test"), "error 2")
        self.assertEqual(self.resolve("broken.test"), "error 5")
        self.assertEqual(self.resolve("overrun.test"), "error 5")
        for bad in ("", "a..b", "bad name", "x" * 64 + ".test", "a." * 200):
            self.assertEqual(self.resolve(bad), "error 22", bad)

    def test_silence_times_out(self):
        self.assertEqual(self.resolve("quiet.test"), "error 110")
        self.assertEqual(self.server.asked, ["quiet.test", "quiet.test"])

    def test_answers_to_other_questions_are_ignored(self):
        self.assertEqual(self.resolve("spoof.test"), "10.0.0.7")


class Pki:
    """A throwaway certificate authority and server certificates."""

    def __init__(self, directory):
        self.directory = directory
        self.ca_key, self.ca = self.authority("Test Root")
        self.other_key, self.other = self.authority("Unrelated Root")
        self.ca_file = self.save("ca.pem", self.pem(self.ca))
        self.other_file = self.save("other.pem", self.pem(self.other))
        self.count = 0

    def save(self, name, data):
        path = os.path.join(self.directory, name)
        with open(path, "wb") as f:
            f.write(data)
        return path

    @staticmethod
    def pem(certificate):
        return certificate.public_bytes(serialization.Encoding.PEM)

    @staticmethod
    def name(common):
        return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, common)])

    def authority(self, common):
        key = ec.generate_private_key(ec.SECP384R1())
        now = datetime.datetime.now(datetime.timezone.utc)
        usage = x509.KeyUsage(True, False, False, False, False, True, True, False, False)
        certificate = (x509.CertificateBuilder()
                       .subject_name(self.name(common)).issuer_name(self.name(common))
                       .public_key(key.public_key()).serial_number(x509.random_serial_number())
                       .not_valid_before(now - datetime.timedelta(days=30))
                       .not_valid_after(now + datetime.timedelta(days=30))
                       .add_extension(x509.BasicConstraints(True, None), True)
                       .add_extension(usage, True)
                       .sign(key, hashes.SHA384()))
        return key, certificate

    def leaf(self, names=("localhost", "127.0.0.1"), kind="p256", days=(-1, 1), ca=None):
        """-> (certificate file, key file), signed by the test root"""
        ca_certificate, ca_key = ca or (self.ca, self.ca_key)
        if kind == "p256":
            key = ec.generate_private_key(ec.SECP256R1())
        elif kind == "p384":
            key = ec.generate_private_key(ec.SECP384R1())
        else:
            key = rsa.generate_private_key(65537, int(kind))
        now = datetime.datetime.now(datetime.timezone.utc)
        alternatives = []
        for entry in names:
            try:
                alternatives.append(x509.IPAddress(ipaddress.ip_address(entry)))
            except ValueError:
                alternatives.append(x509.DNSName(entry))
        certificate = (x509.CertificateBuilder()
                       .subject_name(self.name("leaf")).issuer_name(ca_certificate.subject)
                       .public_key(key.public_key()).serial_number(x509.random_serial_number())
                       .not_valid_before(now + datetime.timedelta(days=days[0]))
                       .not_valid_after(now + datetime.timedelta(days=days[1]))
                       .add_extension(x509.SubjectAlternativeName(alternatives), False)
                       .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), False)
                       .sign(ca_key, hashes.SHA256()))
        self.count += 1
        private = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                    serialization.NoEncryption())
        return (self.save(f"leaf{self.count}.pem", self.pem(certificate)),
                self.save(f"leaf{self.count}.key", private))


def pattern(length):
    return (bytes(range(251)) * (length // 251 + 1))[:length]


class Server:
    """Accepts connections and hands each to `handle` in a thread."""

    def __init__(self, handle, context=None):
        self.handle = handle
        self.context = context
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen()
        self.port = self.listener.getsockname()[1]
        self.seen = []
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                connection, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self.one, args=(connection,), daemon=True).start()

    def one(self, connection):
        connection.settimeout(20)
        try:
            if self.context:
                connection = self.context.wrap_socket(connection, server_side=True)
            self.handle(self, connection)
        except (OSError, ValueError):
            pass
        finally:
            connection.close()

    def close(self):
        self.listener.close()


def exchange(server, connection):
    """Reads "SEND RECEIVE\\n" and SEND bytes; answers with their digest and
    RECEIVE bytes, then says goodbye."""
    data = b""
    while b"\n" not in data:
        data += connection.recv(65536)
    line, _, data = data.partition(b"\n")
    send, receive = map(int, line.split())
    while len(data) < send:
        more = connection.recv(65536)
        if not more:
            return
        data += more
    connection.sendall(hashlib.sha256(data).digest() + pattern(receive))
    connection.unwrap()


def context_for(leaf, maximum=None):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(*leaf)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    if maximum:
        context.maximum_version = maximum
    return context


class Tls(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory()
        cls.pki = Pki(cls.directory.name)
        cls.good = cls.pki.leaf()

    @classmethod
    def tearDownClass(cls):
        cls.directory.cleanup()

    def server(self, leaf=None, handle=exchange, **kwargs):
        server = Server(handle, context_for(leaf or self.good, **kwargs))
        self.addCleanup(server.close)
        return server

    def connect(self, port, mode="full", ca=None, host="localhost", data=b"0 5\n"):
        return tool("tls", host, port, mode, ca or self.pki.ca_file, input=data)

    def assert_works(self, result, sent=b"", receive=5):
        self.assertEqual(result.stderr, b"")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, hashlib.sha256(sent).digest() + pattern(receive))

    def assert_refused(self, result, reason):
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(reason, result.stderr.decode())
        self.assertEqual(result.stdout, b"")

    def test_data_in_both_directions(self):
        server = self.server()
        for send, receive in ((0, 1), (1, 0), (16384, 16384), (65000, 300000)):
            sent = pattern(send)
            result = self.connect(server.port, data=b"%d %d\n" % (send, receive) + sent)
            self.assert_works(result, sent, receive)

    def test_key_types(self):
        for kind in ("p384", "2048", "4096"):
            server = self.server(self.pki.leaf(kind=kind))
            self.assert_works(self.connect(server.port))

    def test_an_address_is_checked_against_the_certificate(self):
        server = self.server()
        self.assert_works(self.connect(server.port, host="127.0.0.1"))
        named = self.server(self.pki.leaf(names=("localhost",)))
        self.assert_refused(self.connect(named.port, host="127.0.0.1"), "does not match the host name")

    def test_bad_certificates(self):
        expired = self.server(self.pki.leaf(days=(-10, -1)))
        early = self.server(self.pki.leaf(days=(1, 10)))
        wrong = self.server(self.pki.leaf(names=("other.test",)))
        unknown = self.server(self.pki.leaf(ca=(self.pki.other, self.pki.other_key)))
        for server, reason in ((expired, "expired"), (early, "not yet valid"),
                               (wrong, "does not match the host name"), (unknown, "not signed by a trusted authority")):
            self.assert_refused(self.connect(server.port), reason)
        # the system's roots do not know the test authority either
        result = tool("tls", "localhost", self.server().port, "full", input=b"0 5\n")
        self.assert_refused(result, "not signed by a trusted authority")

    def test_verification_modes(self):
        wrong = self.server(self.pki.leaf(names=("other.test",)))
        self.assert_works(self.connect(wrong.port, "ca"))
        self.assert_works(self.connect(wrong.port, "none"))
        expired = self.server(self.pki.leaf(days=(-10, -1)))
        self.assert_refused(self.connect(expired.port, "ca"), "expired")
        self.assert_works(self.connect(expired.port, "none"))
        self.assert_refused(self.connect(self.server().port, "ca", ca=self.pki.other_file), "not signed by a trusted authority")

    def test_older_tls_is_refused(self):
        server = self.server(maximum=ssl.TLSVersion.TLSv1_2)
        self.assert_refused(self.connect(server.port), "does not support TLS 1.3")

    def test_end_without_goodbye_is_an_error(self):
        def cut(server, connection):
            connection.recv(100)
            connection.sendall(b"partial")
            connection.shutdown(socket.SHUT_RDWR)  # no close_notify

        server = self.server(handle=cut)
        result = self.connect(server.port)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"partial")
        self.assertIn(b"without ending the TLS session", result.stderr)

    def test_tampering_is_noticed(self):
        server = self.server()

        def relay(flip):
            def handle(proxy, client):
                upstream = socket.create_connection(("127.0.0.1", server.port))
                self.addCleanup(upstream.close)

                def forward():
                    try:
                        while data := client.recv(65536):
                            upstream.sendall(data)
                    except OSError:
                        pass

                threading.Thread(target=forward, daemon=True).start()
                total = 0
                while data := upstream.recv(65536):
                    if total <= flip < total + len(data):
                        changed = bytearray(data)
                        changed[flip - total] ^= 1
                        data = bytes(changed)
                    total += len(data)
                    client.sendall(data)

            proxy = Server(handle)
            self.addCleanup(proxy.close)
            return proxy

        # in the server's random, its key share, and inside the encrypted flight
        for offset in (20, 100, 200, 500):
            result = self.connect(relay(offset).port)
            self.assertEqual(result.returncode, 1, offset)
            self.assertEqual(result.stdout, b"", offset)

    def test_not_a_tls_server(self):
        def plain(server, connection):
            connection.recv(4096)
            connection.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")

        server = Server(plain)
        self.addCleanup(server.close)
        self.assert_refused(self.connect(server.port), "not valid TLS 1.3")

    def test_a_certificate_larger_than_a_record(self):
        names = ["localhost"] + [f"host-{n:04}.padding.test" for n in range(1200)]
        server = self.server(self.pki.leaf(names=names))
        self.assert_works(self.connect(server.port))

    def test_an_intermediate_authority(self):
        key = ec.generate_private_key(ec.SECP256R1())
        now = datetime.datetime.now(datetime.timezone.utc)
        usage = x509.KeyUsage(True, False, False, False, False, True, True, False, False)
        middle = (x509.CertificateBuilder()
                  .subject_name(self.pki.name("Middle")).issuer_name(self.pki.ca.subject)
                  .public_key(key.public_key()).serial_number(x509.random_serial_number())
                  .not_valid_before(now - datetime.timedelta(days=2))
                  .not_valid_after(now + datetime.timedelta(days=2))
                  .add_extension(x509.BasicConstraints(True, 0), True)
                  .add_extension(usage, True)
                  .sign(self.pki.ca_key, hashes.SHA256()))
        certificate, private = self.pki.leaf(ca=(middle, key))
        self.assert_refused(self.connect(self.server((certificate, private)).port),
                            "not signed by a trusted authority")
        with open(certificate, "ab") as f:
            f.write(self.pki.pem(middle))
        self.assert_works(self.connect(self.server((certificate, private)).port))

    def test_key_updates(self):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        server = subprocess.Popen(
            ["openssl", "s_server", "-accept", f"127.0.0.1:{port}", "-cert", self.good[0],
             "-key", self.good[1], "-naccept", "1"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.addCleanup(server.wait)
        self.addCleanup(server.kill)
        while b"ACCEPT" not in (line := server.stdout.readline()):
            self.assertTrue(line, "s_server did not start")
        client = subprocess.Popen([TOOL, "tls", "localhost", str(port), "full", self.pki.ca_file],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(client.kill)
        client.stdin.write(b"ping\n")
        client.stdin.close()
        while b"ping" not in (line := server.stdout.readline()):
            self.assertTrue(line, "the server saw nothing")
        # lines that start with k or K make s_server change keys
        for command in (b"one\n", b"k\n", b"two\n", b"K\n", b"three\n", b"K\n", b"four\n", b"Q\n"):
            server.stdin.write(command)
            server.stdin.flush()
            time.sleep(0.2)
        received = client.stdout.read()
        # s_server quits without close_notify, which counts as a cut stream
        self.assertIn(b"without ending the TLS session", client.stderr.read())
        self.assertEqual(client.wait(20), 1)
        self.assertEqual(received, b"one\ntwo\nthree\nfour\n")
        client.stdout.close()
        client.stderr.close()
        log = server.communicate(timeout=20)[0]  # also closes the pipes
        self.assertNotIn(b"error", log.lower())

    def test_damaged_handshakes_never_crash(self):
        # tool() fails the test if nettool dies from a signal
        server = self.server()
        source = random.Random(1)

        def handle(proxy, client):
            upstream = socket.create_connection(("127.0.0.1", server.port))
            upstream.settimeout(5)
            upstream.sendall(client.recv(65536))
            reply = bytearray(upstream.recv(65536))
            for _ in range(source.choice((1, 1, 2, 8))):
                where = source.randrange(min(len(reply), source.choice((11, 140, len(reply)))))
                reply[where] = source.choice((0, 0xff, reply[where] ^ 1, source.randrange(256)))
            if source.random() < 0.2:
                del reply[source.randrange(len(reply)):]
            client.sendall(reply)
            upstream.close()
            client.shutdown(socket.SHUT_WR)
            while client.recv(65536):
                pass

        proxy = Server(handle)
        self.addCleanup(proxy.close)
        for _ in range(300):
            result = self.connect(proxy.port)
            self.assertIn(result.returncode, (0, 1))

    def openssl(self, leaf=None, *options):
        leaf = leaf or self.good
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        process = subprocess.Popen(
            ["openssl", "s_server", "-accept", f"127.0.0.1:{port}", "-cert", leaf[0], "-key", leaf[1],
             "-www", *options], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

        def stop():
            process.kill()
            process.communicate()

        self.addCleanup(stop)
        while True:
            line = process.stdout.readline()
            self.assertTrue(line, "s_server did not start")
            if b"ACCEPT" in line:
                return port

    def page(self, port, **kwargs):
        return self.connect(port, data=b"GET / HTTP/1.0\r\n\r\n", **kwargs)

    def test_each_cipher_suite(self):
        for suite in ("TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"):
            result = self.page(self.openssl(None, "-ciphersuites", suite))
            self.assertEqual(result.stderr, b"")
            self.assertIn(b"New, TLSv1.3, Cipher is " + suite.encode(), result.stdout)

    def test_a_request_for_a_client_certificate_is_declined(self):
        result = self.page(self.openssl(None, "-verify", "1"))
        self.assertEqual(result.stderr, b"")
        self.assertIn(b"no client certificate available", result.stdout)

    def test_either_key_exchange(self):
        for group in ("X25519", "P-256"):
            result = self.page(self.openssl(None, "-groups", group))
            self.assertEqual(result.stderr, b"", group)
            self.assertIn(b"New, TLSv1.3", result.stdout)

    def test_no_shared_group(self):
        result = self.page(self.openssl(None, "-groups", "P-384"))
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr.decode(), "neither|refused")


class Web:
    """A hand-rolled HTTP server, so that the framing is under the test's control."""

    def __init__(self, routes, context=None):
        self.routes = routes
        self.requests = []
        self.server = Server(self.handle, context)
        self.port = self.server.port

    def handle(self, server, connection):
        data = b""
        while b"\r\n\r\n" not in data:
            more = connection.recv(65536)
            if not more:
                return
            data += more
        head, _, body = data.partition(b"\r\n\r\n")
        lines = head.decode("latin-1").split("\r\n")
        method, path, _ = lines[0].split(" ")
        headers = {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in lines[1:])}
        length = int(headers.get("content-length", 0))
        while len(body) < length:
            body += connection.recv(65536)
        self.requests.append((method, path, headers, body))
        route = self.routes.get(path.partition("?")[0])
        if route is None:
            pieces = [b"HTTP/1.1 404 Not Found\r\nContent-Length: 4\r\n\r\nnope"]
        elif callable(route):
            pieces = route(method, headers, body)
        else:
            pieces = route
        for piece in pieces:
            connection.sendall(piece)
            time.sleep(0.01)
        if isinstance(connection, ssl.SSLSocket):
            connection.unwrap()


def answer(status, body, extra=b""):
    return [b"HTTP/1.1 %d X\r\n%sContent-Length: %d\r\n\r\n" % (status, extra, len(body)) + body]


class Http(unittest.TestCase):
    def web(self, routes, context=None):
        web = Web(routes, context)
        self.addCleanup(web.server.close)
        return web

    def fetch(self, method, url, header="", redirects=0, data=b"", env=None):
        return tool("http", method, url, header, redirects, input=data, env=env)

    def assert_answer(self, result, status, body):
        self.assertEqual(result.stderr, b"")
        line, _, got = result.stdout.partition(b"\n")
        self.assertEqual(line, b"%d %d" % (status, len(body)))
        self.assertEqual(got, body)

    def assert_failed(self, result, reason):
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(reason, result.stderr.decode())

    def test_requests(self):
        web = self.web({"/a%20b": answer(200, b"hello"), "/": answer(200, b"root")})
        base = f"http://127.0.0.1:{web.port}"
        self.assert_answer(self.fetch("GET", base + "/a b?x=1&y=%2F#gone", "X-Test: yes"), 200, b"hello")
        method, path, headers, body = web.requests[-1]
        self.assertEqual((method, path, body), ("GET", "/a%20b?x=1&y=%2F", b""))
        self.assertEqual(headers["host"], f"127.0.0.1:{web.port}")
        self.assertEqual(headers["x-test"], "yes")
        self.assertEqual(headers["connection"], "close")
        self.assertEqual(headers["user-agent"], "zipline")
        self.assertNotIn("content-length", headers)
        self.assert_answer(self.fetch("GET", base), 200, b"root")
        sent = pattern(1 << 20)
        self.assert_answer(self.fetch("POST", base + "/", data=sent), 200, b"root")
        self.assertEqual(web.requests[-1][3], sent)
        self.assert_answer(self.fetch("GET", base + "/missing"), 404, b"nope")

    def test_framing(self):
        big = pattern(200000)
        routes = {
            "/chunked": [b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhel", b"lo\r",
                         b"\n30D40\r\n" + big[:1000], big[1000:] + b"\r\n0\r\nX-Trailer: 1\r\n\r\n"],
            "/close": [b"HTTP/1.0 200 OK\r\n\r\n", b"until ", b"the end"],
            "/continue": [b"HTTP/1.1 100 Continue\r\n\r\n", b"HTTP/1.1 201 Created\r\ncontent-LENGTH:  2 \r\n\r\nok"],
            "/empty": [b"HTTP/1.1 204 No Content\r\nContent-Length: 50\r\n\r\n"],
            "/head": [b"HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n"],
            "/short": [b"HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\nnot fifty"],
            "/badchunk": [b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"],
            "/hugechunk": [b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + b"f" * 20 + b"\r\n"],
            "/unended": [b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n"],
            "/garbage": [b"SSH-2.0-OpenSSH\r\n\r\n"],
            "/endless": [b"HTTP/1.1 200 OK\r\nX: " + b"a" * 40000],
            "/large": answer(200, pattern((2 << 20) + 1)),
        }
        web = self.web(routes)
        base = f"http://127.0.0.1:{web.port}"
        self.assert_answer(self.fetch("GET", base + "/chunked"), 200, b"hello" + big)
        self.assert_answer(self.fetch("GET", base + "/close"), 200, b"until the end")
        self.assert_answer(self.fetch("GET", base + "/continue"), 201, b"ok")
        self.assert_answer(self.fetch("GET", base + "/empty"), 204, b"")
        self.assert_answer(self.fetch("HEAD", base + "/head"), 200, b"")
        for path, reason in (("/short", "before the response was complete"),
                             ("/badchunk", "invalid HTTP response"),
                             ("/hugechunk", "invalid HTTP response"),
                             ("/unended", "before the response was complete"),
                             ("/garbage", "invalid HTTP response"),
                             ("/endless", "invalid HTTP response"),
                             ("/large", "too large")):
            self.assert_failed(self.fetch("GET", base + path), reason)

    def test_redirects(self):
        other = self.web({"/landed": answer(200, b"other")})

        def to(status, location):
            return answer(status, b"moved", b"Location: %s\r\n" % location.encode())

        web = self.web({"/dir/relative": to(302, "next"), "/dir/next": to(301, "/done"),
                        "/done": answer(200, b"done"), "/keep": to(307, "/done"),
                        "/loop": to(302, "/loop"),
                        "/away": to(302, f"http://127.0.0.1:{other.port}/landed")})
        base = f"http://127.0.0.1:{web.port}"
        self.assert_answer(self.fetch("GET", base + "/dir/relative", "Authorization: secret", 5), 200, b"done")
        self.assertEqual([r[1] for r in web.requests], ["/dir/relative", "/dir/next", "/done"])
        self.assertEqual(web.requests[-1][2]["authorization"], "secret")
        self.assert_answer(self.fetch("POST", base + "/keep", redirects=5, data=b"body"), 200, b"done")
        self.assertEqual((web.requests[-1][0], web.requests[-1][3]), ("POST", b"body"))
        self.assert_answer(self.fetch("POST", base + "/dir/relative", redirects=5, data=b"body"), 200, b"done")
        self.assertEqual((web.requests[-1][0], web.requests[-1][3]), ("GET", b""))
        self.assert_answer(self.fetch("GET", base + "/away", "Authorization: secret", 5), 200, b"other")
        self.assertNotIn("authorization", other.requests[-1][2])
        self.assert_answer(self.fetch("GET", base + "/away"), 302, b"moved")
        self.assert_failed(self.fetch("GET", base + "/loop", redirects=5), "too many redirects")

    def test_https(self):
        with tempfile.TemporaryDirectory() as directory:
            pki = Pki(directory)
            web = self.web({"/": answer(200, pattern(100000))}, context_for(pki.leaf()))
            url = f"https://localhost:{web.port}/"
            self.assert_answer(self.fetch("GET", url, env={"SSL_CERT_FILE": pki.ca_file}), 200,
                               pattern(100000))
            self.assert_answer(self.fetch("GET", url, env={"NODE_EXTRA_CA_CERTS": pki.ca_file}), 200,
                               pattern(100000))
            self.assert_failed(self.fetch("GET", url), "not signed by a trusted authority")

    def test_bad_urls_and_dead_hosts(self):
        for url in ("ftp://example.test/", "http://", "http://user@host.test/", "http://[::1]/",
                    "http://host:99999/", "http://ho st/", "nonsense"):
            self.assert_failed(self.fetch("GET", url), "not a valid http or https URL")
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        self.assert_failed(self.fetch("GET", f"http://127.0.0.1:{port}/"), "refused")


if __name__ == "__main__":
    unittest.main()
