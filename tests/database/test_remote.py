"""The features that talk to other servers, against mocks in this process: the
version check, webhooks, OAuth and S3. Needs Docker for PostgreSQL.

    python3 -I tests/database/test_remote.py build/zipline
"""

import hashlib
import json
import os
import sys
import threading
import time
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_app import App, Postgres  # noqa: E402  (takes the binary from argv)


class Request:
    def __init__(self, method, path, headers, body):
        self.method = method
        self.path, _, query = path.partition("?")
        self.query = dict(urllib.parse.parse_qsl(query, keep_blank_values=True))
        self.headers = headers
        self.body = body

    @property
    def json(self):
        return json.loads(self.body)

    @property
    def form(self):
        return dict(urllib.parse.parse_qsl(self.body.decode(), keep_blank_values=True))


class Mock:
    """An HTTP server that records what it is asked. `answer(request)` returns
    (status, body) or (status, body, headers); a dict or list body is JSON."""

    def __init__(self, answer=None):
        self.requests = []
        self.answer = answer or (lambda request: (200, {}))
        self.arrived = threading.Condition()
        mock = self

        class Handler(BaseHTTPRequestHandler):
            def serve(self):
                body = self.rfile.read(int(self.headers.get("content-length") or 0))
                headers = {name.lower(): value for name, value in self.headers.items()}
                request = Request(self.command, self.path, headers, body)
                status, reply, *extra = mock.answer(request)
                if isinstance(reply, (dict, list)):
                    reply = json.dumps(reply).encode()
                elif isinstance(reply, str):
                    reply = reply.encode()
                self.send_response(status)
                for name, value in (extra[0] if extra else {}).items():
                    self.send_header(name, value)
                self.send_header("content-length", str(len(reply)))
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(reply)
                with mock.arrived:
                    mock.requests.append(request)
                    mock.arrived.notify_all()

            do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = serve

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def wait(self, count=1, timeout=20):
        with self.arrived:
            if not self.arrived.wait_for(lambda: len(self.requests) >= count, timeout):
                raise AssertionError(f"{len(self.requests)} requests arrived, not {count}")
        return self.requests

    def close(self):
        self.server.shutdown()
        self.server.server_close()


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


if __name__ == "__main__":
    unittest.main()
