"""The outgoing network code, driven through build/nettool against servers that
run in this process: no outside network is used.

    python3 -I tests/integration/test_net.py build/nettool
"""

import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest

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
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind(("127.0.0.1", 0))
        self.port = self.udp.getsockname()[1]
        self.tcp = socket.socket()
        self.tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.tcp.bind(("127.0.0.1", self.port))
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


if __name__ == "__main__":
    unittest.main()
