"""The server-rendered dashboard, over plain HTTP: forms, escaping, cross-site
posts, themes, languages and the PWA files. Standard library only; needs Docker.

    python3 -I tests/database/test_pages.py build/zipline
"""

import base64
import hmac
import html
import io
import json
import os
import random
import re
import struct
import sys
import time
import unittest
import urllib.parse
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from test_app import App, Base, IMAGE, PASSWORD, USERNAME, Postgres, path_of  # noqa: E402

ASSETS = os.path.join(HERE, "..", "..", "assets")
LANGUAGES = ["en", "zh", "zh-Hant", "ja", "fr", "de", "es", "pt", "ru", "tr", "nl", "it", "ro"]


def totp(secret, counter):
    key = base64.b32decode(secret)
    digest = hmac.new(key, struct.pack(">Q", counter), "sha1").digest()
    offset = digest[-1] & 15
    return f"{(struct.unpack('>I', digest[offset:offset + 4])[0] & 0x7FFFFFFF) % 1_000_000:06d}"


def form(fields):
    return urllib.parse.urlencode(fields).encode()


def multipart(fields, files=()):
    """fields: (name, value); files: (filename, content type, bytes)"""
    boundary = "----form" + "".join(random.choices("0123456789abcdef", k=24))
    body = b""
    for name, value in fields:
        body += f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
    for filename, content_type, data in files:
        body += (
            f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{filename}"\r\n'
            f"Content-Type: {content_type}\r\n\r\n"
        ).encode() + data + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    return body, {"content-type": f"multipart/form-data; boundary={boundary}"}


class PageCase(Base):
    def page(self, path, status=200, cookie=None, **kwargs):
        r = self.app.get(path, cookie=self.cookie if cookie is None else cookie, **kwargs)
        self.assertEqual(r.status, status, r)
        return r

    def text(self, path, **kwargs):
        return self.page(path, **kwargs).body.decode()

    def submit(self, path, fields=(), headers=None, cookie=None):
        headers = {"content-type": "application/x-www-form-urlencoded", **(headers or {})}
        return self.app.post(path, body=form(fields), headers=headers,
                             cookie=self.cookie if cookie is None else cookie)

    def send_files(self, path, fields, files=(), headers=None):
        body, kind = multipart(fields, files)
        return self.app.post(path, body=body, headers={**kind, **(headers or {})}, cookie=self.cookie)

    def redirects(self, response, to):
        self.assertEqual((response.status, response.headers.get("location")), (303, to), response)

    def file_id(self, name):
        quoted = name.replace("'", "''")
        return self.app.sql(f"""SELECT id FROM "File" WHERE name = '{quoted}'""")


class SignIn(PageCase):
    def test_signed_out_pages_go_to_the_login_form(self):
        for path in ("/dashboard", "/dashboard/files", "/dashboard/files/x", "/dashboard/upload/file",
                     "/dashboard/upload/text", "/dashboard/urls", "/dashboard/settings",
                     "/dashboard/settings/uploader?type=file"):
            self.redirects(self.app.get(path), "/auth/login")
        for path in ("/dashboard/files/bulk", "/dashboard/urls", "/dashboard/settings/token"):
            self.redirects(self.submit(path, cookie=""), "/auth/login")

    def test_login_form(self):
        r = self.submit("/auth/login", {"username": USERNAME, "password": "wrong"}, cookie="")
        self.assertEqual(r.status, 400, r)
        self.assertIn(b"E1044", r.body)
        self.assertNotIn("set-cookie", r.headers)
        r = self.submit("/auth/login", {"username": USERNAME, "password": PASSWORD}, cookie="")
        self.redirects(r, "/dashboard")
        session = r.headers["set-cookie"].split(";")[0]
        self.assertIn(USERNAME, self.text("/dashboard", cookie=session))

    def test_login_form_asks_for_the_second_factor(self):
        secret = "JBSWY3DPEHPK3PXP"
        self.app.sql(f"""INSERT INTO "User" (id, "createdAt", "updatedAt", username, password, token, role,
                                             "totpSecret")
                         SELECT 'two', now(), now(), 'two', password, 'unused', 'USER', '{secret}'
                         FROM "User" LIMIT 1""")
        login = {"username": "two", "password": PASSWORD}
        r = self.submit("/auth/login", login, cookie="")
        self.assertEqual(r.status, 200, r)
        self.assertIn(b'name="code"', r.body)
        self.assertNotIn("set-cookie", r.headers)

        now = int(time.time()) // 30
        wrong = next(c for c in ("000000", "111111", "222222", "333333")
                     if c not in {totp(secret, now + d) for d in (-1, 0, 1)})
        r = self.submit("/auth/login", {**login, "code": wrong}, cookie="")
        self.assertEqual(r.status, 400, r)
        self.assertIn(b'name="code"', r.body)
        r = self.submit("/auth/login", {**login, "code": totp(secret, int(time.time()) // 30)}, cookie="")
        self.redirects(r, "/dashboard")

    def test_security_headers(self):
        headers = self.page("/dashboard").headers
        self.assertIn("default-src 'self'", headers["content-security-policy"])
        self.assertEqual(headers["x-content-type-options"], "nosniff")
        self.assertEqual(headers["x-frame-options"], "DENY")
        self.assertEqual(headers["cache-control"], "no-store")


class PasswordGuessing(PageCase):
    env = {"RATELIMIT_ENABLED": "true"}

    def guesses(self, form_path, api_path):
        wrong = {"password": "no"}
        first = self.submit(form_path, wrong, cookie="")
        self.assertEqual(first.status, 403, first)
        second = self.submit(form_path, {"password": "secret"}, cookie="")
        self.assertEqual(second.status, 429, second)
        self.assertEqual(second.headers["content-type"].split(";")[0], "text/html")
        self.assertIn(b"Too many attempts", second.body)
        self.assertIn("retry-after", second.headers)
        # the API and the form count together
        self.assertEqual(self.app.post(api_path, json_body=wrong).status, 429)

    def test_protected_file_and_url(self):
        url = self.app.uploaded(("g.txt", "text/plain", b"hi"), headers={"x-zipline-password": "secret"})[0]["url"]
        name = url.rsplit("/", 1)[1]
        self.guesses(f"/view/{name}", f"/api/user/files/{name}/password")
        r = self.app.post("/api/user/urls", json_body={"destination": "https://example.com/", "vanity": "guess"},
                          headers={"x-zipline-password": "secret"}, auth=True)
        self.assertEqual(r.status, 200, r)
        self.guesses("/view/url/guess", "/api/user/urls/guess/password")

    def test_login_form(self):
        statuses = [self.submit("/auth/login", {"username": USERNAME, "password": "no"}, cookie="").status
                    for _ in range(8)]
        self.assertEqual(statuses[-1], 429, statuses)
        self.assertEqual(statuses[0], 400, statuses)


class FileRequests(PageCase):
    def request(self, **body):
        r = self.app.post("/api/user/file-requests", json_body={"name": "Send", **body}, cookie=self.cookie)
        self.assertEqual(r.status, 200, r)
        return r.json["id"]

    def visit(self, path, status=200, cookie=""):
        r = self.app.get(path, cookie=cookie)
        self.assertEqual(r.status, status, r)
        return r.body.decode()

    def give(self, path, files, fields=(), cookie="", headers=None):
        body, kind = multipart(fields, files)
        return self.app.post(path, body=body, headers={**kind, **(headers or {})}, cookie=cookie)

    def zipped(self, path, cookie=""):
        r = self.app.get(path, cookie=cookie)
        self.assertEqual((r.status, r.headers["content-type"]), (200, "application/zip"), r)
        with zipfile.ZipFile(io.BytesIO(r.body)) as archive:
            self.assertIsNone(archive.testzip())
            return sorted(archive.read(name) for name in archive.namelist())

    def test_visitor_sends_files(self):
        key = self.request(name="<b>&", description="a <script>", allowUploaderInfo=True,
                           allowedTypes=["text/plain"], expiresAt="2999-01-02T03:04:05Z")
        page = "/request/" + key
        text = self.visit(page)
        self.assertIn("<h1>&lt;b&gt;&amp;</h1>", text)
        self.assertIn("a &lt;script&gt;", text)
        self.assertIn("2999-01-02 03:04 UTC", text)
        self.assertNotIn("Received files", text)

        r = self.give(page, [("a.txt", "text/plain", b"one"), ("b.txt", "text/plain", b"two")],
                      [("x-zipline-uploader-name", "Zoë"), ("x-zipline-uploader-note", "n" * 500)])
        self.redirects(r, page + "?sent=2")
        self.assertIn("Uploaded 2 files", self.visit(r.headers["location"]))
        self.assertEqual(self.app.sql(f"""SELECT count(*), min("uploaderName"), min(length("uploaderNote")),
                                                 bool_and(anonymous)
                                          FROM "File" WHERE "fileRequestId" = '{key}'"""), "2|Zoë|500|t")

        r = self.give(page, [("a.png", "image/png", b"x")])
        self.assertEqual(r.status, 400, r)
        self.assertIn(b"E1075", r.body)
        r = self.give(page, [("a.txt", "text/plain", b"x")], headers={"sec-fetch-site": "cross-site"})
        self.assertEqual(r.status, 403, r)
        # without the form, the link is no way to upload anywhere else
        r = self.give("/api/upload", [("a.txt", "text/plain", b"x")])
        self.assertIn(r.status, (401, 403), r)

    def test_password_list_and_export(self):
        key = self.request(vanity="drop-box", password="secret", showReceivedFiles=True)
        page = "/request/drop-box"
        export = f"/api/file-request/{key}/export"
        text = self.visit(page)
        self.assertIn('name="password"', text)
        self.assertNotIn("multipart", text)
        self.assertNotIn("Received files", text)
        self.assertEqual(self.give(page, [("a.txt", "text/plain", b"x")]).status, 403)

        self.assertEqual(self.submit(page, {"password": ""}, cookie="").status, 400)
        r = self.submit(page, {"password": "no"}, cookie="")
        self.assertEqual((r.status, r.cookies), (403, []), r)
        r = self.submit(page, {"password": "secret"}, cookie="")
        self.redirects(r, page)
        mine, api = r.cookies

        for name, data in (("open", b"open"), ("locked", b"locked"), ("once", b"once")):
            r = self.give(page, [(f"{name}.txt", "text/plain", data)], cookie=mine)
            self.redirects(r, page + "?sent=1")
            newest = f"""(SELECT id FROM "File" WHERE "fileRequestId" = '{key}'
                          ORDER BY "createdAt" DESC LIMIT 1)"""
            if name == "locked":
                self.app.sql(f"""UPDATE "File" SET password = (SELECT password FROM "FileRequest" WHERE id = '{key}')
                                 WHERE id = {newest}""")
            if name == "once":
                self.app.sql(f'UPDATE "File" SET "maxViews" = 1 WHERE id = {newest}')

        text = self.visit(page, cookie=mine)
        self.assertIn("Received files", text)
        self.assertIn(export, text)
        self.assertEqual(text.count("<tr>"), 3)
        self.assertNotIn("token=", text)

        # visitors get what anyone may open; the owner gets everything
        self.visit(export, status=403)
        self.assertEqual(self.zipped(export, cookie=api), [b"open"])
        self.assertEqual(self.zipped(f"/api/user/file-requests/{key}/export", cookie=self.cookie),
                         [b"locked", b"once", b"open"])
        self.visit(f"/api/user/file-requests/{key}/export", status=401)

        self.app.sql('UPDATE "FileRequest" SET "showReceivedFiles" = false')
        self.visit(export, status=403, cookie=api)
        self.assertNotIn("Received files", self.visit(page, cookie=mine))

    def test_closed_and_unknown(self):
        key = self.request()
        self.app.sql(f"""UPDATE "FileRequest" SET enabled = false WHERE id = '{key}'""")
        text = self.visit("/request/" + key)
        self.assertNotIn("multipart", text)
        r = self.give("/request/" + key, [("a.txt", "text/plain", b"x")])
        self.assertGreaterEqual(r.status, 400, r)
        self.assertEqual(self.app.sql(f"""SELECT count(*) FROM "File" WHERE "fileRequestId" = '{key}'"""), "0")
        self.visit("/request/nothing", status=404)
        self.visit("/request/", status=404)
        self.visit("/request/%00", status=404)


class FileRequestsOff(PageCase):
    env = {"FEATURES_FILE_REQUESTS": "false"}

    def test_no_page(self):
        self.assertEqual(self.app.get("/request/anything").status, 404)


class Forms(PageCase):
    def test_cross_site_posts_are_refused(self):
        fields = {"destination": "https://example.com/", "vanity": "forged"}
        for headers in ({"sec-fetch-site": "cross-site"}, {"sec-fetch-site": "same-site"},
                        {"origin": "https://elsewhere.example"}, {"origin": "null"}):
            r = self.submit("/dashboard/urls", fields, headers=headers)
            self.assertEqual(r.status, 403, (headers, r))
            r = self.send_files("/dashboard/upload/file", [], [("forged.txt", "text/plain", b"x")], headers)
            self.assertEqual(r.status, 403, (headers, r))
        self.assertEqual(self.app.sql("""SELECT count(*) FROM "Url" WHERE vanity = 'forged'"""), "0")
        self.assertEqual(self.file_id("forged.txt"), "")

        own = {"origin": f"http://127.0.0.1:{self.app.port}"}
        r = self.submit("/dashboard/urls", {**fields, "vanity": "own"}, headers=own)
        self.redirects(r, "/dashboard/urls?ok=1")

    def test_upload_form(self):
        data = bytes(range(256)) * 300
        r = self.send_files(
            "/dashboard/upload/file",
            [("x-zipline-format", "name"), ("x-zipline-password", ""), ("x-zipline-max-views", ""),
             ("x-zipline-deletes-at", "")],
            [("blob.bin", "application/octet-stream", data), ("", "application/octet-stream", b"")],
        )
        self.assertEqual(r.status, 200, r)
        self.assertIn(b"/u/blob.bin", r.body)
        self.assertEqual(self.app.get("/raw/blob.bin").body, data)
        row = self.app.sql("""SELECT "maxViews" IS NULL, password IS NULL, "deletesAt" IS NULL
                              FROM "File" WHERE name = 'blob.bin'""")
        self.assertEqual(row, "t|t|t")

    def test_upload_options(self):
        r = self.send_files(
            "/dashboard/upload/file",
            [("x-zipline-format", "name"), ("x-zipline-max-views", "3"), ("x-zipline-password", "pässword"),
             ("x-zipline-deletes-at", "1d")],
            [("options.txt", "text/plain", b"options")],
        )
        self.assertEqual(r.status, 200, r)
        row = self.app.sql("""SELECT "maxViews", password IS NOT NULL, "deletesAt" > now()
                              FROM "File" WHERE name = 'options.txt'""")
        self.assertEqual(row, "3|t|t")
        self.assertEqual(self.app.get("/raw/options.txt").status, 403)
        r = self.app.post("/api/user/files/options.txt/password", json_body={"password": "pässword"})
        self.assertEqual(r.status, 200, r)
        self.assertEqual(self.app.get("/raw/options.txt?token=" + r.json["token"]).body, b"options")

    def test_text_form(self):
        r = self.send_files("/dashboard/upload/text", [("ext", "py"), ("text", "print('é')\r\nprint(2)\r\n")])
        self.assertEqual(r.status, 200, r)
        url = re.search(rb'href="(http://[^"]+\.py)"', r.body)[1].decode()
        self.assertEqual(self.app.get(path_of(url).replace("/u/", "/raw/")).body, "print('é')\nprint(2)\n".encode())

    def test_values_are_decoded_and_escaped(self):
        self.send_files("/dashboard/upload/file", [("x-zipline-format", "name")],
                        [("edit.txt", "text/plain", b"edit")])
        identity = self.file_id("edit.txt")
        name, original = 'a+b & <i>né</i>.txt', '"><img src=x onerror=alert(1)>'
        r = self.submit(f"/dashboard/files/{identity}",
                        {"name": name, "originalName": original, "type": "text/plain", "maxViews": "",
                         "password": ""})
        self.assertEqual(r.status, 400, r)  # a slash cannot be part of a file name
        name = 'a+b & <né>.txt'
        r = self.submit(f"/dashboard/files/{identity}",
                        {"name": name, "originalName": original, "type": "text/plain", "maxViews": "",
                         "password": ""})
        self.redirects(r, f"/dashboard/files/{identity}?ok=1")
        self.assertEqual(self.app.sql(f"""SELECT name, "originalName" FROM "File" WHERE id = '{identity}'"""),
                         f"{name}|{original}")
        for path in (f"/dashboard/files/{identity}", "/dashboard/files", "/dashboard"):
            body = self.text(path)
            self.assertNotIn("<img src=x", body, path)
            self.assertNotIn("<né>", body, path)
            self.assertIn(html.escape("<né>", quote=False), body, path)

    def test_search_term_is_escaped(self):
        body = self.text("/dashboard/files?q=" + urllib.parse.quote('"><script>x</script>'))
        self.assertNotIn("<script>x", body)

    def test_other_users_files_are_hidden(self):
        self.send_files("/dashboard/upload/file", [("x-zipline-format", "name")],
                        [("mine.txt", "text/plain", b"mine")])
        identity = self.file_id("mine.txt")
        self.app.sql("""INSERT INTO "User" (id, "createdAt", "updatedAt", username, password, token, role)
                        SELECT 'other', now(), now(), 'other', password, 'unused', 'USER' FROM "User" LIMIT 1""")
        r = self.submit("/auth/login", {"username": "other", "password": PASSWORD}, cookie="")
        other = r.headers["set-cookie"].split(";")[0]
        self.page(f"/dashboard/files/{identity}", status=404, cookie=other)
        self.assertNotIn("mine.txt", self.text("/dashboard/files", cookie=other))
        for path in (f"/dashboard/files/{identity}", f"/dashboard/files/{identity}/delete",
                     f"/dashboard/files/{identity}/favorite"):
            r = self.submit(path, {"name": "stolen.txt", "type": "text/plain", "favorite": "true"}, cookie=other)
            self.assertIn(r.status, (403, 404), (path, r))
        self.submit("/dashboard/files/bulk", {"id": identity, "action": "delete"}, cookie=other)
        self.assertEqual(self.app.sql(f"""SELECT name, favorite FROM "File" WHERE id = '{identity}'"""), "mine.txt|f")

    def test_malformed_input(self):
        random.seed(1)
        pieces = [b"%", b"%z", b"%00", b"&", b"=", b"+", b"name", b"destination", b"\xff", b"\r\n",
                  b"--", b"x", b"; filename=", b'"']
        paths = ["/dashboard/urls", "/dashboard/settings/appearance", "/dashboard/files/bulk",
                 "/dashboard/settings/sessions", "/dashboard/upload/file", "/dashboard/upload/text"]
        kinds = ["application/x-www-form-urlencoded", "multipart/form-data; boundary=x", "multipart/form-data", ""]
        for _ in range(400):
            body = b"".join(random.choices(pieces, k=random.randrange(0, 60)))
            r = self.app.post(random.choice(paths), body=body, cookie=self.cookie,
                              headers={"content-type": random.choice(kinds)})
            self.assertLess(r.status, 500, (body, r))
        r = self.submit("/dashboard/urls", {"destination": "https://example.com/" + "a" * 3_000_000})
        self.assertIn(r.status, (400, 413), r.status)
        self.page("/dashboard")


class Appearance(PageCase):
    def css(self, cookie=""):
        r = self.app.get("/assets/theme.css", cookie=cookie)
        self.assertEqual((r.status, r.headers["content-type"].split(";")[0]), (200, "text/css"), r)
        return r.body.decode()

    def test_themes(self):
        names = sorted(os.listdir(os.path.join(ASSETS, "themes")))
        sheets = set()
        for name in names:
            with open(os.path.join(ASSETS, "themes", name), encoding="utf-8") as f:
                sheets.add(self.css("zipline_theme=" + json.load(f)["id"]))
        self.assertEqual(len(sheets), len(names))
        self.assertIn("prefers-color-scheme", self.css())
        for hostile in ("}body{display:none", "builtin:nothing", "../../etc/passwd", "a" * 5000):
            self.assertNotIn("display:none", self.css("zipline_theme=" + hostile))

    def test_appearance_form(self):
        r = self.submit("/dashboard/settings/appearance", {"theme": "builtin:cat_mocha", "language": "de"})
        self.redirects(r, "/dashboard/settings?ok=1")
        body = self.text("/dashboard/settings", cookie=self.cookie + "; zipline_lang=de; zipline_theme=system")
        self.assertIn('<html lang="de">', body)
        self.assertIn("Einstellungen", body)

    def test_every_language(self):
        for code in LANGUAGES:
            for path in ("/dashboard", "/dashboard/files", "/dashboard/upload/file", "/dashboard/upload/text",
                         "/dashboard/urls", "/dashboard/settings"):
                body = self.text(path, cookie=f"{self.cookie}; zipline_lang={code}")
                self.assertIn(f'<html lang="{code}">', body)
                self.assertNotIn("{{", body, (code, path))

    def test_accept_language(self):
        for header, expected in (("de-AT,de;q=0.9", "de"), ("zh-TW", "zh-Hant"), ("zh-CN", "zh"),
                                 ("xx, ru;q=0.5", "ru"), ("", "en"), (",;=" * 500, "en")):
            r = self.app.get("/auth/login", headers={"accept-language": header})
            self.assertIn(f'<html lang="{expected}">'.encode(), r.body, header)

    def test_only_the_plain_icon_without_the_pwa(self):
        self.assertEqual(self.app.get("/favicon.ico").status, 200)
        self.assertEqual(self.app.get("/favicon-512x512.png").status, 404)

    def test_manifest_is_off_by_default(self):
        self.assertEqual(self.app.get("/manifest.json").status, 404)
        self.assertNotIn("manifest", self.text("/dashboard"))

    def test_uploader_files(self):
        for kind, target in (("file", "/api/upload"), ("url", "/api/user/urls")):
            r = self.page("/dashboard/settings/uploader?type=" + kind)
            self.assertEqual(r.headers["content-disposition"], f'attachment; filename="zipline-{kind}.sxcu"')
            config = r.json
            self.assertEqual(path_of(config["RequestURL"]), target)
            user = self.app.get("/api/user", headers={"authorization": config["Headers"]["authorization"]})
            self.assertEqual(user.status, 200, user)


class Pwa(PageCase):
    env = {"PWA_ENABLED": "true", "PWA_TITLE": 'My "files" <here>'}

    def test_manifest(self):
        manifest = self.page("/manifest.json", cookie="").json
        self.assertEqual(manifest["name"], 'My "files" <here>')
        self.assertIn('<link rel="manifest"', self.text("/dashboard"))

    def test_icons(self):
        for name in os.listdir(os.path.join(ASSETS, "public")):
            with open(os.path.join(ASSETS, "public", name), "rb") as f:
                self.assertEqual(self.app.get("/" + name, cookie="").body, f.read(), name)


class Setup(unittest.TestCase):
    def test_first_run_in_the_browser(self):
        app = App(workers=1)
        try:
            self.assertEqual(app.get("/auth/login").headers["location"], "/auth/setup")
            headers = {"content-type": "application/x-www-form-urlencoded"}
            fields = {"username": "root", "password": "one", "confirm": "two"}
            r = app.post("/auth/setup", body=form(fields), headers=headers)
            self.assertEqual((r.status, app.sql('SELECT count(*) FROM "User"')), (400, "0"), r)
            r = app.post("/auth/setup", body=form({**fields, "confirm": "one"}), headers=headers)
            self.assertEqual(r.status, 303, r)
            self.assertEqual(app.sql('SELECT username, role FROM "User"'), "root|SUPERADMIN")
        finally:
            text = app.close()
        self.assertNotIn("worker exited", text)


if __name__ == "__main__":
    print(f"page tests against {IMAGE}")
    Postgres.start()
    try:
        unittest.main(verbosity=1)
    finally:
        Postgres.stop()
