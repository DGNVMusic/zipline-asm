"""The features that talk to other servers, against mocks in this process: the
version check, webhooks, OAuth and S3. Needs Docker for PostgreSQL.

    python3 -I tests/database/test_remote.py build/zipline
"""

import base64
import datetime
import json
import os
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_app import App, Postgres  # noqa: E402  (takes the binary from argv)
from harness import Mock  # noqa: E402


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


if __name__ == "__main__":
    unittest.main()
