"""Rate limits, on both servers with them switched on. Run by app.py."""

import json

HEADERS = ("x-ratelimit-limit", "x-ratelimit-remaining", "x-ratelimit-reset", "retry-after")


def ratelimits(d):
    for side in d.sides:
        status, headers, raw = side.request(
            "POST", "/api/setup", json.dumps({"username": "admin", "password": "rate limited"}).encode(),
            {"content-type": "application/json"})
        assert status == 200, (side.name, status, raw)
        side.vars = {}
        side.cookie = ""

    def check(label, method, path, data=None, headers=None, times=1):
        for number in range(1, times + 1):
            results = []
            for side in d.sides:
                h = {k: v(side) if callable(v) else v for k, v in (headers or {}).items()}
                body = None
                if data is not None:
                    body = json.dumps(data).encode()
                    h["content-type"] = "application/json"
                status, received, raw = side.request(method, path, body, h)
                shown = {"status": status}
                shown.update({k: received[k] for k in HEADERS if k in received})
                if status == 429:
                    shown["body"] = json.loads(raw)
                if status == 200 and path == "/api/auth/login":
                    side.cookie = received["set-cookie"].split(";")[0]
                results.append(shown)
            d.compare(f"rate limit, {label} #{number}: {method}", *results)

    right = {"username": "admin", "password": "rate limited"}
    check("login", "POST", "/api/auth/login", right)
    cookie = {"cookie": lambda side: side.cookie}
    check("wrong logins", "POST", "/api/auth/login", {"username": "admin", "password": "no"}, times=7)
    check("unreadable bodies do not count", "POST", "/api/auth/login", {}, times=1)
    check("another route", "POST", "/api/auth/register", {"username": "a", "password": "bbbb"}, times=2)
    check("tags", "POST", "/api/user/tags", {"name": "a", "color": "#000000"}, headers=cookie, times=2)
    check("folders", "POST", "/api/user/folders", {"name": "a"}, headers=cookie, times=2)
    check("signed out is refused first", "POST", "/api/user/tags", {"name": "a", "color": "#000000"}, times=2)
    check("an unlimited route", "GET", "/api/user", headers=cookie, times=3)
    check("bulk", "PATCH", "/api/user/files/transaction", {"files": ["x"], "favorite": True}, headers=cookie, times=2)
    check("url password", "POST", "/api/user/urls/x/password", {"password": "no"}, times=2)
