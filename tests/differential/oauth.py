"""Sign-in with an OpenID Connect provider against upstream and the rewrite: the
same mock provider serves both, each in its own browser. The other providers'
addresses are fixed, so only their redirects can be compared."""

import base64
import http.client
import json
import re
import urllib.parse

PNG = b"\x89PNG\r\n\x1a\n" + bytes(range(64))
JSON = {"content-type": "application/json; charset=utf-8"}


class Provider:
    """An OpenID Connect server; a test sets `token` and `user` before a sign-in."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.status = 200
        self.token = {"access_token": "at-1", "refresh_token": "rt-1", "id_token": "id.token.1"}
        self.user = {"sub": "u-1", "preferred_username": " ", "name": "Ada Love"}

    def __call__(self, request):
        if request.path == "/token":
            return self.status, self.token, JSON
        if request.path == "/userinfo":
            return 200, self.user, JSON
        if request.path == "/picture":
            return 200, PNG, {"content-type": "Image/PNG; x=1"}
        if request.path == "/page":
            return 200, b"<html>", {"content-type": "text/html"}
        return 404, {}


def env(mock):
    settings = {"FEATURES_OAUTH_REGISTRATION": "true"}
    for name in ("DISCORD", "GITHUB", "OIDC"):  # Google stays unconfigured
        settings[f"OAUTH_{name}_CLIENT_ID"] = f"{name.lower()}-id"
        settings[f"OAUTH_{name}_CLIENT_SECRET"] = f"{name.lower()} secret&"
    for name, path in (("AUTHORIZE", "authorize?tenant=a"), ("TOKEN", "token"), ("USERINFO", "userinfo"),
                       ("END_SESSION", "logout")):
        settings[f"OAUTH_OIDC_{name}_URL"] = f"{mock.url}/{path}"
    return settings


class Browser:
    """Cookies and requests of one visitor to one side."""

    def __init__(self, side):
        self.side, self.cookies = side, {}

    def request(self, method, path, body=None, headers=None):
        headers = dict(headers or {})
        if self.cookies:
            headers["cookie"] = "; ".join(f"{k}={v}" for k, v in self.cookies.items())
        connection = http.client.HTTPConnection("127.0.0.1", self.side.port, timeout=60)
        try:
            connection.request(method, path, body, headers)
            r = connection.getresponse()
            raw = r.read()
            for name, value in r.getheaders():
                if name.lower() == "set-cookie":
                    cookie, _, attributes = value.partition(";")
                    key, _, content = cookie.partition("=")
                    if not content or re.search(r"Max-Age=0\b", attributes):
                        self.cookies.pop(key, None)
                    else:
                        self.cookies[key] = content
            return r.status, {k.lower(): v for k, v in r.getheaders()}, raw
        finally:
            connection.close()

    def signed_in(self):
        return self.request("GET", "/api/user")[0] == 200


def settle(value, side, mock, key=None):
    if isinstance(value, dict):
        return {k: settle(v, side, mock, k) for k, v in value.items() if k != "sessions"}
    if isinstance(value, list):
        return [settle(v, side, mock) for v in value]
    if not isinstance(value, str):
        return value
    value = value.replace(str(side.port), "PORT").replace(urllib.parse.quote(mock.url, safe=""), "MOCK")
    value = value.replace(mock.url, "MOCK").replace(mock.url.split("//")[1], "MOCK")
    value = re.sub(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z", "TIME", value)
    if key in ("id", "userId") and re.fullmatch(r"[a-z0-9]{20,40}", value):
        return "ID"
    return value


def oauth(d, mocks, providers):
    password = {"username": "admin", "password": "correct horse battery"}
    kind = {"content-type": "application/json"}
    admins = [Browser(side) for side in d.sides]
    for admin in admins:
        assert admin.request("POST", "/api/setup", json.dumps(password), kind)[0] == 200, admin.side.output()
        assert admin.request("POST", "/api/auth/login", json.dumps(password), kind)[0] == 200, admin.side.output()

    def shown(browser, mock, status, headers, raw):
        answer = {"status": status}
        if "location" in headers:
            location = urllib.parse.urlsplit(headers["location"])
            query = dict(urllib.parse.parse_qsl(location.query))
            for name in ("state", "code_challenge"):
                if name in query:
                    query[name] = "(random)"
            answer["location"] = [location.scheme, location.netloc, location.path, list(query), query]
        elif headers.get("content-type", "").startswith("application/json"):
            answer["body"] = json.loads(raw)
        return settle(answer, browser.side, mock)

    def visit(label, browsers, path, method="GET", body=None):
        """The same request on both sides -> their raw answers."""
        answers, views = [], []
        for browser, mock in zip(browsers, mocks):
            answer = browser.request(method, path, body and json.dumps(body), kind if body else None)
            answers.append(answer)
            views.append(shown(browser, mock, *answer))
        d.compare(f"oauth: {label}", *views)
        return answers

    def sign_in(label, browsers, name="oidc", link=False, code="the code", tamper=False, forget=False):
        for mock in mocks:
            del mock.requests[:]
        starts = visit(f"{label}: start", browsers, f"/api/auth/oauth/{name}" + ("?state=link" if link else ""))
        answers, views, sent = [], [], []
        for browser, mock, (status, headers, raw) in zip(browsers, mocks, starts):
            if status != 302:
                return None
            query = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(headers["location"]).query))
            state = query["state"]
            if tamper:
                state = state[:-1] + ("0" if state[-1] != "0" else "1")
            if forget:
                browser.cookies.clear()
            answer = browser.request(
                "GET", f"/api/auth/oauth/{name}?" + urllib.parse.urlencode({"code": code, "state": state}))
            answers.append(answer)
            views.append(shown(browser, mock, *answer))
            requests = []
            for request in mock.requests:
                form = dict(urllib.parse.parse_qsl(request.body.decode())) if request.body else {}
                if "code_verifier" in form:
                    form["code_verifier"] = len(form["code_verifier"])
                requests.append([request.method, request.path, request.headers.get("authorization"),
                                 (request.headers.get("content-type") or "").split(";")[0], form])
            sent.append(settle(requests, browser.side, mock))
        d.compare(f"oauth: {label}: callback", *views)
        d.compare(f"oauth: {label}: asked of the provider", *sent)
        return answers

    def me(label, browsers):
        visit(f"{label}: the user", browsers, "/api/user")

    def rows(label):
        for name, query in (
                ("users", 'SELECT username, role, avatar, password IS NULL FROM "User" ORDER BY username'),
                ("providers", 'SELECT p.provider, p.username, p."oauthId", p."accessToken", p."refreshToken", u.username '
                              'FROM "OAuthProvider" p JOIN "User" u ON u.id = p."userId" ORDER BY 1, 3'),
                ("sessions", 'SELECT u.username, s."oauthProvider", s."oidcIdToken" FROM "UserSession" s '
                             'JOIN "User" u ON u.id = s."userId" ORDER BY 1, 2, 3')):
            d.rows(f"oauth: {label}: {name}", query)

    def fresh():
        return [Browser(side) for side in d.sides]

    def pictured(path):
        for provider, mock in zip(providers, mocks):
            provider.user["picture"] = mock.url + path

    # the redirects
    for name in ("discord", "github", "oidc", "google"):
        visit(f"{name} redirect", fresh(), f"/api/auth/oauth/{name}")
    visit("a strange state", fresh(), "/api/auth/oauth/oidc?state=other")
    visit("an empty code", fresh(), "/api/auth/oauth/oidc?code=")
    visit("linking while signed out", fresh(), "/api/auth/oauth/oidc?state=link")
    visit("a code out of nowhere", fresh(), "/api/auth/oauth/oidc?code=x&state=00.11.22")
    sign_in("a tampered state", fresh(), tamper=True)
    sign_in("without the cookie", fresh(), forget=True)

    browsers = fresh()
    starts = [browser.request("GET", "/api/auth/oauth/oidc") for browser in browsers]
    views = []
    for browser, mock, (_, headers, _) in zip(browsers, mocks, starts):
        state = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(headers["location"]).query))["state"]
        views.append(shown(browser, mock, *browser.request(
            "GET", "/api/auth/oauth/oidc?error=access_denied&state=" + state)))
    d.compare("oauth: denied at the provider", *views)

    # an account is made, then found again
    pictured("/picture")
    visitors = fresh()
    sign_in("sign up", visitors)
    me("sign up", visitors)
    rows("sign up")
    for provider in providers:
        provider.token = {"access_token": "at-2", "id_token": "id.token.2"}
        provider.user["name"] = "Ada King"
    visitors = fresh()
    sign_in("sign in", visitors)
    me("sign in", visitors)
    rows("sign in")

    visit("unlink the only way in", visitors, "/api/auth/oauth", "DELETE", {"provider": "OIDC"})
    visit("unlink what is not linked", visitors, "/api/auth/oauth", "DELETE", {"provider": "GITHUB"})
    # upstream also lists what the schema wanted
    d.compare("oauth: unlink nonsense", *(browser.request("DELETE", "/api/auth/oauth", '{"provider":"oidc"}', kind)[0]
                                         for browser in visitors))
    visit("the linked providers", visitors, "/api/auth/oauth")

    logouts = [browser.request("GET", "/api/auth/logout") for browser in visitors]
    d.compare("oauth: signing out", *(
        [status, headers.get("cache-control"), settle(json.loads(raw), browser.side, mock)]
        for browser, mock, (status, headers, raw) in zip(visitors, mocks, logouts)))
    visit("signed out", visitors, "/api/user")

    # linking to an account that has a password
    for provider in providers:
        provider.reset()
    sign_in("linking a linked identity", admins, link=True)
    for provider in providers:
        provider.user = {"sub": "u-admin", "email": "admin@example.com"}
    sign_in("link", admins, link=True)
    rows("link")
    sign_in("linking again", admins, link=True)
    visit("unlink", admins, "/api/auth/oauth", "DELETE", {"provider": "OIDC"})
    rows("unlink")

    # what a provider can get wrong
    def refused(label, **changes):
        for provider in providers:
            provider.reset()
            provider.user["sub"] = "u-" + label.replace(" ", "-")
            for name, value in changes.items():
                setattr(provider, name, value)
        browsers = fresh()
        sign_in(label, browsers)
        return browsers

    refused("a refused code", status=400)
    refused("an error answer", token={"error": "invalid_grant"})
    refused("a list for an answer", token=[1])
    refused("no token", token={"token_type": "bearer"})
    refused("a number for a token", token={"access_token": 7})
    refused("no subject", user={"name": "x"})
    refused("a taken name", user={"sub": "u-taken", "name": "admin"})
    refused("no name", user={"sub": "only-a-subject"})
    for label, path in (("a picture that is a page", "/page"), ("a missing picture", "/absent")):
        for provider, mock in zip(providers, mocks):
            provider.reset()
            provider.user = {"sub": label, "name": label, "picture": mock.url + path}
        sign_in(label, fresh())
    rows("refusals")
