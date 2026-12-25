"""Setup, accounts, uploads, downloads and short URLs against the real binary
and a real PostgreSQL. Standard library plus curl; needs Docker.

    python3 -I tests/database/test_app.py build/zipline
"""

import http.client
import json
import zipfile
import io
import os
import random
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from harness import IMAGE, SECRET, Postgres, docker, free_port  # noqa: E402

BINARY = os.path.abspath(sys.argv.pop(1))
USERNAME, PASSWORD = "admin", "correct horse battery"


class Response:
    def __init__(self, status, headers, body):
        self.status = status
        self.headers = {name.lower(): value for name, value in headers}
        self.cookies = [value.split(";")[0] for name, value in headers if name.lower() == "set-cookie"]
        self.body = body

    @property
    def json(self):
        return json.loads(self.body)

    def __repr__(self):
        return f"<{self.status} {self.headers} {self.body[:300]!r}>"


class App:
    """One server with its own database and upload directory."""

    def __init__(self, workers=4, **env):
        self.directory = tempfile.TemporaryDirectory()
        self.uploads = os.path.join(self.directory.name, "uploads")
        self.temp = os.path.join(self.directory.name, "tmp")
        self.database = Postgres.new_database()
        self.port = free_port()
        self.log = open(os.path.join(self.directory.name, "log"), "w+b")
        self.process = subprocess.Popen(
            [BINARY],
            env={
                "CORE_PORT": str(self.port),
                "ZIPLINE_WORKERS": str(workers),
                "CORE_SECRET": SECRET,
                # on by default, and these tests are faster than that (see differential/ratelimit.py)
                "RATELIMIT_ENABLED": "false",
                "DATABASE_URL": Postgres.url(self.database),
                "DATASOURCE_LOCAL_DIRECTORY": self.uploads,
                "CORE_TEMP_DIRECTORY": self.temp,
                **env,
            },
            stdout=self.log,
            stderr=self.log,
        )
        deadline = time.monotonic() + 60
        while "server started" not in self.output():
            if self.process.poll() is not None or time.monotonic() > deadline:
                raise AssertionError("server did not start:\n" + self.output())
            time.sleep(0.02)
        self.token = None

    def output(self):
        with open(self.log.name, "rb") as f:
            return f.read().decode(errors="replace")

    def close(self):
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGTERM)
        try:
            self.process.wait(10)
        finally:
            self.process.kill()
            text = self.output()
            self.log.close()
            self.directory.cleanup()
        return text

    def sql(self, statement):
        return Postgres.psql(self.database, statement)

    def stored(self):
        return sorted(name for name in os.listdir(self.uploads) if name != "uploads")

    def request(self, method, path, body=None, headers=None, json_body=None, auth=False, cookie=None):
        headers = dict(headers or {})
        if json_body is not None:
            body = json.dumps(json_body).encode()
            headers["content-type"] = "application/json"
        if auth:
            headers["authorization"] = self.token
        if cookie:
            headers["cookie"] = cookie
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        try:
            connection.request(method, path, body, headers)
            r = connection.getresponse()
            return Response(r.status, r.getheaders(), r.read())
        finally:
            connection.close()

    def get(self, path, **kwargs):
        return self.request("GET", path, **kwargs)

    def post(self, path, **kwargs):
        return self.request("POST", path, **kwargs)

    def setup(self):
        r = self.post("/api/setup", json_body={"username": USERNAME, "password": PASSWORD})
        assert r.status == 200, r
        cookie = self.login()
        r = self.get("/api/user/token", cookie=cookie)
        assert r.status == 200, r
        self.token = r.json["token"]
        return cookie

    def login(self, **extra):
        r = self.post("/api/auth/login", json_body={"username": USERNAME, "password": PASSWORD}, **extra)
        assert r.status == 200, r
        return r.headers["set-cookie"].split(";")[0]

    def upload(self, *files, headers=None, auth=True, fields=()):
        """files: (filename, content type, bytes)"""
        boundary = "XyZ" + "".join(random.choices("0123456789abcdef", k=24))
        body = b""
        for name, value in fields:
            body += f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
        for filename, content_type, data in files:
            body += (
                f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{filename}"\r\n'
                f"Content-Type: {content_type}\r\n\r\n"
            ).encode() + data + b"\r\n"
        body += f"--{boundary}--\r\n".encode()
        headers = {"content-type": f"multipart/form-data; boundary={boundary}", **(headers or {})}
        return self.post("/api/upload", body=body, headers=headers, auth=auth)

    def uploaded(self, *files, **kwargs):
        r = self.upload(*files, **kwargs)
        assert r.status == 200, r
        return r.json["files"]


def path_of(url):
    parts = urllib.parse.urlsplit(url)
    return parts.path + (f"?{parts.query}" if parts.query else "")


class Base(unittest.TestCase):
    env = {}

    @classmethod
    def setUpClass(cls):
        cls.app = App(**cls.env)
        cls.cookie = cls.app.setup()

    @classmethod
    def tearDownClass(cls):
        text = cls.app.close()
        assert "worker exited" not in text, text
        errors = [line for line in text.splitlines() if " ERROR " in line]
        assert not errors, errors

    def tearDown(self):
        self.assertEqual(os.listdir(self.app.temp), [], "temporary files left behind")

    def check(self, response, status, body=None):
        self.assertEqual(response.status, status, response)
        if body is not None:
            self.assertEqual(response.json, body, response)
        return response


def error(code, message, status):
    return {"error": f"E{code}: {message}", "code": code, "statusCode": status}


class Accounts(Base):
    def test_setup_happens_once(self):
        forbidden = error(9001, "Forbidden", 403)
        self.check(self.app.get("/api/setup"), 403, forbidden)
        self.check(self.app.post("/api/setup", json_body={"username": "x", "password": "y"}), 403, forbidden)
        self.assertEqual(self.app.sql('SELECT count(*), min("role"::text) FROM "User"'), "1|SUPERADMIN")

    def test_login(self):
        bad = error(1044, "Invalid username or password", 400)
        for username, password in ((USERNAME, "wrong"), ("nobody", PASSWORD)):
            r = self.app.post("/api/auth/login", json_body={"username": username, "password": password})
            self.check(r, 400, bad)
            self.assertNotIn("set-cookie", r.headers)
        r = self.check(self.app.post("/api/auth/login", json_body={"username": USERNAME, "password": PASSWORD}), 200)
        self.assertEqual(r.json["user"]["username"], USERNAME)
        self.assertNotIn("password", r.json["user"])
        for attribute in ("HttpOnly", "SameSite=Lax", "Path=/", "Max-Age=1209600"):
            self.assertIn(attribute, r.headers["set-cookie"])

    def test_who_is_asking(self):
        for kwargs in ({"cookie": self.cookie}, {"auth": True}):
            r = self.check(self.app.get("/api/user", **kwargs), 200)
            self.assertEqual(r.json["user"]["role"], "SUPERADMIN")
        self.check(self.app.get("/api/user"), 401, error(2000, "Invalid login session", 401))
        self.check(self.app.get("/api/user", cookie="zipline_session=00.11.22"), 401)
        self.check(self.app.get("/api/user", headers={"authorization": "nonsense"}), 401,
                   error(2001, "Invalid token", 401))
        tampered = self.cookie[:-1] + ("0" if self.cookie[-1] != "0" else "1")
        self.check(self.app.get("/api/user", cookie=tampered), 401)

    def test_sessions_and_logout(self):
        cookie, other = self.app.login(), self.app.login(headers={"user-agent": "Mozilla/5.0 (X11; Linux) Firefox/1.2"})
        sessions = self.check(self.app.get("/api/user/sessions", cookie=cookie), 200).json
        self.assertNotIn(sessions["current"], sessions["other"])
        self.assertIn("firefox 1.2.0", [s["client"] for s in sessions["other"]])
        current = sessions["current"]["id"]
        r = self.app.request("DELETE", "/api/user/sessions", json_body={"sessionId": current}, cookie=cookie)
        self.check(r, 400, error(1021, "Cannot delete current session, use log out instead.", 400))
        r = self.app.request("DELETE", "/api/user/sessions", json_body={"all": True}, cookie=cookie)
        self.check(r, 200)
        self.check(self.app.get("/api/user", cookie=other), 401)
        r = self.check(self.app.get("/api/auth/logout", cookie=cookie), 200, {"loggedOut": True})
        self.assertIn("Max-Age=0", r.headers["set-cookie"])
        self.check(self.app.get("/api/user", cookie=cookie), 401)
        type(self).cookie = self.app.login()

    def test_a_new_token_replaces_the_old_one(self):
        old = self.app.token
        r = self.check(self.app.request("PATCH", "/api/user/token", auth=True), 200)
        type(self).app.token = r.json["token"]
        self.check(self.app.get("/api/user", headers={"authorization": old}), 401)
        self.check(self.app.get("/api/user", auth=True), 200)

    def test_bad_bodies(self):
        self.check(self.app.post("/api/auth/login", json_body={"username": "  "}), 400)
        r = self.app.post("/api/auth/login", body=b"{", headers={"content-type": "application/json"})
        self.check(r, 400)
        r = self.app.post("/api/auth/login", body=b"a=1", headers={"content-type": "text/plain"})
        self.check(r, 415)


class Files(Base):
    data = bytes(range(256)) * 41

    def test_upload_then_download(self):
        [file] = self.app.uploaded(("photo.png", "image/png", self.data))
        self.assertEqual(file["type"], "image/png")
        self.assertRegex(file["name"], r"^[A-Za-z0-9]{6}\.png$")
        self.assertEqual(file["url"], f"http://127.0.0.1:{self.app.port}/u/{file['name']}")
        for path in (f"/u/{file['name']}", f"/raw/{file['name']}"):
            r = self.check(self.app.get(path), 200)
            self.assertEqual(r.body, self.data)
            self.assertEqual(r.headers["content-type"], "image/png")
            self.assertEqual(r.headers["content-length"], str(len(self.data)))
            self.assertEqual(r.headers["accept-ranges"], "bytes")
        raw = self.app.get(f"/raw/{file['name']}")
        self.assertEqual(raw.headers["x-content-type-options"], "nosniff")
        self.assertEqual(raw.headers["content-security-policy"], "sandbox")
        head = self.app.request("HEAD", f"/raw/{file['name']}")
        self.assertEqual((head.status, head.body, head.headers["content-length"]), (200, b"", str(len(self.data))))
        download = self.app.get(f"/raw/{file['name']}?download=true")
        self.assertEqual(download.headers["content-disposition"], "attachment;")
        self.assertEqual(
            self.app.sql(f"""SELECT "size", "type", "userId" IS NOT NULL FROM "File" WHERE "id" = '{file["id"]}'"""),
            f"{len(self.data)}|image/png|t",
        )

    def test_curl(self):
        """The documented command line, with a body large enough for 100-continue."""
        data = os.urandom(20 << 20)
        with tempfile.NamedTemporaryFile(suffix=".mp4") as source:
            source.write(data)
            source.flush()
            result = subprocess.run(
                ["curl", "-sS", "--fail-with-body", "-H", f"authorization: {self.app.token}",
                 "-F", f"file=@{source.name}", f"http://127.0.0.1:{self.app.port}/api/upload"],
                capture_output=True, timeout=60,
            )
        self.assertEqual(result.returncode, 0, result)
        url = json.loads(result.stdout)["files"][0]["url"]
        downloaded = subprocess.run(["curl", "-sS", "--fail", url], capture_output=True, timeout=60).stdout
        self.assertTrue(downloaded == data, "download differs from the upload")

    def test_sharex(self):
        """ShareX sends the options as headers and reads files[0].url."""
        headers = {"x-zipline-format": "name", "x-zipline-original-name": "true",
                   "x-zipline-domain": "files.example.com", "user-agent": "ShareX/16.1.0"}
        [file] = self.app.uploaded(("Screenshot_2026 (1).png", "image/png", b"png"), headers=headers,
                                   fields=[("ignored", "value")])
        self.assertEqual(file["name"], "Screenshot_2026 (1).png")
        self.assertEqual(file["url"], "http://files.example.com/u/Screenshot_2026%20(1).png")
        r = self.check(self.app.get(path_of(file["url"])), 200)
        self.assertEqual(r.headers["content-disposition"], "filename*=utf-8''Screenshot_2026%20(1).png")
        r = self.app.upload(("Screenshot_2026 (1).png", "image/png", b"again"), headers=headers)
        self.check(r, 400, error(1009, "file[0]: file with the same name already exists", 400))

    def test_several_files_and_plain_text_reply(self):
        r = self.app.upload(("a.txt", "text/plain", b"a"), ("b.bin", "application/octet-stream", b""),
                            headers={"x-zipline-no-json": "true"})
        self.check(r, 200)
        self.assertEqual(r.headers["content-type"], "text/plain")  # no charset, as upstream
        first, second = r.body.decode().split(",")
        text = self.check(self.app.get(path_of(first).replace("/u/", "/raw/")), 200)
        self.assertEqual((text.body, text.headers["content-type"]), (b"a", "text/plain; charset=utf-8"))
        self.assertEqual(self.check(self.app.get(path_of(second)), 200).body, b"")
        redirect = self.app.get(path_of(first))
        self.assertEqual(redirect.status, 302)
        self.assertTrue(redirect.headers["location"].startswith("/view/"))

    def test_ranges(self):
        [file] = self.app.uploaded(("r.bin", "application/octet-stream", self.data))
        size = len(self.data)
        for header, first, last in (("bytes=0-9", 0, 9), ("bytes=100-", 100, size - 1),
                                    ("bytes=-7", size - 7, size - 1), (f"bytes=5-{size * 9}", 5, size - 1),
                                    ("Bytes=1-1", 1, 1), (f"bytes=-{size * 2}", 0, size - 1)):
            with self.subTest(header):
                r = self.check(self.app.get(f"/raw/{file['name']}", headers={"range": header}), 206)
                self.assertEqual(r.body, self.data[first : last + 1])
                self.assertEqual(r.headers["content-range"], f"bytes {first}-{last}/{size}")
        for header in (f"bytes={size}-", "bytes=9-2", "bytes=-0", "bytes=-", "bytes=a-b", "items=0-1",
                       "bytes=0-1,3-4", "bytes=99999999999999999999-"):
            with self.subTest(header):
                r = self.check(self.app.get(f"/raw/{file['name']}", headers={"range": header}), 416)
                self.assertEqual((r.body, r.headers["content-range"]), (b"", f"bytes */{size}"))

    def test_password(self):
        [file] = self.app.uploaded(("s.bin", "application/octet-stream", b"secret"),
                                   headers={"x-zipline-password": "hunter2"})
        name = file["name"]
        self.assertTrue(self.app.sql(f"""SELECT "password" FROM "File" WHERE "name" = '{name}'""")
                        .startswith("$argon2id$"))
        refused = error(3018, "Invalid access token provided.", 403)
        self.check(self.app.get(f"/raw/{name}"), 403, refused)
        self.check(self.app.get(f"/raw/{name}?token=abc"), 403, refused)
        self.assertEqual(self.app.get(f"/u/{name}").headers["location"], f"/view/{name}")
        r = self.app.post(f"/api/user/files/{name}/password", json_body={"password": "wrong"})
        self.check(r, 403, error(3005, "Incorrect password", 403))
        r = self.app.post("/api/user/files/nothing/password", json_body={"password": "wrong"})
        self.check(r, 404, error(4000, "File not found", 404))
        for key in (name, file["id"]):
            r = self.check(self.app.post(f"/api/user/files/{key}/password", json_body={"password": "hunter2"}), 200)
            self.assertEqual(self.check(self.app.get(f"/raw/{name}?token={r.json['token']}"), 200).body, b"secret")
        # a token opens one file only
        [other] = self.app.uploaded(("t.bin", "application/octet-stream", b"other"),
                                    headers={"x-zipline-password": "hunter2"})
        self.check(self.app.get(f"/raw/{other['name']}?token={r.json['token']}"), 403)

        page = self.check(self.app.get(f"/view/{name}"), 200)
        self.assertIn(b'type="password"', page.body)
        form = {"content-type": "application/x-www-form-urlencoded"}
        r = self.check(self.app.post(f"/view/{name}", body=b"password=nope", headers=form), 403)
        self.assertIn(b"Incorrect password", r.body)
        r = self.check(self.app.post(f"/view/{name}", body=b"password=hunter2", headers=form), 303)
        where = r.headers["location"]
        self.assertTrue(where.startswith(f"/view/{name}?token="), where)
        page = self.check(self.app.get(where), 200)
        self.assertIn(f"/raw/{name}?token=".encode(), page.body)
        raw = where.replace("/view/", "/raw/")
        self.assertEqual(self.check(self.app.get(raw), 200).body, b"secret")

    def test_view_page_escapes_the_name(self):
        headers = {"x-zipline-filename": urllib.parse.quote('<img src=x onerror="1">'), "x-zipline-password": "p"}
        [file] = self.app.uploaded(("a.txt", "text/plain", b"x"), headers=headers)
        self.app.sql(f"""UPDATE "File" SET "password" = NULL WHERE "id" = '{file["id"]}'""")
        r = self.check(self.app.get("/view/" + urllib.parse.quote(file["name"], safe="")), 200)
        self.assertNotIn(b"<img", r.body)
        self.assertIn(b"&lt;img", r.body)

    def test_expiry(self):
        [file] = self.app.uploaded(("e.bin", "application/octet-stream", b"soon gone"),
                                   headers={"x-zipline-deletes-at": "1s"})
        self.check(self.app.get(f"/raw/{file['name']}"), 200)
        self.assertIn(file["name"], self.app.stored())
        time.sleep(1.2)
        self.check(self.app.get(f"/raw/{file['name']}"), 404)
        self.assertNotIn(file["name"], self.app.stored())
        self.assertEqual(self.app.sql(f"""SELECT count(*) FROM "File" WHERE "id" = '{file["id"]}'"""), "0")
        r = self.app.upload(("e.bin", "text/plain", b"x"), headers={"x-zipline-deletes-at": "yesterday"})
        self.check(r, 400, error(1001, "bad options[x-zipline-deletes-at]: Invalid expiry date", 400))

    def test_view_limit(self):
        [file] = self.app.uploaded(("v.bin", "application/octet-stream", b"twice"),
                                   headers={"x-zipline-max-views": "2"})
        path = f"/raw/{file['name']}"
        self.assertEqual([self.app.get(path).status for _ in range(3)], [200, 200, 404])
        self.assertNotIn(file["name"], self.app.stored())

    def test_view_limit_under_contention(self):
        [file] = self.app.uploaded(("v.bin", "application/octet-stream", b"x" * 1000),
                                   headers={"x-zipline-max-views": "5"})
        sockets = [socket.create_connection(("127.0.0.1", self.app.port), timeout=30) for _ in range(40)]
        for s in sockets:
            s.sendall(f"GET /raw/{file['name']} HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n".encode())
        statuses = []
        for s in sockets:
            with s, s.makefile("rb") as f:
                statuses.append(int(f.read().split()[1]))
        self.assertEqual(statuses.count(200), 5, statuses)

    def test_views_are_counted_once_per_client(self):
        [file] = self.app.uploaded(("c.bin", "application/octet-stream", b"0123456789"))
        for _ in range(3):
            self.app.get(f"/raw/{file['name']}", headers={"user-agent": "one"})
        self.app.get(f"/raw/{file['name']}", headers={"user-agent": "two"})
        self.app.get(f"/raw/{file['name']}", headers={"user-agent": "three", "range": "bytes=5-"})
        self.assertEqual(self.app.sql(f"""SELECT "views" FROM "File" WHERE "id" = '{file["id"]}'"""), "2")

    def test_hostile_names(self):
        for filename in ("../../etc/passwd", "/etc/passwd", "a\\\\b.txt", "..", ".thumbnail-x"):
            with self.subTest(filename):
                r = self.app.upload((filename, "text/plain", b"x"),
                                    headers={"x-zipline-format": "name", "x-zipline-original-name": "true"})
                self.assertIn(r.status, (200, 400), r)
                if r.status == 200:
                    [file] = r.json["files"]
                    self.assertNotIn("/", file["name"])
                    self.assertNotIn("\\", file["name"])
        for header in ("..%2f..%2fx", "a%2Fb", "%00", "%ff"):
            with self.subTest(header):
                r = self.app.upload(("a.txt", "text/plain", b"x"), headers={"x-zipline-filename": header})
                self.check(r, 400)
        r = self.app.upload(("a.txt", "text/plain", b"x"), headers={"x-zipline-file-extension": "a/../b"})
        self.check(r, 400)
        outside = os.listdir(self.app.directory.name)
        self.assertEqual(sorted(outside), ["log", "tmp", "uploads"])
        for path in ("/raw/..", "/raw/%2e%2e", "/raw/..%2f..%2flog", "/raw/%00", "/u/%2e%2e%2flog"):
            with self.subTest(path):
                self.check(self.app.get(path), 404)

    def test_upload_refusals(self):
        r = self.app.upload(("a.txt", "text/plain", b"x"), auth=False)
        self.check(r, 401)
        self.check(self.app.upload(), 400, error(1062, "No files in multipart/form-data request", 400))
        self.check(self.app.post("/api/upload", body=b"x", auth=True), 400)
        r = self.app.post("/api/upload", body=b"--x\r\nbroken", auth=True,
                          headers={"content-type": "multipart/form-data; boundary=x"})
        self.check(r, 400)
        r = self.app.upload(("a.txt", "text/plain", b"x"), headers={"x-zipline-max-views": "-1"})
        self.check(r, 400)

    def test_hostile_multipart(self):
        rng = random.Random(7)
        head = (b'--bb\r\nContent-Disposition: form-data; name="file"; filename="f.txt"\r\n'
                b"Content-Type: text/plain\r\n\r\nhello\r\n--bb--\r\n")
        for _ in range(600):
            data = bytearray(head)
            for _ in range(rng.randint(1, 5)):
                at = rng.randrange(len(data))
                data[at : at + rng.randint(0, 4)] = rng.choice(
                    (rng.randbytes(rng.randint(0, 4)), b"\r\n", b"--bb", b'"', b";", b"filename*=UTF-8''%")
                )
            r = self.app.post("/api/upload", body=bytes(data), auth=True,
                              headers={"content-type": "multipart/form-data; boundary=bb"})
            self.assertIn(r.status, (200, 400), (bytes(data), r))
        self.check(self.app.get("/api/healthcheck"), 200, {"pass": True})

    def test_client_gives_up_mid_upload(self):
        before = self.app.stored()
        with socket.create_connection(("127.0.0.1", self.app.port), timeout=10) as s:
            s.sendall(
                f"POST /api/upload HTTP/1.1\r\nHost: t\r\nAuthorization: {self.app.token}\r\n"
                "Content-Type: multipart/form-data; boundary=bb\r\nContent-Length: 100000\r\n\r\n"
                '--bb\r\nContent-Disposition: form-data; name="file"; filename="f"\r\n\r\npartial'.encode()
            )
            s.shutdown(socket.SHUT_WR)
            s.recv(65536)
        time.sleep(0.2)
        self.assertEqual(self.app.stored(), before)


class Limits(Base):
    env = {
        "FILES_MAX_FILE_SIZE": "1kb",
        "FILES_DISABLED_EXTENSIONS": "exe, .bat",
        "FILES_DISABLED_TYPES": "application/x-bad",
        "FILES_MAX_EXPIRATION": "1d",
    }

    def test_size(self):
        self.app.uploaded(("a.bin", "application/octet-stream", b"x" * 1024))
        r = self.app.upload(("a.bin", "text/plain", b"ok"), ("b.bin", "text/plain", b"x" * 1025))
        self.check(r, 413, error(
            5001, "file[1]: File size is too large. Maximum file size is 1024 bytes", 413))
        self.assertEqual(len(self.app.stored()), 1)

    def test_disabled(self):
        for name in ("a.exe", "a.BAT"):
            self.check(self.app.upload((name, "text/plain", b"x")), 400)
        self.check(self.app.upload(("a.txt", "Application/X-Bad; q=1", b"x")), 400)

    def test_expiry_is_capped(self):
        self.check(self.app.upload(("a", "text/plain", b"x"), headers={"x-zipline-deletes-at": "2d"}), 400)
        self.check(self.app.upload(("a", "text/plain", b"x"), headers={"x-zipline-deletes-at": "never"}), 400)

    def test_quota(self):
        user = self.app.sql('SELECT "id" FROM "User"')
        self.app.sql(
            'INSERT INTO "UserQuota" ("id", "updatedAt", "filesQuota", "maxFiles", "maxUrls", "userId") '
            f"VALUES ('q', now(), 'BY_FILES', 0, 1, '{user}')"
        )
        try:
            self.check(self.app.upload(("a", "text/plain", b"x")), 413)
            url = {"destination": "https://example.com"}
            self.check(self.app.post("/api/user/urls", json_body=url, auth=True), 200)
            r = self.app.post("/api/user/urls", json_body=url, auth=True)
            self.check(r, 403, error(3012, "Shortening this URL would exceed your quota of 1 URLs.", 403))
        finally:
            self.app.sql('DELETE FROM "UserQuota"')


class Urls(Base):
    def create(self, body, **headers):
        r = self.app.post("/api/user/urls", json_body=body, auth=True,
                          headers={name.replace("_", "-"): value for name, value in headers.items()})
        return self.check(r, 200)

    def test_shorten_and_follow(self):
        url = self.create({"destination": "https://example.com/a?b=c&d=\u00e9"}).json
        self.assertRegex(url["code"], r"^[A-Za-z0-9]{6}$")
        self.assertEqual(url["url"], f"http://127.0.0.1:{self.app.port}/go/{url['code']}")
        self.assertNotIn("password", url)
        for key in (url["code"], url["id"]):
            r = self.check(self.app.get(f"/go/{key}"), 302)
            self.assertEqual(r.headers["location"], "https://example.com/a?b=c&d=%C3%A9")
        self.assertEqual(self.app.sql(f"""SELECT "views" FROM "Url" WHERE "id" = '{url["id"]}'"""), "2")
        self.check(self.app.get("/go/nothing"), 404)

    def test_vanity_and_editing(self):
        url = self.create({"destination": "https://example.com", "vanity": " my-link "}).json
        self.assertEqual(url["vanity"], "my-link")
        r = self.app.post("/api/user/urls", auth=True,
                          json_body={"destination": "https://example.org", "vanity": "my-link"})
        self.check(r, 400, error(1042, "Vanity already taken", 400))
        path = f"/api/user/urls/{url['id']}"
        self.assertEqual(self.check(self.app.get(path, auth=True), 200).json["vanity"], "my-link")
        other = self.create({"destination": "https://example.net", "vanity": "second"}).json
        r = self.app.request("PATCH", f"/api/user/urls/{other['id']}", json_body={"vanity": "my-link"}, auth=True)
        self.check(r, 400, error(1041, "Vanity already exists", 400))
        r = self.app.request("PATCH", path, json_body={"destination": "https://example.org", "maxViews": 9}, auth=True)
        self.assertEqual((self.check(r, 200).json["maxViews"], r.json["vanity"]), (9, "my-link"))
        self.assertEqual(self.app.get("/go/my-link").headers["location"], "https://example.org")
        r = self.app.request("PATCH", path, json_body={"enabled": False}, auth=True)
        self.check(r, 200)
        self.check(self.app.get("/go/my-link"), 404)

        found = self.check(self.app.get("/api/user/urls?searchField=vanity&searchQuery=MY-", auth=True), 200).json
        self.assertEqual([(u["id"], u["password"]) for u in found], [(url["id"], False)])
        self.assertEqual(self.app.get("/api/user/urls?searchQuery=%25zz", auth=True).json, [])

        self.check(self.app.request("DELETE", path, auth=True), 200)
        self.check(self.app.get(path, auth=True), 404, error(9002, "Not found", 404))
        self.check(self.app.request("DELETE", path, auth=True), 404)

    def test_what_may_not_be_shortened(self):
        for destination in ("javascript:alert(1)", "ftp://example.com", "http://localhost/", "http://127.0.0.1",
                            "https://exa mple.com", "https://example.com\r\nx: y", "", "https://-a.com"):
            with self.subTest(destination):
                r = self.app.post("/api/user/urls", json_body={"destination": destination}, auth=True)
                self.check(r, 400)
        for vanity in ("api", "API/x", "raw", "/x", "x" * 101, "  "):
            with self.subTest(vanity):
                r = self.app.post("/api/user/urls", auth=True,
                                  json_body={"destination": "https://example.com", "vanity": vanity})
                self.check(r, 400)
        self.check(self.app.post("/api/user/urls", json_body={"destination": "https://example.com"}), 401)

    def test_password_and_view_limit(self):
        url = self.create({"destination": "https://example.com/hidden"}, x_zipline_password="open sesame",
                          x_zipline_max_views="2").json
        r = self.check(self.app.get(f"/go/{url['code']}"), 302)
        self.assertEqual(r.headers["location"], f"/view/url/{url['id']}")
        self.assertIn(b'type="password"', self.check(self.app.get(r.headers["location"]), 403).body)
        refused = error(9002, "Not found", 404)
        api = f"/api/user/urls/{url['code']}/password"
        self.check(self.app.post(api, json_body={"password": "no"}), 404, refused)
        token = self.check(self.app.post(api, json_body={"password": "open sesame"}), 200).json["token"]
        r = self.check(self.app.get(f"/go/{url['code']}?token={token}"), 302)
        self.assertEqual(r.headers["location"], "https://example.com/hidden")
        form = {"content-type": "application/x-www-form-urlencoded"}
        r = self.check(self.app.post(f"/view/url/{url['id']}", body=b"password=open+sesame", headers=form), 303)
        self.check(self.app.get(r.headers["location"]), 302)
        self.check(self.app.get(r.headers["location"]), 404)
        self.assertEqual(self.app.sql(f"""SELECT count(*) FROM "Url" WHERE "id" = '{url["id"]}'"""), "0")

    def test_view_page_of_a_url(self):
        url = self.create({"destination": "https://example.com/once"}, x_zipline_max_views="1").json
        r = self.check(self.app.get(f"/view/url/{url['code']}"), 301)
        self.assertEqual(r.headers["location"], "https://example.com/once")
        self.assertEqual(self.app.get(f"/view/url/{url['code']}").status, 404)
        self.check(self.app.get("/view/url/nothing"), 404)

    def test_discord_crawler_and_plain_reply(self):
        r = self.create({"destination": "https://example.com", "discordPreviewMode": "none"},
                        x_zipline_no_json="true", x_zipline_domain="s.example.com")
        self.assertRegex(r.body.decode(), r"^http://s\.example\.com/go/\w{6}$")
        code = r.body.decode().rsplit("/", 1)[1]
        r = self.check(self.app.get(f"/go/{code}", headers={"user-agent": "Mozilla (compatible; Discordbot/2.0)"}), 200)
        self.assertIn(b"noindex", r.body)
        self.check(self.app.get(f"/go/{code}"), 302)


class ChunkedUploads(Base):
    env = {"ZIPLINE_WORKERS": "1"}

    def piece(self, start, data, total, token=None, headers=None, auth=True):
        boundary = "chunk"
        body = (f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="p"\r\n'
                "Content-Type: text/plain\r\n\r\n").encode() + data + f"\r\n--{boundary}--\r\n".encode()
        headers = {
            "content-type": f"multipart/form-data; boundary={boundary}",
            "content-range": f"bytes {start}-{start + len(data) - 1}/{total}",
            "x-zipline-p-filename": "pieces.txt",
            "x-zipline-p-content-type": "text/plain",
            "x-zipline-p-content-length": str(total),
            "x-zipline-p-lastchunk": "true" if start + len(data) == total else "false",
            **({"x-zipline-p-token": token} if token else {}),
            **(headers or {}),
        }
        return self.app.post("/api/upload/partial", body=body, headers=headers, auth=auth)

    def token(self, *args, **kwargs):
        r = self.piece(*args, **kwargs)
        self.assertEqual(r.status, 200, r)
        return r.json["partialToken"]

    def stored_partials(self):
        return [name for name in os.listdir(self.app.temp) if name.startswith("zipline_partial_")]

    def test_pieces_become_one_file(self):
        data = os.urandom(70000)
        token = self.token(0, data[:30000], len(data))
        token = self.token(30000, data[30000:60000], len(data), token)
        self.assertEqual(len(self.stored_partials()), 1)
        r = self.piece(60000, data[60000:], len(data), token)
        self.assertEqual(r.status, 200, r)
        self.assertNotIn("partialToken", r.json)
        self.assertEqual(self.check(self.app.get("/raw/" + r.json["files"][0]["name"]), 200).body, data)

    def test_a_signed_in_chunk_after_an_anonymous_one(self):
        # one worker: what the first leaves behind must not reach the second
        r = self.app.post("/api/user/file-requests", json_body={"name": "r"}, auth=True)
        key = r.json["id"]
        anonymous = {"x-zipline-file-request": key}
        token = self.token(0, b"ab", 4, headers=anonymous, auth=False)
        mine = self.token(0, b"cd", 4)
        self.assertEqual(self.piece(2, b"ef", 4, token, headers=anonymous, auth=False).status, 200)
        self.assertEqual(self.piece(2, b"gh", 4, mine).status, 200)

    def test_a_token_is_for_its_own_upload_and_works_once(self):
        token = self.token(0, b"ab", 6)
        other = {"authorization": "nonsense"}
        self.check(self.piece(2, b"cd", 6, token, headers=other, auth=False), 401)
        second = self.token(2, b"cd", 6, token)
        self.assertEqual(self.piece(4, b"ef", 6, token).json["code"], 1003)
        self.assertEqual(self.piece(4, b"ef", 6, second).status, 200)

    def test_a_client_that_gives_up_leaves_nothing(self):
        token = self.token(0, b"a" * 100, 300000)
        connection = socket.create_connection(("127.0.0.1", self.app.port))
        connection.sendall((
            "POST /api/upload/partial HTTP/1.1\r\nHost: x\r\n"
            f"Authorization: {self.app.token}\r\n"
            "Content-Type: multipart/form-data; boundary=chunk\r\n"
            "Content-Range: bytes 100-200099/300000\r\n"
            "x-zipline-p-filename: pieces.txt\r\nx-zipline-p-content-type: text/plain\r\n"
            "x-zipline-p-content-length: 300000\r\nx-zipline-p-lastchunk: false\r\n"
            f"x-zipline-p-token: {token}\r\nContent-Length: 200200\r\n\r\n"
            '--chunk\r\nContent-Disposition: form-data; name="file"; filename="p"\r\n\r\n'
        ).encode() + b"b" * 5000)
        connection.close()
        deadline = time.monotonic() + 10
        while os.listdir(self.app.temp) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(os.listdir(self.app.temp), [])
        self.assertEqual(self.piece(100, b"c", 300000, token).json["code"], 1003)


class Exports(Base):
    def archive(self, path):
        r = self.check(self.app.get(path, cookie=self.cookie), 200)
        with zipfile.ZipFile(io.BytesIO(r.body)) as z:
            self.assertIsNone(z.testzip())
            return {name: z.read(name) for name in z.namelist()}

    def test_everything_a_user_has(self):
        self.app.sql('DELETE FROM "File"')
        sent = {}
        for number in range(40):
            data = f"file number {number}".encode()
            [file] = self.app.uploaded((f"{number}.bin", "application/octet-stream", data))
            sent[file["name"]] = data
        r = self.app.post("/api/user/export", cookie=self.cookie)
        self.check(r, 200, {"running": True})
        [row] = self.check(self.app.get("/api/user/export", cookie=self.cookie), 200).json
        self.assertEqual((row["completed"], row["files"]), (True, 40))
        found = self.archive("/api/user/export?id=" + row["id"])
        self.assertEqual(found, sent)
        self.assertEqual(os.listdir(self.app.temp), [row["path"]])
        r = self.app.request("DELETE", "/api/user/export?id=" + row["id"], cookie=self.cookie)
        self.check(r, 200, {"deleted": True})

    def test_a_folder_name_stays_inside_the_archive(self):
        def folder(name, **extra):
            r = self.app.post("/api/user/folders", json_body={"name": name, **extra}, cookie=self.cookie)
            return self.check(r, 200).json["id"]
        top = folder("top")
        inner = folder("../..", parentId=top)
        dots = folder("..", parentId=inner)
        [file] = self.app.uploaded(("a.bin", "application/octet-stream", b"a"),
                                   headers={"x-zipline-folder": dots})
        self.assertEqual(self.archive(f"/api/user/folders/{top}/export"), {f".._../_/{file['name']}": b"a"})


class SharedRoot(Base):
    env = {"FILES_ROUTE": "/", "URLS_ROUTE": "/", "FILES_EXTENSIONLESS_URLS": "true"}

    def test_both_at_the_root(self):
        [file] = self.app.uploaded(("a.bin", "application/octet-stream", b"file"),
                                   headers={"x-zipline-filename": "report"})
        self.assertEqual(file["url"], f"http://127.0.0.1:{self.app.port}/report.bin")
        self.assertEqual(self.check(self.app.get("/report.bin"), 200).body, b"file")
        self.assertEqual(self.check(self.app.get("/report"), 200).body, b"file")
        url = {"destination": "https://example.com", "vanity": "report"}
        self.check(self.app.post("/api/user/urls", json_body=url, auth=True), 400)
        url["vanity"] = "link"
        self.check(self.app.post("/api/user/urls", json_body=url, auth=True), 200)
        self.check(self.app.get("/link"), 302)
        r = self.app.upload(("a.bin", "text/plain", b"x"), headers={"x-zipline-filename": "link"})
        self.check(r, 400)  # as "link.bin" would answer to /link, the short URL
        # the server's own pages come before the files and URLs that share "/"
        self.assertEqual(self.check(self.app.get("/dashboard"), 303).headers["location"], "/auth/login")
        self.check(self.app.get("/robots.txt"), 200)


if __name__ == "__main__":
    if not shutil.which("docker") or docker("image", "inspect", IMAGE, check=False).returncode:
        print(f"application tests SKIPPED: need Docker and the {IMAGE} image (docker pull {IMAGE})")
        sys.exit(0)
    Postgres.start()
    try:
        unittest.main()
    finally:
        Postgres.stop()
