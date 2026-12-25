"""Upstream and the rewrite side by side, each on its own database: the same
requests go to both, and status, headers, bodies and rows are compared, leaving
out what differs by nature (ids, random names, times, tokens, ports).

    python3 -I tests/differential/app.py build/zipline ../zipline

Needs Docker, node and the upstream checkout with its node_modules. Upstream
runs from a temporary copy, so nothing is written into the checkout's sources.
"""

import difflib
import glob
import http.client
import json
import os
import io
import re
import zipfile
import shutil
import struct
import zlib
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "database"))
from harness import IMAGE, SECRET, Bucket, Mock, Postgres, docker, free_port  # noqa: E402

sys.path.insert(0, HERE)
from features import features  # noqa: E402
from ctl import ctl  # noqa: E402
from ratelimit import ratelimits  # noqa: E402
from webhooks import ENV as HOOKS, webhooks  # noqa: E402
from oauth import Provider, env as oauth_env, oauth
from s3 import env as s3_env, s3
from mfa import ENV as MFA, mfa, mfa_off
from views import view_pages

BINARY = os.path.abspath(sys.argv[1])
UPSTREAM = os.path.abspath(sys.argv[2])

SETTINGS = {
    "FILES_MAX_FILE_SIZE": "100kb",
    "FILES_DISABLED_EXTENSIONS": "exe",
    "FILES_DISABLED_TYPES": "application/x-bad",
    "FILES_REMOVE_GPS_METADATA": "false",
    "PWA_ENABLED": "true",
    "PWA_TITLE": "Compared",
    "RATELIMIT_ENABLED": "false",
    "FEATURES_USER_REGISTRATION": "true",
    "FEATURES_THUMBNAILS_ENABLED": "false",    # its worker needs upstream's build output
    "TASKS_DELETE_INTERVAL": "2s",
    "TASKS_MAX_VIEWS_INTERVAL": "2s",
    "TASKS_CLEAR_INVITES_INTERVAL": "2s",
}
HEADERS = (
    "content-type", "location", "content-disposition", "content-range", "accept-ranges",
    "x-content-type-options", "content-security-policy", "cache-control",
)
USERNAME, PASSWORD = "admin", "correct horse battery"


class Side:
    def __init__(self, name, directory, command, cwd, extra):
        self.name = name
        self.database = Postgres.new_database()
        self.port = free_port()
        self.log = os.path.join(directory, f"{name}.log")
        env = {
            "PATH": os.environ["PATH"],
            "HOME": directory,
            "CORE_SECRET": SECRET,
            "CORE_PORT": str(self.port),
            "CORE_HOSTNAME": "127.0.0.1",
            "DATABASE_URL": Postgres.url(self.database),
            "DATASOURCE_TYPE": "local",
            "DATASOURCE_LOCAL_DIRECTORY": os.path.join(directory, f"{name}-uploads"),
            "CORE_TEMP_DIRECTORY": os.path.join(directory, f"{name}-tmp"),
            **SETTINGS,
            **extra,
        }
        with open(self.log, "wb") as log:
            self.process = subprocess.Popen(command, cwd=cwd, env=env, stdout=log, stderr=log, start_new_session=True)
        deadline = time.monotonic() + 120
        while True:
            try:
                if self.request("GET", "/api/healthcheck")[0] == 200:
                    break
            except OSError:
                pass
            if self.process.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError(f"{name} did not start:\n{self.output()}")
            time.sleep(0.2)
        self.vars = {}
        self.env, self.cwd = env, cwd
        self.ctl = [command[0], "ctl"] if len(command) == 1 else command[:-1] + ["./src/ctl"]

    def output(self):
        with open(self.log, errors="replace") as f:
            return f.read()[-int(os.environ.get("SHOW_LOG") or 6000):]

    def close(self):
        if self.process.poll() is None:
            os.killpg(self.process.pid, signal.SIGTERM)
        try:
            self.process.wait(20)
        except subprocess.TimeoutExpired:
            os.killpg(self.process.pid, signal.SIGKILL)

    def request(self, method, path, body=None, headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        try:
            connection.request(method, path, body, headers or {})
            r = connection.getresponse()
            return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read()
        except (OSError, http.client.HTTPException) as error:
            # still an OSError, which the wait for start-up expects
            raise ConnectionError(f"{self.name} did not answer {method} {path}: {error!r}") from error
        finally:
            connection.close()

    def sql(self, statement):
        return Postgres.psql(self.database, statement)


TIME = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z")


def scrub(text, side):
    """Replace what may differ between the two servers, keeping its shape."""
    text = text.replace(str(side.port), "PORT")
    text = TIME.sub("TIME", text)
    for name, value in sorted(side.vars.items(), key=lambda item: -len(item[1])):
        text = text.replace(value, "{" + name + "}")
    return text


def unzipped(raw, side):
    """The names and contents of an archive; upstream compresses, the rewrite stores."""
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        assert archive.testzip() is None, f"{side.name}: a bad checksum"
        entries = []
        for name in archive.namelist():
            text = re.sub(r"^[a-z0-9]{24}_", "ID_", name)
            text = re.sub(r"(^|_)[A-Za-z0-9]{6}(\.[A-Za-z]+)?$", r"\1RANDOM\2", text)
            entries.append([text, archive.read(name).decode("latin-1")])
        return sorted(entries)


def normalise(value, side, key=None):
    if isinstance(value, dict):
        # "dev" marks upstream's development mode, in which it runs here
        return {k: normalise(v, side, k) for k, v in value.items() if k != "dev"}
    if key == "tampered":
        return sorted(value)  # the order the variables were read in
    if isinstance(value, list):
        return [normalise(v, side, key) for v in value]
    if isinstance(value, str):
        if key in ("id", "userId") and re.fullmatch(r"[a-z0-9]{20,40}|[A-Za-z0-9]{32}", value):
            return "ID"
        if key in ("token", "partialToken") or (key == "code" and len(value) == 6):
            return "RANDOM"
        value = scrub(value, side)
        if key in ("name", "url", "originalName"):
            value = re.sub(r"(^|/)[A-Za-z0-9]{6}(\.[A-Za-z]+)?$", r"\1RANDOM\2", value)
        return value
    return value


class Differential:
    def __init__(self, ours, theirs):
        self.sides = (ours, theirs)
        self.failures = []
        self.known = []
        self.compared = 0

    def check(self, label, method, path, body=None, headers=None, json_body=None, compare_body=True, save=None,
              not_found=False, known=None, ignore=()):
        """path, headers and bodies may be callables taking the side.

        not_found: a 404 outside /api, which upstream answers with its web app;
        only status and headers besides the type count. known: why the two are
        expected to differ."""
        results = []
        for side in self.sides:
            value = lambda x: x(side) if callable(x) else x
            h = {k: value(v) for k, v in (value(headers) or {}).items()}
            data = value(body)
            if json_body is not None:
                data = json.dumps(value(json_body)).encode()
                h["content-type"] = "application/json"
            status, received, raw = side.request(method, value(path), data, h)
            if save and status == 200:
                save(side, received, raw)
            shown = {"status": status}
            shown.update({k: scrub(received[k], side) for k in HEADERS if k in received})
            if "location" in shown:
                shown["location"] = re.sub(r"^/view/url/[a-z0-9]+$", "/view/url/ID", shown["location"])
            if "set-cookie" in received:
                shown["set-cookie"] = scrub(received["set-cookie"].split("=")[0], side)
            if compare_body:
                if status == 200 and received.get("content-type", "").startswith("application/zip"):
                    shown["body"] = unzipped(raw, side)
                elif received.get("content-type", "").startswith("application/json") and raw:
                    shown["body"] = normalise(json.loads(raw), side)
                else:
                    shown["body"] = scrub(raw.decode("latin-1"), side)[:400]
            for name in ignore:  # headers only one side means to send
                shown.pop(name, None)
            if not_found:
                shown.pop("content-type", None)
                shown.pop("body", None)
            results.append(shown)
        if known:
            self.known.append(f"{label}: {known}" + ("" if results[0] != results[1] else " (now identical)"))
        else:
            self.compare(f"{label}: {method}", *results)

    def compare(self, label, ours, theirs):
        self.compared += 1
        if ours != theirs:
            a = json.dumps(theirs, indent=1, sort_keys=True).splitlines()
            b = json.dumps(ours, indent=1, sort_keys=True).splitlines()
            self.failures.append(label + "\n" + "\n".join(difflib.unified_diff(a, b, "upstream", "rewrite", lineterm="", n=2)))

    def rows(self, label, query):
        self.compare(label, *(scrub(side.sql(query), side) for side in self.sides))


def multipart(*files):
    body = b""
    for filename, content_type, data in files:
        body += (
            f'--bb\r\nContent-Disposition: form-data; name="file"; filename="{filename}"\r\n'
            f"Content-Type: {content_type}\r\n\r\n"
        ).encode() + data + b"\r\n"
    return body + b"--bb--\r\n"


MULTIPART = "multipart/form-data; boundary=bb"
auth = {"authorization": lambda side: side.token}


def small_png(width=40, height=30):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + bytes(v for x in range(width) for v in (x * 6 % 256, y * 8 % 256, 90))
                    for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def scenario(d):
    credentials = {"username": USERNAME, "password": PASSWORD}
    d.check("web app manifest", "GET", "/manifest.json")
    d.check("setup state", "GET", "/api/setup")
    d.check("setup without password", "POST", "/api/setup", json_body={"username": "x"}, compare_body=False)
    d.check("setup", "POST", "/api/setup", json_body=credentials, compare_body=False)
    d.check("setup again (get)", "GET", "/api/setup")
    d.check("setup again (post)", "POST", "/api/setup", json_body=credentials)

    d.check("login, wrong password", "POST", "/api/auth/login", json_body={**credentials, "password": "no"})
    d.check("login, unknown user", "POST", "/api/auth/login", json_body={**credentials, "username": "no"})
    d.check("login, not JSON", "POST", "/api/auth/login", body=b"{", headers={"content-type": "application/json"},
            compare_body=False)
    d.check("login", "POST", "/api/auth/login", json_body=credentials,
            save=lambda side, h, raw: setattr(side, "cookie", h["set-cookie"].split(";")[0]))
    cookie = {"cookie": lambda side: side.cookie}
    for side in d.sides:
        status, _, raw = side.request("GET", "/api/user/token", None, {"cookie": side.cookie})
        side.token = json.loads(raw)["token"]
        side.vars["user"] = side.sql('SELECT "id" FROM "User"')

    d.check("who, cookie", "GET", "/api/user", headers=cookie)
    d.check("who, token", "GET", "/api/user", headers=auth)
    d.check("who, nobody", "GET", "/api/user")
    d.check("who, bad token", "GET", "/api/user", headers={"authorization": "x.y"})

    def upload(label, files, extra=None, **kwargs):
        d.check(label, "POST", "/api/upload", body=multipart(*files),
                headers={**auth, "content-type": MULTIPART, **(extra or {})}, **kwargs)

    def remember(key):
        def save(side, headers, raw):
            file = json.loads(raw)["files"][0]
            side.vars[key] = urllib.parse.urlsplit(file["url"]).path.rsplit("/", 1)[1]
            side.vars[key + "_id"] = file["id"]
        return save

    data = bytes(range(256)) * 8
    upload("upload", [("pic.png", "image/png", data)], save=remember("pic"))
    upload("upload text", [("note.txt", "text/plain", b"hello\n")], save=remember("note"))
    upload("upload keeping the name", [("My File (1).bin", "application/octet-stream", b"named")],
           {"x-zipline-format": "name", "x-zipline-original-name": "true"}, save=remember("named"))
    upload("upload, name taken", [("My File (1).bin", "application/octet-stream", b"x")],
           {"x-zipline-format": "name"})
    upload("upload two, plain reply", [("a.txt", "text/plain", b"a"), ("b.tar.gz", "application/gzip", b"b")],
           {"x-zipline-no-json": "true", "x-zipline-format": "name", "x-zipline-domain": "d.example.com"})
    upload("upload never expiring", [("n.bin", "application/octet-stream", b"n")],
           {"x-zipline-deletes-at": "never"})
    upload("upload expiring", [("x.bin", "application/octet-stream", b"x")], {"x-zipline-deletes-at": "1d"})
    upload("upload with a chosen name", [("z.jpg", "image/jpeg", b"z")],
           {"x-zipline-filename": "chosen%20one", "x-zipline-file-extension": "jpeg"})
    upload("upload without a type", [("q", "", b"q")], {"x-zipline-format": "name"})
    for name, value in (
        ("x-zipline-deletes-at", "tomorrow"), ("x-zipline-format", "nonsense"), ("x-zipline-max-views", "-1"),
        ("x-zipline-image-compression-percent", "101"), ("x-zipline-image-compression-type", "bmp"),
        ("x-zipline-filename", "a%2Fb"), ("x-zipline-file-extension", "a/b"), ("x-zipline-folder", "nope"),
        ("content-range", "bytes 0-1/2"),
    ):
        upload(f"upload with {name}: {value}", [("a.bin", "application/octet-stream", b"a")], {name: value})
    for name, value in (("type", "bmp"), ("percent", "101"), ("percent", "-1"), ("percent", "x")):
        upload(f"compression {name} {value}", [("c.png", "image/png", small_png())],
               {f"x-zipline-image-compression-{name}": value})
    upload("upload disabled extension", [("a.exe", "application/octet-stream", b"a")])
    upload("upload disabled type", [("a.bin", "application/x-bad", b"a")])
    upload("upload too large", [("big.bin", "application/octet-stream", b"x" * 102401)],
           known="upstream loses the size error and reports that there were no files")
    d.check("upload no files", "POST", "/api/upload", body=b"--bb--\r\n",
            headers={**auth, "content-type": MULTIPART})
    d.check("upload not multipart", "POST", "/api/upload", body=b"x", headers={**auth, "content-type": "text/plain"})
    d.check("upload unauthenticated", "POST", "/api/upload", body=multipart(("a", "text/plain", b"a")),
            headers={"content-type": MULTIPART})

    for label, path, extra in (
        ("raw", "/raw/{pic}", {}), ("files route", "/u/{pic}", {}), ("raw text", "/raw/{note}", {}),
        ("files route text", "/u/{note}", {}), ("raw named", "/raw/{named}", {}),
        ("raw named download", "/raw/{named}?download=true", {}), ("download", "/raw/{pic}?download=1", {}),
        ("range", "/raw/{pic}", {"range": "bytes=0-99"}), ("open range", "/raw/{pic}", {"range": "bytes=2000-"}),
        ("suffix range", "/raw/{pic}", {"range": "bytes=-10"}),
        ("bad range", "/raw/{pic}", {"range": "bytes=5000-"}), ("backwards range", "/raw/{pic}", {"range": "bytes=9-1"}),
    ):
        d.check(label, "GET", lambda side, path=path: path.format(**{k: urllib.parse.quote(v, safe="%")
                                                                    for k, v in side.vars.items()}), headers=extra)
    d.check("head", "HEAD", lambda side: f"/raw/{side.vars['pic']}")
    d.check("missing file", "GET", "/raw/nothing.png", not_found=True)
    # "/" and "/r/:id" are not compared: upstream's development server takes them over
    d.check("robots", "GET", "/robots.txt")

    # passwords
    upload("upload with password", [("s.bin", "application/octet-stream", b"secret")],
           {"x-zipline-password": "hunter2"}, save=remember("secret"))
    d.check("locked", "GET", lambda side: f"/raw/{side.vars['secret']}")
    d.check("locked, files route", "GET", lambda side: f"/u/{side.vars['secret']}")
    api = lambda side: f"/api/user/files/{side.vars['secret']}/password"
    d.check("wrong password", "POST", api, json_body={"password": "no"})
    d.check("password of nothing", "POST", "/api/user/files/nothing/password", json_body={"password": "no"})
    d.check("no password given", "POST", api, json_body={}, compare_body=False)
    d.check("right password", "POST", api, json_body={"password": "hunter2"},
            save=lambda side, h, raw: setattr(side, "access", json.loads(raw)["token"]))
    d.check("unlocked", "GET", lambda side: f"/raw/{side.vars['secret']}?token={side.access}")

    upload("upload with view limit", [("v.bin", "application/octet-stream", b"v")],
           {"x-zipline-max-views": "1"}, save=remember("limited"))
    d.check("first view", "GET", lambda side: f"/raw/{side.vars['limited']}")
    d.check("over the limit", "GET", lambda side: f"/raw/{side.vars['limited']}", not_found=True)

    d.rows("file rows", """
        SELECT CASE WHEN "name" ~ '^[A-Za-z0-9]{6}\\.' THEN regexp_replace("name", '^[^.]+', 'RANDOM') ELSE "name" END,
               "originalName", "type", "size", "maxViews", "views", "password" IS NOT NULL,
               CASE WHEN "deletesAt" IS NULL THEN 'keeps' ELSE 'expires' END, "favorite", "anonymous",
               "discordPreviewMode"
        FROM "File" ORDER BY "createdAt", "size", "name" """)

    # short URLs
    def remember_url(key):
        def save(side, headers, raw):
            url = json.loads(raw)
            side.vars[key + "_id"] = url["id"]
            side.vars[key] = url["code"]
        return save

    target = "https://example.com/page?q=1#h"
    d.check("shorten", "POST", "/api/user/urls", json_body={"destination": target}, headers=auth,
            save=remember_url("short"))
    d.check("shorten with vanity", "POST", "/api/user/urls", json_body={"destination": target, "vanity": "mine"},
            headers=auth, save=remember_url("mine"))
    d.check("vanity taken", "POST", "/api/user/urls", json_body={"destination": target, "vanity": "mine"}, headers=auth)
    d.check("shorten, plain reply", "POST", "/api/user/urls", json_body={"destination": target, "vanity": "plain"},
            headers={**auth, "x-zipline-no-json": "true", "x-zipline-domain": "s.example.com"})
    for label, body in (
        ("javascript URL", {"destination": "javascript:alert(1)"}), ("localhost", {"destination": "http://localhost"}),
        ("no destination", {}), ("reserved vanity", {"destination": target, "vanity": "api"}),
        ("slash vanity", {"destination": target, "vanity": "/x"}),
        ("long vanity", {"destination": target, "vanity": "x" * 101}),
    ):
        d.check(label, "POST", "/api/user/urls", json_body=body, headers=auth, compare_body=False)
    d.check("follow code", "GET", lambda side: f"/go/{side.vars['short']}")
    d.check("follow vanity", "GET", "/go/mine")
    d.check("follow id", "GET", lambda side: f"/go/{side.vars['short_id']}")
    d.check("follow nothing", "GET", "/go/nothing", not_found=True)

    def listed(side, headers, raw):
        side.listed = sorted(json.loads(raw), key=lambda u: u["destination"] + str(u["vanity"]))

    d.check("list", "GET", "/api/user/urls", headers=auth, compare_body=False, save=listed)
    d.compare("list contents", *(normalise(side.listed, side) for side in d.sides))
    d.check("search", "GET", "/api/user/urls?searchField=vanity&searchQuery=MIN", headers=auth)
    d.check("bad search field", "GET", "/api/user/urls?searchField=password", headers=auth, compare_body=False)
    one = lambda side: f"/api/user/urls/{side.vars['mine_id']}"
    d.check("get url", "GET", one, headers=auth)
    d.check("get nothing", "GET", "/api/user/urls/nothing", headers=auth)
    d.check("patch", "PATCH", one, json_body={"maxViews": 5, "destination": "https://example.org"}, headers=auth)
    d.check("patch nothing to do", "PATCH", one, json_body={}, headers=auth)
    d.check("patch, vanity taken", "PATCH", one, json_body={"vanity": "plain"}, headers=auth)
    d.check("patch password", "PATCH", one, json_body={"password": "sesame"}, headers=auth)
    d.check("locked url", "GET", "/go/mine")
    d.check("wrong url password", "POST", "/api/user/urls/mine/password", json_body={"password": "no"})
    d.check("right url password", "POST", "/api/user/urls/mine/password", json_body={"password": "sesame"},
            save=lambda side, h, raw: setattr(side, "access", json.loads(raw)["token"]))
    d.check("unlocked url", "GET", lambda side: f"/go/mine?token={side.access}")
    d.check("clear password", "PATCH", one, json_body={"password": None}, headers=auth)
    d.check("disable", "PATCH", one, json_body={"enabled": False}, headers=auth)
    d.check("disabled url", "GET", "/go/mine", not_found=True)
    d.check("discord crawler", "POST", "/api/user/urls",
            json_body={"destination": target, "vanity": "quiet", "discordPreviewMode": "none"}, headers=auth)
    d.check("crawler", "GET", "/go/quiet", headers={"user-agent": "Discordbot/2.0"})
    d.rows("url rows", """
        SELECT CASE WHEN "vanity" IS NULL THEN 'RANDOM' ELSE "vanity" END, "destination", "views", "maxViews",
               "password" IS NOT NULL, "enabled", "discordPreviewMode"
        FROM "Url" ORDER BY "createdAt" """)
    d.check("delete", "DELETE", one, headers=auth)
    d.check("delete again", "DELETE", one, headers=auth)

    file_management(d)
    features(d, upload, remember)
    view_pages(d)

    # compressed files differ in size from upstream's (another encoder), so they come last
    if shutil.which("ffmpeg"):
        for kind, percent in (("jpg", "60"), ("png", "100"), ("webp", "80"), (None, "50"), ("jpeg", "0"),
                              ("jpg", "55.5")):
            headers = {"x-zipline-image-compression-percent": percent}
            if kind:
                headers["x-zipline-image-compression-type"] = kind
            upload(f"compress to {kind} at {percent}", [("c.png", "image/png", small_png())], headers)

    # sessions, tokens, logout
    d.check("sessions", "GET", "/api/user/sessions", headers=cookie, compare_body=False)
    d.check("drop unknown session", "DELETE", "/api/user/sessions", json_body={"sessionId": "x"}, headers=cookie)
    d.check("new token", "PATCH", "/api/user/token", headers=auth)
    d.check("old token", "GET", "/api/user", headers=auth)
    d.check("logout", "GET", "/api/auth/logout", headers=cookie)
    d.check("after logout", "GET", "/api/user", headers=cookie)
    d.check("unknown API route", "GET", "/api/nothing")


def file_management(d):
    def get(label, path, **kwargs):
        d.check(label, "GET", path, headers=auth, **kwargs)

    # files uploaded together share a time, and their random ids would order them
    for side in d.sides:
        side.sql("""UPDATE "File" SET "createdAt" = "createdAt" + interval '1 millisecond' WHERE "name" = 'b.tar.gz'""")

    get("files", "/api/user/files?page=1")
    get("files, second page", "/api/user/files?page=2&perpage=3")
    get("files, past the end", "/api/user/files?page=99")
    get("largest file first", "/api/user/files?page=1&sortBy=size&order=desc&perpage=1")
    get("files by name", "/api/user/files?page=1&sortBy=originalName&perpage=100", compare_body=False)
    get("files, media only", "/api/user/files?page=1&filter=dashboard")
    get("search by name", "/api/user/files?page=1&searchQuery=CHOSEN")
    get("search by type", "/api/user/files?page=1&searchField=type&searchQuery=text%2F")
    get("search for a wildcard", "/api/user/files?page=1&searchQuery=%25")
    for query in ("", "page=0", "page=x", "page=1&perpage=101", "page=1&sortBy=password", "page=1&order=up",
                  "page=1&favorite=1", "page=1&searchField=password", "page=1&filter=some"):
        get(f"files?{query}", f"/api/user/files?{query}", compare_body=False)
    get("recent", "/api/user/recent")
    get("recent, one", "/api/user/recent?take=1")
    get("recent, too many", "/api/user/recent?take=101", compare_body=False)
    get("stats", "/api/user/stats")

    note = lambda side: f"/api/user/files/{side.vars['note_id']}"
    get("file by id", note)
    get("file by name", lambda side: f"/api/user/files/{side.vars['note']}")
    get("file that is not there", "/api/user/files/nothing")

    def patch(label, body, path=note, **kwargs):
        d.check(label, "PATCH", path, json_body=body, headers=auth, **kwargs)

    patch("favorite", {"favorite": True})
    get("favorites", "/api/user/files?page=1&favorite=true")
    patch("limit views", {"maxViews": 7, "originalName": " first.txt ", "anonymous": True})
    patch("unlimited views", {"maxViews": 0})
    patch("change type", {"type": "Text/Markdown; x=1"})
    patch("disabled type", {"type": "application/x-bad"})
    patch("set a password", {"password": "pw"})
    d.check("now locked", "GET", lambda side: f"/raw/{side.vars['note']}")
    patch("remove the password", {"password": None})
    d.check("open again", "GET", lambda side: f"/raw/{side.vars['note']}")
    patch("rename onto another", lambda side: {"name": side.vars["pic"]})
    patch("rename", {"name": "renamed.txt"})
    d.check("the new name", "GET", "/raw/renamed.txt")
    d.check("the old name", "GET", lambda side: f"/raw/{side.vars['note']}", not_found=True)
    for label, body in (("empty name", {"name": "  "}), ("name with a slash", {"name": "a/b"}),
                        ("reserved name", {"name": ".thumbnail.x"}), ("favorite as text", {"favorite": "yes"}),
                        ("negative views", {"maxViews": -1}), ("empty type", {"type": ""})):
        patch(label, body, compare_body=False)
    patch("patch nothing", {})
    patch("patch a missing file", {"favorite": True}, path="/api/user/files/nothing")

    def bulk(label, method, body, **kwargs):
        d.check(label, method, "/api/user/files/transaction", json_body=body, headers=auth, **kwargs)

    both = lambda side: {"files": [side.vars["pic_id"], side.vars["named_id"]], "favorite": True}
    bulk("bulk favorite", "PATCH", both)
    bulk("bulk without an action", "PATCH", {"files": ["x"]})
    bulk("bulk favorite nothing", "PATCH", {"files": ["x"], "favorite": True})
    bulk("bulk, empty list", "PATCH", {"files": [], "favorite": True}, compare_body=False)
    bulk("bulk delete nothing", "DELETE", {"files": ["x"]})
    bulk("bulk delete", "DELETE", lambda side: {"files": [side.vars["pic_id"]], "delete_datasourceFiles": True})
    d.check("deleted file", "GET", lambda side: f"/raw/{side.vars['pic']}", not_found=True)
    d.check("delete one", "DELETE", note, headers=auth)
    d.check("delete it again", "DELETE", note, headers=auth)
    d.rows("file rows after management", """
        SELECT count(*), sum("size"), count(*) FILTER (WHERE "favorite") FROM "File" """)

    def me(label, body, **kwargs):
        d.check(label, "PATCH", "/api/user", json_body=body, headers=auth, **kwargs)

    me("username taken", {"username": USERNAME})
    me("password without the current one", {"password": "another one"})
    me("wrong current password", {"password": "another one", "currentPassword": "no"})
    me("empty username", {"username": " "}, compare_body=False)
    d.check("rename the user", "PATCH", "/api/user", json_body={"username": "renamed"}, headers=auth,
            compare_body=False)
    d.check("new password", "PATCH", "/api/user", json_body={"password": "another one", "currentPassword": PASSWORD},
            headers=auth, compare_body=False)
    d.check("login with the new password", "POST", "/api/auth/login",
            json_body={"username": "renamed", "password": "another one"}, compare_body=False,
            save=lambda side, h, raw: setattr(side, "cookie", h["set-cookie"].split(";")[0]))


def main():
    if not shutil.which("docker") or docker("image", "inspect", IMAGE, check=False).returncode:
        print(f"upstream comparison SKIPPED: need Docker and the {IMAGE} image")
        return 0
    if not shutil.which("node") or not os.path.isdir(os.path.join(UPSTREAM, "node_modules", "fastify")):
        print(f"upstream comparison SKIPPED: need node and {UPSTREAM}/node_modules")
        return 0
    with tempfile.TemporaryDirectory() as directory:
        copy = os.path.join(directory, "upstream")
        shutil.copytree(UPSTREAM, copy, symlinks=True,
                        ignore=shutil.ignore_patterns("node_modules", "uploads", ".git", ".env*"))
        os.symlink(os.path.join(UPSTREAM, "node_modules"), os.path.join(copy, "node_modules"))
        # upstream puts chunked uploads together in a worker that it loads from its build output
        esbuild = max(glob.glob(os.path.join(UPSTREAM, "node_modules/.pnpm/esbuild@*/node_modules/esbuild/bin/esbuild")))
        subprocess.run([esbuild, "src/offload/partial.ts", "--bundle", "--platform=node", "--format=esm", "--packages=external",
                        "--outfile=build/offload/partial.js", "--log-level=warning"], cwd=copy, check=True)
        # upstream's export-config cannot run as it stands: the empty configuration it
        # validates has no "fileRequests". Added in the copy, to compare the output.
        read = os.path.join(copy, "src/lib/config/read/index.ts")
        with open(read) as f:
            source = f.read()
        with open(read, "w") as f:
            f.write(source.replace("  datasource: {\n", "  fileRequests: { route: undefined },\n  datasource: {\n", 1))
        Postgres.start()
        sides = []
        try:
            sides.append(Side("rewrite", directory, [BINARY], directory, {"ZIPLINE_WORKERS": "2"}))
            sides.append(Side("upstream", directory, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development"}))
            d = Differential(*sides)
            try:
                scenario(d)
                ctl(d)
                if os.environ.get("SHOW_LOG"):
                    errors = [line for line in sides[0].output().splitlines() if "ERROR" in line.upper()]
                    print("\n".join(errors[:30]))
            except Exception:
                time.sleep(1)  # whatever died has had time to say why
                for side in sides:
                    print(f"--- {side.name} log (exit status {side.process.poll()})\n{side.output()}")
                print("\n\n".join(d.failures))
                raise

            # two-factor sign-in, on new databases
            for side in sides:
                side.close()
            factors = os.path.join(directory, "mfa")
            os.mkdir(factors)
            sides = [Side("rewrite", factors, [BINARY], factors, {"ZIPLINE_WORKERS": "2", **MFA})]
            sides.append(Side("upstream", factors, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development", **MFA}))
            d.sides = tuple(sides)
            mfa(d)

            # again, on new databases, with the limits switched on
            for side in sides:
                side.close()
            limited = os.path.join(directory, "limited")
            os.mkdir(limited)
            on = {"RATELIMIT_ENABLED": "true", "RATELIMIT_MAX": "10"}
            sides = [Side("rewrite", limited, [BINARY], limited, {"ZIPLINE_WORKERS": "2", **on})]
            sides.append(Side("upstream", limited, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development", **on}))
            d.sides = tuple(sides)
            ratelimits(d)

            # and once more, with every webhook set
            for side in sides:
                side.close()
            hooked = os.path.join(directory, "hooked")
            os.mkdir(hooked)
            mocks = [Mock(), Mock()]
            env = [{key: value.replace("MOCK", mock.url) for key, value in HOOKS.items()} for mock in mocks]
            sides = [Side("rewrite", hooked, [BINARY], hooked, {"ZIPLINE_WORKERS": "2", **env[0]})]
            sides.append(Side("upstream", hooked, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development", **env[1]}))
            d.sides = tuple(sides)
            webhooks(d, mocks, multipart)

            # and with an OpenID Connect provider
            for side in sides:
                side.close()
            signed = os.path.join(directory, "oauth")
            os.mkdir(signed)
            providers = [Provider(), Provider()]
            mocks = [Mock(provider) for provider in providers]
            sides = [Side("rewrite", signed, [BINARY], signed, {"ZIPLINE_WORKERS": "2", **oauth_env(mocks[0])})]
            sides.append(Side("upstream", signed, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development", **oauth_env(mocks[1])}))
            d.sides = tuple(sides)
            oauth(d, mocks, providers)
            mfa_off(d)

            # and with the files in a bucket
            for side in sides:
                side.close()
            bucketed = os.path.join(directory, "s3")
            os.mkdir(bucketed)
            bucket = Bucket()
            try:
                sides = [Side("rewrite", bucketed, [BINARY], bucketed,
                              {"ZIPLINE_WORKERS": "2", **s3_env(bucket, "rewrite")})]
                sides.append(Side("upstream", bucketed, ["node", "--import", "tsx", "./src/server"], copy,
                                  {"NODE_ENV": "development", **s3_env(bucket, "upstream")}))
                d.sides = tuple(sides)
                s3(d, bucket, multipart)
            finally:
                bucket.close()
        finally:
            for side in sides:
                side.close()
            Postgres.stop()
    for failure in d.failures:
        print(failure, end="\n\n")
    for reason in d.known:
        print(f"expected difference - {reason}")
    print(f"upstream comparison: {d.compared} checks, {len(d.failures)} differ")
    return 1 if d.failures else 0


if __name__ == "__main__":
    sys.exit(main())
