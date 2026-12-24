"""Upstream and the rewrite side by side, each on its own database: the same
requests go to both, and status, headers, bodies and rows are compared, leaving
out what differs by nature (ids, random names, times, tokens, ports).

    python3 -I tests/differential/app.py build/zipline ../zipline

Needs Docker, node and the upstream checkout with its node_modules. Upstream
runs from a temporary copy, so nothing is written into the checkout's sources.
"""

import difflib
import http.client
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "database"))
from harness import IMAGE, SECRET, Postgres, docker, free_port  # noqa: E402

BINARY = os.path.abspath(sys.argv[1])
UPSTREAM = os.path.abspath(sys.argv[2])

SETTINGS = {
    "FILES_MAX_FILE_SIZE": "100kb",
    "FILES_DISABLED_EXTENSIONS": "exe",
    "FILES_DISABLED_TYPES": "application/x-bad",
    "FILES_REMOVE_GPS_METADATA": "false",
    "RATELIMIT_ENABLED": "false",
    "FEATURES_THUMBNAILS_ENABLED": "false",    # its worker needs upstream's build output
    "FEATURES_METRICS_ENABLED": "false",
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

    def output(self):
        with open(self.log, errors="replace") as f:
            return f.read()[-6000:]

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


def normalise(value, side, key=None):
    if isinstance(value, dict):
        # "dev" marks upstream's development mode, in which it runs here
        return {k: normalise(v, side, k) for k, v in value.items() if k != "dev"}
    if isinstance(value, list):
        return [normalise(v, side, key) for v in value]
    if isinstance(value, str):
        if key in ("id", "userId") and re.fullmatch(r"[a-z0-9]{20,40}|[A-Za-z0-9]{32}", value):
            return "ID"
        if key == "token" or (key == "code" and len(value) == 6):
            return "RANDOM"
        value = scrub(value, side)
        if key in ("name", "url", "originalName"):
            value = re.sub(r"(^|/)[A-Za-z0-9]{6}(\.[a-z]+)?$", r"\1RANDOM\2", value)
        return value
    return value


class Differential:
    def __init__(self, ours, theirs):
        self.sides = (ours, theirs)
        self.failures = []
        self.known = []
        self.compared = 0

    def check(self, label, method, path, body=None, headers=None, json_body=None, compare_body=True, save=None,
              not_found=False, known=None):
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
                shown["set-cookie"] = received["set-cookie"].split("=")[0]
            if compare_body:
                if received.get("content-type", "").startswith("application/json") and raw:
                    shown["body"] = normalise(json.loads(raw), side)
                else:
                    shown["body"] = scrub(raw.decode("latin-1"), side)[:400]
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


def scenario(d):
    credentials = {"username": USERNAME, "password": PASSWORD}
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
        upload(f"upload with {name}: {value}", [("a.bin", "application/octet-stream", b"a")], {name: value},
               known="chunked uploads are not implemented" if name == "content-range" else None)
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

    # sessions, tokens, logout
    d.check("sessions", "GET", "/api/user/sessions", headers=cookie, compare_body=False)
    d.check("drop unknown session", "DELETE", "/api/user/sessions", json_body={"sessionId": "x"}, headers=cookie)
    d.check("new token", "PATCH", "/api/user/token", headers=auth)
    d.check("old token", "GET", "/api/user", headers=auth)
    d.check("logout", "GET", "/api/auth/logout", headers=cookie)
    d.check("after logout", "GET", "/api/user", headers=cookie)
    d.check("unknown API route", "GET", "/api/nothing")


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
        Postgres.start()
        sides = []
        try:
            sides.append(Side("rewrite", directory, [BINARY], directory, {"ZIPLINE_WORKERS": "2"}))
            sides.append(Side("upstream", directory, ["node", "--import", "tsx", "./src/server"], copy,
                              {"NODE_ENV": "development"}))
            d = Differential(*sides)
            try:
                scenario(d)
            except Exception:
                for side in sides:
                    print(f"--- {side.name} log\n{side.output()}")
                print("\n\n".join(d.failures))
                raise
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
