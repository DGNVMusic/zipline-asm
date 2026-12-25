"""The features that talk to other servers, against mocks in this process: the
version check, webhooks, OAuth and S3. Needs Docker for PostgreSQL.

    python3 -I tests/database/test_remote.py build/zipline
"""

import base64
import datetime
import hashlib
import io
import json
import os
import socket
import subprocess
import sys
import time
import types
import unittest
import urllib.parse
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_app import BINARY, App, Postgres  # noqa: E402  (takes the binary from argv)
import test_app  # noqa: E402
from harness import Mock, docker  # noqa: E402


def setUpModule():
    Postgres.start()


def tearDownModule():
    Postgres.stop()


class Remote(unittest.TestCase):
    def mock(self, answer=None):
        mock = Mock(answer)
        self.addCleanup(mock.close)
        return mock

    def app(self, workers=1, **env):
        app = App(workers=workers, **env)
        self.addCleanup(app.close)
        app.setup()
        return app


RELEASE_SHA, OLD_SHA, NEW_SHA, BUILD_SHA = ("a" * 40, "b" * 40, "c" * 40, "d" * 40)


def github(request):
    routes = {
        "/releases/latest": {"tag_name": "v4.9.0", "other": "ignored"},
        "/tags": [{"name": "v4.9.0", "commit": {"sha": NEW_SHA}},
                  {"name": "v4.8.5", "commit": {"sha": RELEASE_SHA}},
                  {"name": "v4.8.4", "commit": {"sha": OLD_SHA}}],
        "/commits": [{"sha": NEW_SHA}],
        f"/commits/{NEW_SHA}/check-runs": {"check_runs": [
            {"name": "lint", "status": "completed", "conclusion": "failure"},
            {"name": "amend-builds", "status": "completed", "conclusion": "success"}]},
    }
    found = routes.get(request.path)
    return (200, found) if found is not None else (404, {"message": "Not Found"})


class VersionCheck(Remote):
    GITHUB = "https://github.com/diced/zipline"

    def release(self, tag, sha, is_latest=False):
        return {"isUpstream": False, "isRelease": True, "isLatest": is_latest,
                "version": {"tag": tag, "sha": sha, "url": f"{self.GITHUB}/releases/{tag}"},
                "latest": {"tag": "v4.9.0", "url": f"{self.GITHUB}/releases/v4.9.0"}}

    def check(self, **env):
        mock = self.mock(github)
        app = self.app(ZIPLINE_GITHUB_API_URL=mock.url, **env)
        response = app.get("/api/version", auth=True)
        self.assertEqual(response.status, 200, response)
        return mock, app, response.json

    def test_a_release_and_the_cache(self):
        mock, app, body = self.check(ZIPLINE_GITHUB_TOKEN="ghp_test")
        self.assertEqual(body, {"data": self.release("v4.8.5", RELEASE_SHA),
                                "details": {"version": "4.8.5", "sha": None}, "cached": False})
        self.assertEqual([(r.path, r.query) for r in mock.requests],
                         [("/releases/latest", {}), ("/tags", {"per_page": "100"})])
        headers = mock.requests[0].headers
        self.assertEqual(headers["accept"], "application/vnd.github.v3+json")
        self.assertEqual(headers["user-agent"], "zipline")
        self.assertEqual(headers["authorization"], "token ghp_test")
        again = app.get("/api/version", auth=True).json
        self.assertEqual(again, {**body, "cached": True})
        self.assertEqual(len(mock.requests), 2)

    def test_the_build_commit_decides(self):
        mock, _, body = self.check(ZIPLINE_GIT_SHA=OLD_SHA[:12])
        self.assertEqual(body["data"], self.release("v4.8.4", OLD_SHA))
        self.assertEqual(body["details"]["sha"], OLD_SHA[:12])
        self.assertNotIn("authorization", mock.requests[0].headers)

    def test_a_build_from_the_main_branch(self):
        _, _, body = self.check(ZIPLINE_GIT_SHA=BUILD_SHA)
        self.assertEqual(body["data"], {
            "isUpstream": True, "isRelease": False, "isLatest": False,
            "version": {"tag": "v4.8.5", "sha": BUILD_SHA, "url": f"{self.GITHUB}/commit/{BUILD_SHA}"},
            "latest": {"tag": "v4.9.0", "url": f"{self.GITHUB}/releases/v4.9.0",
                       "commit": {"sha": NEW_SHA, "url": f"{self.GITHUB}/commit/{NEW_SHA}", "pull": True}}})

    def test_github_failing(self):
        for answer in (lambda r: (403, {"message": "rate limited"}), lambda r: (200, "<html>"),
                       lambda r: (200, {})):
            app = self.app(ZIPLINE_GITHUB_API_URL=self.mock(answer).url)
            response = app.get("/api/version", auth=True)
            self.assertEqual((response.status, response.json["code"]), (500, 6001), response)

    def test_who_may_ask(self):
        mock = self.mock(github)
        app = self.app(ZIPLINE_GITHUB_API_URL=mock.url, FEATURES_VERSION_CHECKING="false")
        self.assertEqual(app.get("/api/version").status, 401)
        self.assertEqual(app.get("/api/version", auth=True).status, 200)      # an administrator
        app.sql("UPDATE \"User\" SET role = 'USER'")
        self.assertEqual(app.get("/api/version", auth=True).json["code"], 9002)


FILE_KEYS = ["id", "createdAt", "updatedAt", "deletesAt", "name", "originalName", "size", "type", "views",
             "maxViews", "favorite", "anonymous", "uploaderName", "uploaderNote", "discordPreviewMode",
             "discordComponentEmbed", "folderId", "fileRequestId", "thumbnail", "tags"]


class Webhooks(Remote):
    def hooked(self, answer=None, **env):
        """An app whose webhooks all arrive at one mock: the JSON ones at /hook/.."""
        mock = self.mock(answer)
        app = self.app(**{name: value.replace("MOCK", mock.url) for name, value in env.items()})
        return mock, app

    def shorten(self, app, **body):
        response = app.post("/api/user/urls", json_body=body, auth=True)
        self.assertEqual(response.status, 200, response)
        return response.json

    def test_json_for_an_upload_and_a_short_url(self):
        mock, app = self.hooked(HTTP_WEBHOOK_ON_UPLOAD="MOCK/hook/upload", HTTP_WEBHOOK_ON_SHORTEN="MOCK/hook/url")
        [sent] = app.uploaded(("a.txt", "text/plain", b"hello"))
        [request] = mock.wait(1)
        self.assertEqual((request.method, request.path), ("POST", "/hook/upload"))
        self.assertEqual(request.headers["content-type"], "application/json")
        self.assertEqual(request.headers["x-zipline-webhook"], "true")
        self.assertEqual(request.headers["x-zipline-webhook-type"], "upload")
        payload = request.json
        self.assertEqual(list(payload), ["type", "data"])
        self.assertEqual(payload["type"], "upload")
        data = payload["data"]
        self.assertEqual(list(data), ["user", "file", "link"])
        self.assertEqual(list(data["user"]), ["id", "username", "createdAt", "updatedAt", "role"])
        self.assertEqual((data["user"]["username"], data["user"]["role"]), ("admin", "SUPERADMIN"))
        self.assertEqual(list(data["file"]), FILE_KEYS)
        self.assertEqual((data["file"]["id"], data["file"]["name"], data["file"]["size"]),
                         (sent["id"], sent["name"], 5))
        self.assertEqual((data["file"]["thumbnail"], data["file"]["tags"]), (None, []))
        self.assertEqual(data["link"], {"raw": f"http://127.0.0.1:{app.port}/raw/{sent['name']}",
                                        "returned": sent["url"]})

        short = self.shorten(app, destination="https://example.com/a?b=\"c\"")
        request = mock.wait(2)[1]
        self.assertEqual((request.path, request.headers["x-zipline-webhook-type"]), ("/hook/url", "shorten"))
        payload = request.json
        self.assertEqual(payload["type"], "shorten")
        self.assertEqual(list(payload["data"]), ["user", "url", "link"])
        url = dict(short)
        returned = url.pop("url")
        self.assertEqual(payload["data"]["url"], url)
        self.assertEqual(payload["data"]["link"], {"returned": returned})

    def test_every_file_and_only_the_last_chunk(self):
        mock, app = self.hooked(HTTP_WEBHOOK_ON_UPLOAD="MOCK/hook")
        sent = app.uploaded(("a.txt", "text/plain", b"a"), ("b.txt", "text/plain", b"bb"))
        self.assertEqual([r.json["data"]["file"]["name"] for r in mock.wait(2)], [f["name"] for f in sent])

        def chunk(start, data, total, token=None):
            boundary = "chunk"
            body = (f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="p"\r\n'
                    "Content-Type: text/plain\r\n\r\n").encode() + data + f"\r\n--{boundary}--\r\n".encode()
            headers = {
                "content-type": f"multipart/form-data; boundary={boundary}",
                "content-range": f"bytes {start}-{start + len(data) - 1}/{total}",
                "x-zipline-p-filename": "pieces.txt", "x-zipline-p-content-type": "text/plain",
                "x-zipline-p-content-length": str(total),
                "x-zipline-p-lastchunk": "true" if start + len(data) == total else "false",
                **({"x-zipline-p-token": token} if token else {}),
            }
            response = app.post("/api/upload/partial", body=body, headers=headers, auth=True)
            self.assertEqual(response.status, 200, response)
            return response.json

        token = chunk(0, b"12345", 8)["partialToken"]
        time.sleep(0.5)
        self.assertEqual(len(mock.requests), 2)
        [file] = chunk(5, b"678", 8, token)["files"]
        last = mock.wait(3)[2].json["data"]
        self.assertEqual((last["file"]["name"], last["file"]["size"]), (file["name"], 8))

    def test_a_file_request(self):
        mock, app = self.hooked(HTTP_WEBHOOK_ON_UPLOAD="MOCK/upload", HTTP_WEBHOOK_ON_FILE_REQUEST="MOCK/request",
                                DISCORD_ON_UPLOAD_WEBHOOK_URL="MOCK/discord",
                                DISCORD_ON_UPLOAD_CONTENT="{user.username} got {file.originalName}",
                                DISCORD_ON_FILE_REQUEST_USERNAME="Requests",
                                DISCORD_ON_UPLOAD_EMBED=json.dumps({"title": "New file"}))
        key = app.post("/api/user/file-requests", json_body={"name": "Send it", "allowUploaderInfo": True},
                       auth=True).json["id"]
        response = app.upload(("c.txt", "text/plain", b"c"), auth=False, headers={
            "x-zipline-file-request": key, "x-zipline-uploader-name": "Ann%20Lee",
            "x-zipline-uploader-note": "n" * 500, "x-zipline-original-name": "true"})
        self.assertEqual(response.status, 200, response)
        arrived = {r.path: r for r in mock.wait(2)}
        data = arrived["/request"].json["data"]
        self.assertEqual(arrived["/request"].headers["x-zipline-webhook-type"], "fileRequest")
        self.assertEqual(data["fileRequest"], {"id": key, "name": "Send it", "route": "/request", "vanity": None})
        self.assertEqual(data["file"]["fileRequestId"], key)
        self.assertEqual(data["user"]["username"], "admin")
        message = arrived["/discord"].json
        self.assertEqual(message["username"], "Requests")
        self.assertEqual(message["content"], "admin got c.txt")
        self.assertEqual(message["allowed_mentions"], {"parse": []})
        self.assertEqual(message["embeds"][0]["fields"], [
            {"name": "File Request", "value": "Send it", "inline": True},
            {"name": "Uploaded By", "value": "Ann Lee", "inline": True},
            {"name": "Note", "value": "n" * 500, "inline": False}])

    def test_a_discord_message(self):
        embed = {"title": "{file.name}", "description": "by {user.username::upper}", "footer": "{file.size::bytes}",
                 "color": "#ff8800", "thumbnail": True, "imageOrVideo": True, "timestamp": True}
        mock, app = self.hooked(DISCORD_WEBHOOK_URL="MOCK/discord", DISCORD_ON_UPLOAD_EMBED=json.dumps(embed),
                                HTTP_WEBHOOK_ON_UPLOAD="MOCK/hook")
        [sent] = app.uploaded(("a.png", "image/png", b"p" * 2048))
        arrived = {r.path: r for r in mock.wait(2)}
        raw = {"url": arrived["/hook"].json["data"]["link"]["raw"]}
        self.assertEqual(arrived["/discord"].json, {
            "username": "Zipline",
            "avatar_url": "https://raw.githubusercontent.com/diced/zipline/"
                          "9b60147e112ec5b70170500b85c75ea621f41d03/public/zipline.png",
            "content": None,
            "embeds": [{
                "title": sent["name"], "description": "by ADMIN", "color": 0xff8800,
                "timestamp": arrived["/hook"].json["data"]["file"]["createdAt"],
                "footer": {"text": "2 KB"}, "thumbnail": raw, "image": raw, "video": None}]})

    def test_a_short_url_in_discord(self):
        mock, app = self.hooked(DISCORD_ON_SHORTEN_WEBHOOK_URL="MOCK/discord",
                                DISCORD_ON_SHORTEN_USERNAME="links", DISCORD_AVATAR_URL="https://example.com/a.png",
                                DISCORD_ON_SHORTEN_CONTENT="{url.destination} is {link.returned} "
                                                           "({metricsUser.urls}) {file.name}")
        short = self.shorten(app, destination="https://example.com/")
        self.assertEqual(mock.wait(1)[0].json, {
            "username": "links", "avatar_url": "https://example.com/a.png",
            "content": f"https://example.com/ is {short['url']} (1) {{unknown_type}}", "embeds": None})

    def test_templates(self):
        cases = []      # (template, what it expands to from the upload's JSON)

        def case(template, expected):
            cases.append((template, expected))

        name = "Report.TXT"
        case("{file.originalName}", name)
        case("{FILE.originalName}", "{unknown_type}")
        case("{file.originalName::upper}", name.upper())
        case("{file.originalName::LOWER}", name.lower())
        case("{file.originalName::reverse}", name[::-1])
        case("{file.originalName::length}", "10")
        case("{file.originalName::base64}", base64.b64encode(name.encode()).decode())
        case("{file.originalName::hex}", "".join("%x" % ord(c) for c in name))
        case("{user.username::title}", "Admin")
        case("{user.role}", "SUPERADMIN")
        case("{user.view}", "[object Object]")
        case("{user.totpEnabled::istrue[\"2fa\"||\"no 2fa\"]}", "no 2fa")
        case("{file.size}", "1536")
        case("{file.size::bytes}", "1.5 KB")
        case("{file.size::comma}", "1,536")
        case("{file.size::hex}/{file.size::octal}/{file.size::binary}", "600/3000/11000000000")
        case('{file.size::>=1536["big"||"small"]}', "big")
        case('{file.size::>1536["big"||"small"]}', "small")
        case('{file.size::<=1536["{user.username}"||"no"]}', "admin")
        case('{file.size::<1536["a"||"b"]}', "b")
        case('{file.size::=1["a"||"b"]}', "b")
        case('{file.size::>x["a"||"b"]}', "{unknown_int_modifier(>x)}")
        case("{file.size::>1}", "{unknown_int_modifier(>1)}")
        case('{file.type::=TEXT/plain["yes"||"no"]}', "yes")
        case('{file.type::$text["y"||"n"]}{file.type::^plain["y"||"n"]}{file.type::~xt/["y"||"n"]}', "yyy")
        case('{file.type::~zz["y"||"n"]}', "n")
        case("{file.type::$text}", "{unknown_str_modifier($text)}")
        case("{file.name::nope}", "{unknown_str_modifier(nope)}")
        case('{file.favorite::istrue["fav"||"not"]}', "not")
        case("{file.favorite::upper}", "{unknown_bool_modifier(upper)}")
        case("{file.deletesAt}", "null")
        case('{file.deletesAt::exists["gone"||"stays"]}', "stays")
        case("{file.deletesAt::iso}", "{unknown_modifier(iso)}")
        case('{file.originalName::exists["{file.originalName}"||"-"]}', name)
        case("{file.password}{file.nothing}{file.userId}", "{unknown_property}" * 3)
        case("{user.name}", "{unknown_modifier(string)}")
        case("{url.code}{fileRequest.name}{debug.other}x", "{unknown_type}{unknown_type}{unknown_type}x")
        case("{link.raw}", lambda data: data["link"]["raw"])
        case("{link.returned::string}", lambda data: data["link"]["returned"])
        case("{metricsUser.files}/{metricsZipline.storage::bytes}", "1/1.5 KB")
        case("a\\nb {not this} {file.} {file.size::} {", "a\nb {not this} {file.} {file.size::} {")

        def when(data):
            return datetime.datetime.fromisoformat(data["file"]["createdAt"].replace("Z", "+00:00"))

        def clock(t):
            return f"{t.hour % 12 or 12}:{t:%M:%S} {'AM' if t.hour < 12 else 'PM'}"

        def day(t):
            return f"{t.month}/{t.day}/{t.year}"

        case("{file.createdAt}",
             lambda d: f"{when(d):%a %b %d %Y %H:%M:%S} GMT+0000 (Coordinated Universal Time)")
        case("{file.createdAt::iso}", lambda d: d["file"]["createdAt"])
        case("{file.createdAt::unix}", lambda d: str(int(when(d).timestamp())))
        case("{file.createdAt::utc}", lambda d: f"{when(d):%a, %d %b %Y %H:%M:%S} GMT")
        case("{file.createdAt::date}", lambda d: day(when(d)))
        case("{file.createdAt::time}", lambda d: clock(when(d)))
        case("{file.createdAt::locale::de-DE}", lambda d: f"{day(when(d))}, {clock(when(d))}")
        case("{file.createdAt::year}-{file.createdAt::month}-{file.createdAt::day}",
             lambda d: f"{when(d).year}-{when(d).month}-{when(d).day}")
        case("{file.createdAt::hour}:{file.createdAt::minute}:{file.createdAt::second}",
             lambda d: f"{when(d).hour}:{when(d).minute}:{when(d).second}")
        case("{file.createdAt::AMPM}", lambda d: "am" if when(d).hour < 12 else "pm")
        case("{file.createdAt::week}", "{unknown_date_modifier(week)}")

        separator = " ## "
        mock, app = self.hooked(HTTP_WEBHOOK_ON_UPLOAD="MOCK/hook", DISCORD_WEBHOOK_URL="MOCK/discord",
                                DISCORD_ON_UPLOAD_CONTENT=separator.join(t for t, _ in cases))
        app.uploaded((name, "text/plain", b"r" * 1536), headers={"x-zipline-original-name": "true"})
        arrived = {r.path: r for r in mock.wait(2)}
        data = arrived["/hook"].json["data"]
        found = arrived["/discord"].json["content"].split(separator)
        for (template, expected), got in zip(cases, found, strict=True):
            self.assertEqual(got, expected(data) if callable(expected) else expected, template)

    def test_debug_json(self):
        mock, app = self.hooked(DISCORD_WEBHOOK_URL="MOCK/discord", DISCORD_ON_UPLOAD_CONTENT="{debug.json}",
                                DISCORD_ON_UPLOAD_EMBED=json.dumps({"description": "{debug.jsonf}"}))
        [sent] = app.uploaded(("d.txt", "text/plain", b"d"))
        message = mock.wait(1)[0].json
        shown = json.loads(message["content"])
        self.assertEqual(list(shown), ["file", "url", "user", "fileRequest", "link", "metricsUser", "metricsZipline"])
        self.assertEqual(shown["file"]["name"], sent["name"])
        self.assertEqual(message["content"], json.dumps(shown, separators=(",", ":")))
        self.assertEqual(message["embeds"][0]["description"], json.dumps(shown, indent=2))

    def test_nobody_waits_and_failures_are_logged(self):
        def slowly(request):
            time.sleep(3)
            return 500, "no thanks"

        mock, app = self.hooked(slowly, HTTP_WEBHOOK_ON_UPLOAD="MOCK/hook",
                                HTTP_WEBHOOK_ON_SHORTEN="http://127.0.0.1:1/closed")
        started = time.monotonic()
        app.uploaded(("a.txt", "text/plain", b"a"))
        self.assertEqual(app.get("/api/healthcheck").status, 200)      # the only worker is free
        self.assertLess(time.monotonic() - started, 2)
        mock.wait(1)
        self.logged(app, "webhook failed", "no thanks", "500")
        self.shorten(app, destination="https://example.com")
        self.logged(app, "error while sending webhook")
        self.assertNotIn("worker exited", app.output())

    def logged(self, app, *parts):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if any(all(part in line for part in parts) for line in app.output().splitlines()):
                return
            time.sleep(0.05)
        self.fail(f"nothing logged with {parts}:\n{app.output()}")



PNG = b"\x89PNG\r\n\x1a\n" + bytes(range(64))
DATA_PNG = "data:image/png;base64," + base64.b64encode(PNG).decode()


class Provider:
    """Discord, GitHub, Google and an OpenID Connect server, all at one mock."""

    def __init__(self):
        self.token = {"access_token": "at-1", "refresh_token": "rt-1", "id_token": "id.token.1"}
        self.token_status = 200
        self.users = {
            "discord": {"id": "80351110224678912", "username": "nelly", "discriminator": "0", "avatar": "abc"},
            "github": {"id": 583231, "login": "octocat"},
            "google": {"id": "1067", "given_name": "Grace", "name": "Grace Hopper"},
            "oidc": {"sub": "u-42", "preferred_username": " ", "name": "Ada"},
        }

    def __call__(self, request):
        json_type = {"content-type": "application/json; charset=utf-8"}
        profiles = {"/discord.com/api/users/@me": "discord", "/api.github.com/user": "github",
                    "/www.googleapis.com/oauth2/v1/userinfo": "google", "/userinfo": "oidc"}
        tokens = ("/discord.com/api/oauth2/token", "/github.com/login/oauth/access_token",
                  "/oauth2.googleapis.com/token", "/token")
        if request.path in tokens:
            return self.token_status, self.token, json_type
        if request.path in profiles:
            return 200, self.users[profiles[request.path]], json_type
        if request.path.startswith("/cdn.discordapp.com/") or request.path == "/picture":
            return 200, PNG, {"content-type": "image/png"}
        return 404, {}


class OAuth(Remote):
    def configured(self, **env):
        provider = Provider()
        mock = self.mock(provider)
        settings = {"FEATURES_OAUTH_REGISTRATION": "true", "ZIPLINE_OAUTH_TEST_URL": mock.url}
        for name in ("DISCORD", "GITHUB", "GOOGLE", "OIDC"):
            settings[f"OAUTH_{name}_CLIENT_ID"] = f"{name.lower()}-id"
            settings[f"OAUTH_{name}_CLIENT_SECRET"] = f"{name.lower()} secret&"
        for name, path in (("AUTHORIZE", "authorize"), ("TOKEN", "token"), ("USERINFO", "userinfo"),
                           ("END_SESSION", "logout")):
            settings[f"OAUTH_OIDC_{name}_URL"] = f"{mock.url}/{path}"
        settings.update(env)
        return provider, mock, self.app(**settings)

    def start(self, app, name, cookie=None, query=""):
        """-> (the authorize URL's parameters, the pending-sign-in cookie, the URL)"""
        response = app.get(f"/api/auth/oauth/{name}{query}", cookie=cookie)
        self.assertEqual(response.status, 302, response)
        [pending] = [c for c in response.cookies if c.startswith("zipline_oauth=")]
        location = response.headers["location"]
        parameters = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(location).query))
        return parameters, pending, location

    def finish(self, app, name, state, pending, session=None, query="code=the+code%2F1"):
        cookie = "; ".join(c for c in (pending, session) if c)
        return app.get(f"/api/auth/oauth/{name}?{query}&state={state}", cookie=cookie)

    def sign_in(self, app, name, session=None, link=False):
        parameters, pending, _ = self.start(app, name, cookie=session, query="?state=link" if link else "")
        return self.finish(app, name, parameters["state"], pending, session=session)

    def session_of(self, response):
        [session] = [c for c in response.cookies if c.startswith("zipline_session=")]
        return session

    def error(self, response, status, code):
        self.assertEqual((response.status, response.json.get("code")), (status, code), response)
        self.assertFalse([c for c in response.cookies if c.startswith("zipline_session=")])

    def me(self, app, response, to="/dashboard"):
        self.assertEqual((response.status, response.headers["location"]), (302, to), response)
        return app.get("/api/user", cookie=self.session_of(response)).json["user"]

    def test_discord_sign_up_then_sign_in(self):
        provider, mock, app = self.configured()
        parameters, pending, location = self.start(app, "discord")
        redirect = f"http://127.0.0.1:{app.port}/api/auth/oauth/discord"
        self.assertEqual(location.split("?")[0], "https://discord.com/api/oauth2/authorize")
        state = parameters.pop("state")
        self.assertEqual(parameters, {"client_id": "discord-id", "redirect_uri": redirect,
                                      "response_type": "code", "scope": "identify", "prompt": "none"})
        response = self.finish(app, "discord", state, pending)
        user = self.me(app, response)
        self.assertIn("zipline_oauth=", response.cookies)  # used up
        self.assertEqual((user["username"], user["role"]), ("nelly", "USER"))
        [linked] = user["oauthProviders"]
        self.assertEqual((linked["provider"], linked["username"], linked["oauthId"]),
                         ("DISCORD", "nelly", "80351110224678912"))

        token, profile, picture = mock.requests
        self.assertEqual(token.form, {"client_id": "discord-id", "client_secret": "discord secret&",
                                      "grant_type": "authorization_code", "code": "the code/1",
                                      "redirect_uri": redirect, "scope": "identify"})
        self.assertEqual(token.headers["content-type"], "application/x-www-form-urlencoded")
        self.assertEqual(profile.headers["authorization"], "Bearer at-1")
        self.assertEqual(picture.path, "/cdn.discordapp.com/avatars/80351110224678912/abc.png")
        self.assertEqual(app.sql("SELECT avatar FROM \"User\" WHERE username = 'nelly'"), DATA_PNG)
        self.assertEqual(app.sql('SELECT "accessToken", "refreshToken" FROM "OAuthProvider"'), "at-1|rt-1")
        self.assertEqual(app.sql('SELECT "oauthProvider", "oidcIdToken" IS NULL FROM "UserSession" '
                                 'WHERE "oauthProvider" IS NOT NULL'), "DISCORD|t")

        # again: the same account, with the newer tokens and name
        provider.token = {"access_token": "at-2"}
        provider.users["discord"]["username"] = "nelly2"
        again = self.me(app, self.sign_in(app, "discord"))
        self.assertEqual((again["id"], again["username"]), (user["id"], "nelly"))
        self.assertEqual(app.sql('SELECT "accessToken", "refreshToken", username FROM "OAuthProvider"'),
                         "at-2|rt-1|nelly2")
        self.assertEqual(app.sql('SELECT count(*) FROM "User"'), "2")

    def test_github_and_google(self):
        provider, mock, app = self.configured(OAUTH_GOOGLE_REDIRECT_URI="https://x.example/cb")
        provider.users["github"]["avatar_url"] = mock.url + "/picture"
        parameters, pending, location = self.start(app, "github")
        state = parameters.pop("state")
        self.assertEqual(parameters, {"client_id": "github-id", "scope": "read:user",
                                      "redirect_uri": f"http://127.0.0.1:{app.port}/api/auth/oauth/github"})
        user = self.me(app, self.finish(app, "github", state, pending))
        self.assertEqual((user["username"], user["oauthProviders"][0]["oauthId"]), ("octocat", "583231"))
        self.assertEqual(mock.requests[0].json, {"client_id": "github-id", "client_secret": "github secret&",
                                                 "code": "the code/1",
                                                 "redirect_uri": parameters["redirect_uri"]})
        self.assertEqual(mock.requests[0].headers["accept"], "application/json")
        self.assertEqual(app.sql("SELECT avatar FROM \"User\" WHERE username = 'octocat'"), DATA_PNG)

        parameters, pending, location = self.start(app, "google")
        self.assertEqual(location.split("?")[0], "https://accounts.google.com/o/oauth2/auth")
        self.assertEqual((parameters["redirect_uri"], parameters["access_type"], parameters["scope"]),
                         ("https://x.example/cb", "offline", "https://www.googleapis.com/auth/userinfo.profile"))
        user = self.me(app, self.finish(app, "google", parameters["state"], pending))
        self.assertEqual(user["username"], "Grace")

    def test_openid_connect(self):
        provider, mock, app = self.configured()
        provider.users["oidc"]["picture"] = mock.url + "/picture"
        parameters, pending, location = self.start(app, "oidc")
        self.assertEqual(location.split("?")[0], mock.url + "/authorize")
        self.assertEqual((parameters["scope"], parameters["response_type"], parameters["code_challenge_method"]),
                         ("openid email profile offline_access", "code", "S256"))
        response = self.finish(app, "oidc", parameters["state"], pending)
        user = self.me(app, response)
        self.assertEqual(user["username"], "Ada")  # a blank preferred_username is passed over
        verifier = mock.requests[0].form["code_verifier"]
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=")
        self.assertEqual((len(verifier), parameters["code_challenge"]), (43, challenge.decode()))
        self.assertEqual(app.sql("SELECT avatar FROM \"User\" WHERE username = 'Ada'"), DATA_PNG)

        # signing out ends the provider's session too
        response = app.get("/api/auth/logout", cookie=self.session_of(response))
        self.assertEqual(response.status, 200, response)
        url = urllib.parse.urlsplit(response.json["redirectUrl"])
        self.assertEqual(f"{url.scheme}://{url.netloc}{url.path}", mock.url + "/logout")
        self.assertEqual(dict(urllib.parse.parse_qsl(url.query)), {
            "client_id": "oidc-id", "id_token_hint": "id.token.1",
            "post_logout_redirect_uri": f"http://127.0.0.1:{app.port}/auth/login?logged_out=true"})

        # a picture somewhere else is not fetched
        app.sql('DELETE FROM "OAuthProvider"')
        provider.users["oidc"] = {"sub": "u-43", "email": "a@b.example", "picture": "http://localhost:1/picture"}
        before = len(mock.requests)
        user = self.me(app, self.sign_in(app, "oidc"))
        self.assertEqual(user["username"], "a@b.example")
        self.assertEqual(len(mock.requests), before + 2)

    def test_refusals(self):
        provider, mock, app = self.configured(OAUTH_DISCORD_DENIED_IDS="80351110224678912",
                                              OAUTH_GOOGLE_CLIENT_SECRET="")
        parameters, pending, _ = self.start(app, "github")
        state = parameters["state"]
        tampered = state[:-1] + ("0" if state[-1] != "0" else "1")
        self.error(self.finish(app, "github", tampered, pending), 400, 1064)
        self.error(self.finish(app, "github", state, None), 400, 1064)
        self.error(self.finish(app, "oidc", state, pending), 400, 1064)
        other, _, _ = self.start(app, "github")
        self.error(self.finish(app, "github", other["state"], pending), 400, 1064)
        denied = self.finish(app, "github", state, pending, query="error=access_denied")
        self.error(denied, 400, 6008)
        self.assertEqual(denied.json["error"], "E6008: OAuth authorization was denied or failed.")
        self.assertEqual(mock.requests, [])

        self.error(app.get("/api/auth/oauth/github?state=nonsense"), 400, 1064)
        self.error(app.get("/api/auth/oauth/github?code="), 400, 1000)
        self.error(app.get("/api/auth/oauth/github?state=link"), 401, 2000)
        response = app.get("/api/auth/oauth/google")
        self.error(response, 401, 2003)
        self.assertEqual(response.json["error"], "E2003: Google OAuth is not configured.")

        self.error(self.sign_in(app, "discord"), 403, 3017)

        provider.users["github"] = {"id": "583231", "login": "octocat"}  # a string is not an id
        self.error(self.sign_in(app, "github"), 500, 6007)
        provider.users["github"] = {"id": 1, "login": "admin"}
        self.error(self.sign_in(app, "github"), 500, 6010)
        provider.token = {"error": "bad_verification_code"}
        self.error(self.sign_in(app, "github"), 500, 6008)
        provider.token = {"token_type": "bearer"}
        self.error(self.sign_in(app, "github"), 500, 6005)
        provider.token_status = 500
        self.error(self.sign_in(app, "github"), 500, 6004)
        self.assertEqual(app.sql('SELECT count(*) FROM "User"'), "1")

    def test_login_only_and_registration_off(self):
        _, _, app = self.configured(OAUTH_LOGIN_ONLY="true")
        self.error(self.sign_in(app, "github"), 500, 6009)
        _, _, app = self.configured(FEATURES_OAUTH_REGISTRATION="false")
        self.error(app.get("/api/auth/oauth/github"), 403, 3016)

    def test_dashboard(self):
        _, mock, app = self.configured()
        page = app.get("/auth/login").body.decode()
        for part in ('href="/api/auth/oauth/discord"', 'href="/api/auth/oauth/oidc"', 'name="password"'):
            self.assertIn(part, page)

        admin = app.login()
        page = app.get("/dashboard/settings", cookie=admin).body.decode()
        self.assertIn('href="/api/auth/oauth/github?state=link"', page)
        self.sign_in(app, "github", session=admin, link=True)
        page = app.get("/dashboard/settings", cookie=admin).body.decode()
        self.assertNotIn('href="/api/auth/oauth/github?state=link"', page)
        self.assertIn('name="provider" value="GITHUB"', page)
        response = app.post("/dashboard/settings/oauth", body=b"provider=GITHUB", cookie=admin, headers={
            "content-type": "application/x-www-form-urlencoded", "origin": f"http://127.0.0.1:{app.port}"})
        self.assertEqual(response.status, 303, response)
        self.assertEqual(app.sql('SELECT count(*) FROM "OAuthProvider"'), "0")

        # the provider's sign-out, after the form's
        oidc = self.session_of(self.sign_in(app, "oidc"))
        response = app.post("/auth/logout", cookie=oidc, headers={"origin": f"http://127.0.0.1:{app.port}"})
        self.assertEqual(response.status, 200, response)
        page = response.body.decode()
        self.assertIn(f'content="0;url={mock.url}/logout?client_id=oidc-id&amp;post_logout_redirect_uri=', page)

    def test_the_password_form_bypassed(self):
        _, _, app = self.configured(OAUTH_BYPASS_LOCAL_LOGIN="true")
        page = app.get("/auth/login").body.decode()  # several providers: a choice, no password
        self.assertNotIn('name="password"', page)
        self.assertIn('href="/api/auth/oauth/github"', page)
        self.assertIn('name="password"', app.get("/auth/login?local=true").body.decode())

        one = {f"OAUTH_{name}_CLIENT_ID": "" for name in ("DISCORD", "GOOGLE", "OIDC")}
        _, _, app = self.configured(OAUTH_BYPASS_LOCAL_LOGIN="true", **one)
        response = app.get("/auth/login")
        self.assertEqual((response.status, response.headers["location"]), (303, "/api/auth/oauth/github"), response)
        self.assertEqual(app.get("/auth/login?logged_out=true").status, 200)
        response = app.post("/auth/logout", cookie=app.login(), headers={"origin": f"http://127.0.0.1:{app.port}"})
        self.assertEqual(response.headers["location"], "/auth/login?logged_out=true")

    def test_link_and_unlink(self):
        provider, _, app = self.configured()
        admin = app.login()
        response = self.sign_in(app, "github", session=admin, link=True)
        self.assertEqual((response.status, response.headers["location"]), (302, "/dashboard/settings"), response)
        self.assertNotIn("zipline_session=", " ".join(response.cookies))
        listed = app.get("/api/auth/oauth", cookie=admin).json
        self.assertEqual([(p["provider"], p["username"]) for p in listed], [("GITHUB", "octocat")])
        self.error(self.sign_in(app, "github", session=admin, link=True), 400, 1063)
        provider.users["github"] = {"id": 2, "login": "second"}
        self.error(self.sign_in(app, "github", session=admin, link=True), 400, 1063)

        # the linking session has to be the one that comes back
        parameters, pending, _ = self.start(app, "google", cookie=admin, query="?state=link")
        self.error(self.finish(app, "google", parameters["state"], pending, session=app.login()), 400, 1064)

        def unlink(cookie, name):
            return app.request("DELETE", "/api/auth/oauth", cookie=cookie, json_body={"provider": name})

        self.error(unlink(admin, "DISCORD"), 400, 1030)
        self.error(unlink(admin, "github"), 400, 1000)
        response = unlink(admin, "GITHUB")
        self.assertEqual((response.status, response.json), (200, []))

        # without a password, the last way in stays
        nelly = self.session_of(self.sign_in(app, "discord"))
        self.error(unlink(nelly, "DISCORD"), 400, 1043)
        self.assertEqual(self.sign_in(app, "google", session=nelly, link=True).status, 302)
        response = unlink(nelly, "DISCORD")
        self.assertEqual([p["provider"] for p in response.json], ["GOOGLE"])


class Bucket:
    """versitygw with the posix backend: a bucket is a directory, an object a file."""

    IMAGE = os.environ.get("ZIPLINE_TEST_S3", "versity/versitygw:v1.12.0")
    ACCESS, SECRET = "testaccess", "testsecret/with+odd=chars"
    NAME = "zipline-test"

    def __init__(self):
        self.container = f"zipline-asm-s3-{os.getpid()}"
        docker("run", "-d", "--rm", "--name", self.container, "-p", "127.0.0.1::7070", "-v", "/data",
               "-e", f"ROOT_ACCESS_KEY={self.ACCESS}", "-e", f"ROOT_SECRET_KEY={self.SECRET}",
               "-e", "VGW_BACKEND=posix", "-e", "VGW_BACKEND_ARG=/data", self.IMAGE)
        port = int(docker("port", self.container, "7070").stdout.split(":")[-1])
        self.endpoint = f"http://127.0.0.1:{port}"
        docker("exec", self.container, "mkdir", "-p", f"/data/{self.NAME}")
        deadline = time.monotonic() + 30
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), 1).close()
                break
            except OSError:
                if time.monotonic() > deadline:
                    raise
                time.sleep(0.1)

    def close(self):
        docker("rm", "-f", self.container, check=False)

    def shell(self, command, **kwargs):
        return docker("exec", "-i", self.container, "sh", "-c", command, **kwargs).stdout

    def objects(self):
        """{key: size}"""
        listing = self.shell(f"cd /data/{self.NAME} && find . -type f -exec stat -c '%s %n' {{}} +")
        found = {}
        for line in listing.splitlines():
            size, path = line.split(" ", 1)
            if not path.startswith("./.sgwtmp/"):
                found[path[2:]] = int(size)
        return found

    def env(self, **extra):
        return {
            "DATASOURCE_TYPE": "s3",
            "DATASOURCE_S3_ACCESS_KEY_ID": self.ACCESS,
            "DATASOURCE_S3_SECRET_ACCESS_KEY": self.SECRET,
            "DATASOURCE_S3_REGION": "us-east-1",
            "DATASOURCE_S3_BUCKET": self.NAME,
            "DATASOURCE_S3_ENDPOINT": self.endpoint,
            "DATASOURCE_S3_FORCE_PATH_STYLE": "true",
            **extra,
        }


class S3(Remote):
    @classmethod
    def setUpClass(cls):
        cls.bucket = Bucket()

    @classmethod
    def tearDownClass(cls):
        cls.bucket.close()

    def setUp(self):
        self.bucket.shell(f"rm -rf /data/{self.bucket.NAME} && mkdir /data/{self.bucket.NAME}")

    def s3_app(self, workers=1, **env):
        return self.app(workers=workers, **self.bucket.env(**env))

    def settled(self, app, keep=()):
        """the copies fetched for a request are gone once it has been answered"""
        deadline = time.monotonic() + 5
        while sorted(os.listdir(app.temp)) != sorted(keep) and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertEqual(sorted(os.listdir(app.temp)), sorted(keep))

    def clean_log(self, app, expected=None):
        text = app.output()
        errors = [line for line in text.splitlines() if " ERROR " in line and not (expected and expected in line)]
        self.assertEqual(errors, [])
        self.assertNotIn("worker exited", text)
        self.assertNotIn("multipart upload failed", text)

    def test_store_serve_rename_delete(self):
        app = self.s3_app(DATASOURCE_S3_SUBDIRECTORY="files/here")
        self.assertEqual(self.bucket.objects(), {}, "the access test leaves nothing")
        data = os.urandom(100_000)
        [file] = app.uploaded(("a.bin", "application/octet-stream", data))
        name = file["name"]
        self.assertEqual(self.bucket.objects(), {f"files/here/{name}": len(data)})
        self.assertFalse(os.path.exists(app.uploads), "nothing goes to the local directory")
        self.settled(app)

        response = app.get(f"/raw/{name}")
        self.assertEqual((response.status, response.body), (200, data))
        self.assertEqual(response.headers["content-length"], str(len(data)))
        for header, first, last in (("bytes=0-0", 0, 0), ("bytes=500-1499", 500, 1499),
                                    ("bytes=99000-", 99000, 99999), ("bytes=-10", 99990, 99999)):
            response = app.get(f"/raw/{name}", headers={"range": header})
            self.assertEqual((response.status, response.body), (206, data[first:last + 1]), header)
            self.assertEqual(response.headers["content-range"], f"bytes {first}-{last}/{len(data)}")
        response = app.get(f"/raw/{name}", headers={"range": "bytes=100000-"})
        self.assertEqual((response.status, response.headers["content-range"]), (416, f"bytes */{len(data)}"))
        response = app.request("HEAD", f"/raw/{name}")
        self.assertEqual((response.status, response.headers["content-length"], response.body),
                         (200, str(len(data)), b""))
        self.settled(app)

        identifier = app.sql('SELECT "id" FROM "File"')
        [other] = app.uploaded(("b.bin", "application/octet-stream", b"other"))
        response = app.request("PATCH", f"/api/user/files/{identifier}", auth=True,
                               json_body={"name": other["name"]})
        self.assertGreaterEqual(response.status, 400, response)
        response = app.request("PATCH", f"/api/user/files/{identifier}", auth=True,
                               json_body={"name": "renamed file+1.bin"})
        self.assertEqual(response.status, 200, response)
        self.assertEqual(self.bucket.objects(), {"files/here/renamed file+1.bin": len(data),
                                                 f"files/here/{other['name']}": 5})
        response = app.get("/raw/renamed%20file%2B1.bin")
        self.assertEqual((response.status, response.body), (200, data))
        self.assertEqual(app.get(f"/raw/{name}").status, 404)

        status = app.get("/api/server/status", auth=True)
        self.assertEqual(status.json, {"datasource": "s3", "storage": {
            "used": len(data) + 5, "total": None, "available": None,
            "path": f"{self.bucket.NAME}/files/here"}})

        response = app.request("DELETE", f"/api/user/files/{identifier}", auth=True)
        self.assertEqual(response.status, 200, response)
        self.assertEqual(self.bucket.objects(), {f"files/here/{other['name']}": 5})
        self.settled(app)
        self.clean_log(app)

    def test_large_and_chunked_files(self):
        app = self.s3_app()
        data = os.urandom(27 << 20)         # more than one request's worth: parts
        [file] = app.uploaded(("big.bin", "application/octet-stream", data))
        self.assertEqual(self.bucket.objects(), {file["name"]: len(data)})
        response = app.get(f"/raw/{file['name']}")
        self.assertEqual(response.status, 200)
        self.assertEqual(hashlib.sha256(response.body).digest(), hashlib.sha256(data).digest())
        first = (25 << 20) - 3
        response = app.get(f"/raw/{file['name']}", headers={"range": f"bytes={first}-{first + 5}"})
        self.assertEqual((response.status, response.body), (206, data[first:first + 6]))

        piece = test_app.ChunkedUploads.piece
        holder = types.SimpleNamespace(app=app)
        data = os.urandom(70000)
        response = piece(holder, 0, data[:30000], len(data))
        self.assertEqual(response.status, 200, response)
        response = piece(holder, 30000, data[30000:], len(data), response.json["partialToken"])
        self.assertEqual(response.status, 200, response)
        name = response.json["files"][0]["name"]
        self.assertEqual(app.get(f"/raw/{name}").body, data)
        self.assertEqual(self.bucket.objects()[name], len(data))
        self.settled(app)
        self.clean_log(app)

    def test_view_limits_and_expiry_delete_the_object(self):
        app = self.s3_app(TASKS_DELETE_INTERVAL="1s")
        [once] = app.uploaded(("a.txt", "text/plain", b"once"), headers={"x-zipline-max-views": "1"})
        self.assertEqual(app.get(f"/raw/{once['name']}").body, b"once")
        self.assertEqual(app.get(f"/raw/{once['name']}").status, 404)
        [brief] = app.uploaded(("b.txt", "text/plain", b"brief"), headers={"x-zipline-deletes-at": "date=2099-01-01"})
        self.assertIn(brief["name"], self.bucket.objects())
        app.sql("""UPDATE "File" SET "deletesAt" = now() - interval '1 minute' """)
        deadline = time.monotonic() + 15
        while self.bucket.objects() and time.monotonic() < deadline:
            time.sleep(0.1)
        self.assertEqual(self.bucket.objects(), {})
        self.clean_log(app)

    def test_archives(self):
        app = self.s3_app()
        cookie = app.login()
        folder = app.post("/api/user/folders", json_body={"name": "top"}, cookie=cookie).json["id"]
        sent = {}
        for number in range(5):
            data = os.urandom(20000 + number)
            [file] = app.uploaded((f"{number}.bin", "application/octet-stream", data),
                                  headers={"x-zipline-folder": folder})
            sent[file["name"]] = data
        lost = sorted(sent)[0]
        self.bucket.shell(f"rm '/data/{self.bucket.NAME}/{lost}'")
        del sent[lost]

        def archive(path):
            response = app.get(path, cookie=cookie)
            self.assertEqual(response.status, 200, response)
            with zipfile.ZipFile(io.BytesIO(response.body)) as z:
                self.assertIsNone(z.testzip())
                return {name.split("/")[-1]: z.read(name) for name in z.namelist()}

        self.assertEqual(archive(f"/api/user/folders/{folder}/export"), sent)
        self.settled(app)
        # an export of everything does not leave a file out
        self.assertEqual(app.post("/api/user/export", cookie=cookie).status, 500)
        app.sql(f'DELETE FROM "File" WHERE "name" = \'{lost}\'')
        self.assertEqual(app.post("/api/user/export", cookie=cookie).status, 200)
        [row] = app.get("/api/user/export", cookie=cookie).json
        self.assertEqual(row["completed"], True)
        self.assertEqual(archive("/api/user/export?id=" + row["id"]), sent)
        self.settled(app, keep=[row["path"]])
        self.clean_log(app, expected='code="NoSuchKey"')

    def test_orphaned_thumbnails_are_removed(self):
        app = self.s3_app(TASKS_CLEAN_THUMBNAILS_INTERVAL="1s", DATASOURCE_S3_SUBDIRECTORY="sub")
        self.bucket.shell(f"mkdir /data/{self.bucket.NAME}/sub && cd /data/{self.bucket.NAME}/sub && "
                          "echo x > .thumbnail.orphan.jpg && echo y > keep.bin")
        deadline = time.monotonic() + 15
        while "sub/.thumbnail.orphan.jpg" in self.bucket.objects() and time.monotonic() < deadline:
            time.sleep(0.1)
        self.assertEqual(self.bucket.objects(), {"sub/keep.bin": 2})
        self.clean_log(app)

    def test_import_dir(self):
        app = self.s3_app()
        source = os.path.join(app.directory.name, "incoming")
        os.mkdir(source)
        with open(os.path.join(source, "one.txt"), "wb") as f:
            f.write(b"first")
        with open(os.path.join(source, "two words.bin"), "wb") as f:
            f.write(b"second!")
        env = {**self.bucket.env(), "CORE_SECRET": test_app.SECRET, "DATABASE_URL": Postgres.url(app.database),
               "CORE_TEMP_DIRECTORY": app.temp}
        result = subprocess.run([BINARY, "ctl", "import-dir", source], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.bucket.objects(), {"one.txt": 5, "two words.bin": 7})
        response = app.get("/raw/one.txt")
        self.assertEqual((response.status, response.body), (200, b"first"))
        self.assertTrue(response.headers["content-type"].startswith("text/plain"), response)

    def test_a_bucket_that_cannot_be_used_stops_the_start(self):
        for wrong in ({"DATASOURCE_S3_SECRET_ACCESS_KEY": "wrong"}, {"DATASOURCE_S3_BUCKET": "no-such-bucket"}):
            with self.assertRaisesRegex(AssertionError, "error while testing access"):
                App(workers=1, **self.bucket.env(**wrong))



if __name__ == "__main__":
    unittest.main()
