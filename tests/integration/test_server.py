"""End-to-end tests against the real binary. Standard library only.

    python3 -I tests/integration/test_server.py build/zipline
"""

import json
import os
import random
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from email.utils import parsedate_to_datetime

BINARY = os.path.abspath(sys.argv.pop(1))
SCRATCH = tempfile.TemporaryDirectory()


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Server:
    def __init__(self, workers=4, port=None, **env):
        self.port = port or free_port()
        self.log = tempfile.TemporaryFile()
        self.process = subprocess.Popen(
            [BINARY],
            # without a database only the routes that need none work
            env={
                "CORE_PORT": str(self.port),
                "ZIPLINE_WORKERS": str(workers),
                "ZIPLINE_NO_DATABASE": "1",
                "DATASOURCE_LOCAL_DIRECTORY": os.path.join(SCRATCH.name, "uploads"),
                "CORE_TEMP_DIRECTORY": os.path.join(SCRATCH.name, "tmp"),
                **env,
            },
            stdout=self.log,
            stderr=self.log,
        )

    def wait_ready(self):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if "server started" in self.output():
                return self
            if self.process.poll() is not None:
                break
            time.sleep(0.01)
        raise AssertionError("server did not start:\n" + self.output())

    def output(self):
        self.log.seek(0)
        return self.log.read().decode(errors="replace")

    def workers(self):
        pid = self.process.pid
        with open(f"/proc/{pid}/task/{pid}/children") as f:
            return [int(child) for child in f.read().split()]

    def connect(self, timeout=10):
        return socket.create_connection(("127.0.0.1", self.port), timeout=timeout)

    def exchange(self, payload, timeout=10):
        """Send raw bytes and read until the server closes."""
        with self.connect(timeout) as s:
            s.sendall(payload)
            return read_all(s)

    def stop(self):
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGTERM)
        try:
            return self.process.wait(5)
        finally:
            self.process.kill()
            self.log.close()


def read_all(s):
    chunks = []
    while True:
        chunk = s.recv(65536)
        if not chunk:
            return b"".join(chunks)
        chunks.append(chunk)


def read_response(f, head=False):
    status = f.readline().decode()
    assert status.startswith("HTTP/1.1 "), repr(status)
    headers = {}
    while (line := f.readline()) != b"\r\n":
        assert line.endswith(b"\r\n"), repr(line)
        name, value = line.decode().split(":", 1)
        headers[name] = value.strip()
    body = b"" if head else f.read(int(headers["content-length"]))
    return int(status.split()[1]), headers, body


def parse(raw, head=False):
    import io

    return read_response(io.BytesIO(raw), head)


def request(path, method="GET", extra=""):
    return f"{method} {path} HTTP/1.1\r\nHost: test\r\nConnection: close\r\n{extra}\r\n".encode()


def alive(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except FileNotFoundError:
        return False


def eventually(check, seconds=5):
    deadline = time.monotonic() + seconds
    while not check():
        if time.monotonic() > deadline:
            raise AssertionError("condition not reached")
        time.sleep(0.02)


class Routes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = Server().wait_ready()

    @classmethod
    def tearDownClass(cls):
        assert "worker exited" not in cls.server.output(), cls.server.output()
        cls.server.stop()

    def get(self, path, method="GET"):
        return parse(self.server.exchange(request(path, method)), method == "HEAD")

    def test_healthcheck(self):
        status, headers, body = self.get("/api/healthcheck?ignored=1")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "application/json; charset=utf-8")
        self.assertEqual(json.loads(body), {"pass": True})
        date = parsedate_to_datetime(headers["date"])
        self.assertLess(abs(date.timestamp() - time.time()), 5)

    def test_robots(self):
        status, headers, body = self.get("/robots.txt")
        self.assertEqual((status, body), (200, b"User-Agent: *\nDisallow: /"))
        self.assertEqual(headers["content-type"], "text/plain; charset=utf-8")

    def test_api_not_found_matches_upstream_shape(self):
        status, _, body = self.get('/api/x?q="\\', "DELETE")
        self.assertEqual(status, 404)
        self.assertEqual(
            json.loads(body),
            {"message": 'Route DELETE:/api/x?q="\\ not found', "error": "Not Found", "statusCode": 404},
        )

    def test_longest_possible_api_path_needing_escapes(self):
        path = "/api/" + '"' * 16000
        status, _, body = self.get(path)
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(body)["message"], f"Route GET:{path} not found")

    def test_other_not_found(self):
        for path in ("/nothing", "/api", "/robots.txt/", "/API/healthcheck", "/raw/", "/raw/a/b"):
            with self.subTest(path):
                status, _, body = self.get(path)
                self.assertEqual((status, body), (404, b"Not Found"))
        self.assertEqual(self.get("/robots.txt", "POST")[0], 404)

    def test_redirects(self):
        for path, location in (("/", "/dashboard"), ("/r/a%20b.txt", "/raw/a%20b.txt")):
            with self.subTest(path):
                status, headers, _ = self.get(path)
                self.assertEqual((status, headers["location"]), (301, location))

    def test_head_sends_no_body(self):
        raw = self.server.exchange(request("/robots.txt", "HEAD"))
        status, headers, _ = parse(raw, head=True)
        self.assertEqual((status, headers["content-length"]), (200, "25"))
        self.assertTrue(raw.endswith(b"\r\n\r\n"), raw)

    def test_keep_alive_and_pipelining(self):
        one = b"GET /robots.txt HTTP/1.1\r\nHost: t\r\n\r\n"
        with self.server.connect() as s, s.makefile("rb") as f:
            for _ in range(3):
                s.sendall(one)
                self.assertEqual(read_response(f)[0], 200)
            s.sendall(one * 50)
            for _ in range(50):
                status, headers, _ = read_response(f)
                self.assertEqual((status, headers["connection"]), (200, "keep-alive"))

    def test_request_split_into_single_bytes(self):
        with self.server.connect() as s:
            for byte in request("/robots.txt"):
                s.sendall(bytes([byte]))
                time.sleep(0.001)
            self.assertEqual(parse(read_all(s))[0], 200)

    def test_http10_closes(self):
        raw = self.server.exchange(b"GET /robots.txt HTTP/1.0\r\n\r\n")
        self.assertEqual(parse(raw)[1]["connection"], "close")

    def test_rejections(self):
        cases = {
            400: b"nonsense\r\n\r\n",
            431: b"GET / HTTP/1.1\r\nHost: t\r\nX: " + b"a" * 40000 + b"\r\n\r\n",
            501: b"POST / HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
            505: b"GET / HTTP/2.0\r\nHost: t\r\n\r\n",
        }
        for expected, payload in cases.items():
            with self.subTest(expected):
                status, headers, _ = parse(self.server.exchange(payload))
                self.assertEqual((status, headers["connection"]), (expected, "close"))

    def test_response_survives_an_unread_body(self):
        # Closing with unread input would reset the connection; we must not.
        body = b"x" * 200_000
        head = f"POST /api/nothing HTTP/1.1\r\nHost: t\r\nContent-Length: {len(body)}\r\n\r\n"
        for _ in range(5):
            status, headers, _ = parse(self.server.exchange(head.encode() + body))
            self.assertEqual((status, headers["connection"]), (404, "close"))

    def test_client_that_vanishes(self):
        for _ in range(50):
            s = self.server.connect()
            s.sendall(request("/robots.txt"))
            s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, b"\x01\x00\x00\x00\x00\x00\x00\x00")
            s.close()
        self.assertEqual(self.get("/robots.txt")[0], 200)

    def test_parallel_clients(self):
        sockets = [self.server.connect() for _ in range(100)]
        for s in sockets:
            s.sendall(request("/api/healthcheck"))
        for s in sockets:
            self.assertEqual(parse(read_all(s))[0], 200)
            s.close()

    def test_fuzz(self):
        rng = random.Random(1)
        sample = b"POST /api/x?q=1 HTTP/1.1\r\nHost: t\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        for _ in range(3000):
            data = bytearray(sample)
            for _ in range(rng.randint(1, 6)):
                at = rng.randrange(len(data))
                data[at : at + rng.randint(0, 3)] = rng.randbytes(rng.randint(0, 3))
            with self.server.connect() as s:
                s.sendall(data)
                s.shutdown(socket.SHUT_WR)
                reply = read_all(s)
            self.assertTrue(not reply or reply.startswith(b"HTTP/1.1 "), (bytes(data), reply))
        self.assertEqual(self.get("/robots.txt")[0], 200)


class Timeouts(unittest.TestCase):
    def test_idle_and_unfinished_connections(self):
        server = Server().wait_ready()
        try:
            idle, partial = server.connect(15), server.connect(15)
            partial.sendall(b"GET / HT")
            started = time.monotonic()
            self.assertEqual(read_all(idle), b"", "an idle connection is closed silently")
            self.assertEqual(parse(read_all(partial))[0], 408)
            self.assertLess(time.monotonic() - started, 9)
            idle.close()
            partial.close()
        finally:
            server.stop()


class Supervision(unittest.TestCase):
    def test_killed_workers_are_replaced(self):
        server = Server(workers=3).wait_ready()
        try:
            eventually(lambda: len(server.workers()) == 3)
            before = set(server.workers())
            for pid in before:
                os.kill(pid, signal.SIGKILL)
            eventually(lambda: len(server.workers()) == 3 and not before & set(server.workers()))
            self.assertEqual(parse(server.exchange(request("/robots.txt")))[0], 200)
            self.assertIn('signal=9', server.output())
        finally:
            self.assertEqual(server.stop(), 0)

    def test_sigterm_and_sigint_stop_everything(self):
        for sig in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(sig.name):
                server = Server(workers=3).wait_ready()
                eventually(lambda: len(server.workers()) == 3)
                workers = server.workers()
                server.process.send_signal(sig)
                self.assertEqual(server.process.wait(5), 0)
                self.assertFalse([pid for pid in workers if alive(pid)])
                self.assertIn("shutting down", server.output())
                server.stop()

    def test_workers_do_not_outlive_a_killed_master(self):
        server = Server(workers=3).wait_ready()
        eventually(lambda: len(server.workers()) == 3)
        workers = server.workers()
        server.process.kill()
        server.process.wait(5)
        eventually(lambda: not any(alive(pid) for pid in workers))
        server.stop()


class Settings(unittest.TestCase):
    def status_of(self, path, **env):
        server = Server(**env).wait_ready()
        try:
            return parse(server.exchange(request(path)))
        finally:
            server.stop()

    def test_disabled_healthcheck(self):
        status, _, body = self.status_of("/api/healthcheck", FEATURES_HEALTHCHECK="false")
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(body), {"error": "E9002: Not found", "code": 9002, "statusCode": 404})

    def test_disabled_robots(self):
        self.assertEqual(self.status_of("/robots.txt", FEATURES_ROBOTS_TXT="false")[0], 404)

    def test_value_from_file(self):
        with tempfile.NamedTemporaryFile("w") as f:
            f.write("  false\n")
            f.flush()
            self.assertEqual(self.status_of("/robots.txt", FEATURES_ROBOTS_TXT_FILE=f.name)[0], 404)

    def test_invalid_value_is_ignored_with_a_warning(self):
        server = Server(FEATURES_ROBOTS_TXT="no").wait_ready()
        try:
            self.assertEqual(parse(server.exchange(request("/robots.txt")))[0], 200)
            self.assertIn('variable="FEATURES_ROBOTS_TXT"', server.output())
        finally:
            server.stop()

    def test_hostname(self):
        self.assertEqual(self.status_of("/robots.txt", CORE_HOSTNAME="localhost")[0], 200)
        self.assertEqual(self.status_of("/robots.txt", CORE_HOSTNAME="127.0.0.1")[0], 200)

    def refuses(self, message, **env):
        server = Server(**env)
        try:
            self.assertEqual(server.process.wait(5), 1)
            self.assertIn(message, server.output())
        finally:
            server.stop()

    def test_bad_configuration_exits(self):
        self.refuses("CORE_PORT must be", CORE_PORT="70000")
        self.refuses("ZIPLINE_WORKERS must be", ZIPLINE_WORKERS="0")
        self.refuses("unsupported CORE_HOSTNAME", CORE_HOSTNAME="::")

    def test_database_is_required(self):
        self.refuses("no database configured", ZIPLINE_NO_DATABASE="")

    def test_port_in_use(self):
        with socket.socket() as s:
            s.bind(("0.0.0.0", 0))
            s.listen()
            self.refuses("could not listen", CORE_PORT=str(s.getsockname()[1]))


if __name__ == "__main__":
    unittest.main()
