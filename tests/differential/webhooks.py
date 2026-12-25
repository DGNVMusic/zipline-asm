"""What upstream and the rewrite send to webhooks for the same uploads and short
URLs: the JSON ones and Discord messages made from templates."""

import json
import re
import time

DATE = re.compile(r"(Mon|Tue|Wed|Thu|Fri|Sat|Sun),? [A-Za-z0-9 ]{11}\d\d:\d\d:\d\d GMT"
                  r"(\+0000 \(Coordinated Universal Time\))?")
CLOCK = re.compile(r"(\d+/\d+/\d{4}(, )?)?(\b\d{1,2}:\d\d:\d\d( [AP]M)?)|\b\d+/\d+/\d{4}\b")
UNIX = re.compile(r"\b1[789]\d{8}\b")

NAME = "Report é☃ Straße ×÷ À.TXT"
TEMPLATES = [
    "{file.originalName}", "{FILE.originalName}", "{file.Name}", "{file.originalName::upper}", "{file.originalName::lower}",
    "{file.type::upper}", "{file.originalName::reverse}", "{file.originalName::length}",
    "{file.originalName::hex}", "{file.originalName::string}", "{file.type::base64}", "{file.type::title}",
    "{user.username::title}", "{user.role::lower}", "{user.view}", "{user.quickLinks}",
    "{user.avatar}{user.password}{user.passkeys}{file.tags}", "{user.totpEnabled}",
    "{user.totpEnabled::istrue[\"2fa\"||\"no 2fa\"]}", "{file.size}", "{file.size::bytes}",
    "{file.size::comma}", "{file.size::hex}/{file.size::octal}/{file.size::binary}/{file.size::string}",
    '{file.size::>=1536["big"||"small"]}', '{file.size::>1536["big"||"small"]}',
    '{file.size::<=1536["{user.username}"||"no"]}', '{file.size::<1536["a"||"b"]}',
    '{file.size::=1536["a"||"b"]}', '{file.size::>["a"||"b"]}', '{file.size::>x["a"||"b"]}',
    "{file.size::>1}", '{file.size::~1["a"||"b"]}', '{file.size::exists["a"||"b"]}', '{file.size["a"||"b"]}',
    '{file.type::=TEXT/plain["yes"||"no"]}', '{file.type::$text["y"||"n"]}', '{file.type::^plain["y"||"n"]}',
    '{file.type::~xt/["y"||"n"]}', '{file.type::~zz["y"||"n"]}', "{file.type::$text}",
    '{file.type::=["y"||"n"]}', "{file.name::nope}", "{file.views}", '{file.views::<1["unseen"||"seen"]}',
    '{file.favorite::istrue["fav"||"not"]}', "{file.favorite::upper}", "{file.maxViews}",
    "{file.deletesAt}", '{file.deletesAt::exists["gone"||"stays"]}', "{file.deletesAt::iso}",
    '{file.deletesAt::istrue["a"||"b"]}', '{file.originalName::exists["{file.originalName}"||"-"]}',
    "{file.nothing}{file.userId}{link.nothing}", "{user.name}", "{user.originalName}", "{url.code}",
    "{fileRequest.name}", '{file.originalName::exists["{file.size::>1["in"||"out"]}"||""]}',
    "{file.name::a.b}", "{file.name::}", "{file.name:: }", '{file.name::["x"||"y"]}', "{{file.size}}",
    "{metricsUser.files}/{metricsUser.urls}/{metricsUser.fileViews}/{metricsUser.urlViews}",
    "{metricsZipline.files}/{metricsZipline.storage::bytes}", "a\\nb {not this} {file.} {file.size::} {",
    "{file.createdAt}", "{file.createdAt::string}", "{file.createdAt::unix}", "{file.createdAt::utc}",
    "{file.createdAt::date}", "{file.createdAt::time}", "{file.createdAt::locale}",
    "{file.createdAt::year}-{file.createdAt::month}-{file.createdAt::day}", "{file.createdAt::ampm}",
    "{file.createdAt::AMPM}", "{file.createdAt::week}", '{file.createdAt::exists["y"||"n"]}',
    "{user.createdAt::year}", "{link.returned}", "{link.raw::length}",
]
SEPARATOR = " ## "

EMBED = {"title": "{file.originalName}", "description": "{file.type}", "footer": "{file.size::bytes}",
         "color": "#f80", "thumbnail": True, "imageOrVideo": True, "timestamp": True}
ENV = {
    "HTTP_WEBHOOK_ON_UPLOAD": "MOCK/json/upload",
    "HTTP_WEBHOOK_ON_SHORTEN": "MOCK/json/shorten",
    "HTTP_WEBHOOK_ON_FILE_REQUEST": "MOCK/json/request",
    "DISCORD_WEBHOOK_URL": "MOCK/discord",
    "DISCORD_ON_UPLOAD_CONTENT": SEPARATOR.join(TEMPLATES),
    "DISCORD_ON_SHORTEN_CONTENT": "{url.code} {url.vanity} {url.destination} {url.views::comma} {url.enabled} "
                                  "{url.createdAt::year} {link.returned} {link.raw} {file.name} {url.userId::length}",
    "DISCORD_ON_SHORTEN_USERNAME": "links",
    "DISCORD_ON_FILE_REQUEST_EMBED": json.dumps(EMBED),
    "FEATURES_FILE_REQUESTS": "true",
}


def settle(value, side, key=None):
    """What differs by nature becomes a name."""
    if isinstance(value, dict):
        return {k: settle(v, side, k) for k, v in value.items()}
    if isinstance(value, list):
        return [settle(v, side) for v in value]
    if not isinstance(value, str):
        return value
    for name, found in sorted(side.vars.items(), key=lambda item: -len(item[1])):
        value = value.replace(found, "{" + name + "}")
    value = value.replace(str(side.port), "PORT")
    value = re.sub(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z", "TIME", value)
    value = DATE.sub("DATE", value)
    value = CLOCK.sub("CLOCK", value)
    value = UNIX.sub("UNIX", value)
    if key in ("id", "userId", "folderId", "fileRequestId") and re.fullmatch(r"[a-z0-9]{20,40}", value):
        return "ID"
    return value


def webhooks(d, mocks, multipart):
    password = {"username": "admin", "password": "correct horse battery"}
    received = [[], []]
    for side in d.sides:
        kind = {"content-type": "application/json"}
        status = side.request("POST", "/api/setup", json.dumps(password), kind)[0]
        assert status == 200, side.output()
        status, headers, _ = side.request("POST", "/api/auth/login", json.dumps(password), kind)
        side.cookie = headers["set-cookie"].split(";")[0]
        status, _, raw = side.request("GET", "/api/user/token", headers={"cookie": side.cookie})
        side.token = json.loads(raw)["token"]

    def step(label, count, act):
        """Do the same to both and compare the `count` messages each then sends."""
        sent = []
        for side, mock in zip(d.sides, mocks):
            before = len(mock.requests)
            act(side)
            try:
                mock.wait(before + count)
            except AssertionError as missing:
                raise AssertionError(f"{label}, {side.name}: {missing}\n{side.output()}")
            time.sleep(0.3)
            arrived = sorted(mock.requests[before:], key=lambda r: r.path)
            sent.append([(r.method, r.path, r.headers.get("content-type"), r.headers.get("x-zipline-webhook"),
                          r.headers.get("x-zipline-webhook-type"), settle(r.json, side)) for r in arrived])
        d.compare(f"{label}: how many", [s[1] for s in sent[0]], [s[1] for s in sent[1]])
        for ours, theirs in zip(*sent):
            if ours[1] == "/discord" and isinstance(ours[5].get("content"), str) and SEPARATOR in ours[5]["content"]:
                a, b = (m[5]["content"].split(SEPARATOR) for m in (ours, theirs))
                for template, x, y in zip(TEMPLATES, a, b):
                    d.compare(f"{label}: {template}", x, y)
                d.compare(f"{label}: templates", len(a), len(b))
                ours, theirs = ((*m[:5], {k: v for k, v in m[5].items() if k != "content"}) for m in (ours, theirs))
            d.compare(f"{label}: {ours[1]}", list(ours), list(theirs))

    def remember(side, raw):
        answer = json.loads(raw)
        [file] = answer["files"]
        side.vars["name"], side.vars["file"] = file["name"], file["id"]

    def upload(side):
        body, headers = multipart((NAME, "text/plain", b"r" * 1536)), {"content-type": "multipart/form-data; boundary=bb"}
        status, _, raw = side.request("POST", "/api/upload", body, {
            **headers, "authorization": side.token, "x-zipline-original-name": "true"})
        assert status == 200, (side.name, raw)
        remember(side, raw)

    step("an upload", 2, upload)

    def shorten(side):
        body = json.dumps({"destination": "https://example.com/a b?c=<d>&e=\"f\""})
        status, _, raw = side.request("POST", "/api/user/urls", body,
                                      {"content-type": "application/json", "authorization": side.token})
        assert status == 200, (side.name, raw)
        side.vars["short"] = json.loads(raw)["code"]

    step("a short URL", 2, shorten)

    def requested(side):
        status, _, raw = side.request("POST", "/api/user/file-requests",
                                      json.dumps({"name": "Send", "allowUploaderInfo": True}),
                                      {"content-type": "application/json", "authorization": side.token})
        assert status == 200, (side.name, raw)
        side.vars["request"] = json.loads(raw)["id"]
        body, headers = multipart(("p.png", "image/png", b"p" * 300)), {"content-type": "multipart/form-data; boundary=bb"}
        status, _, raw = side.request("POST", "/api/upload", body, {
            **headers, "x-zipline-file-request": side.vars["request"], "x-zipline-uploader-name": "Ann%20%C3%A9",
            "x-zipline-uploader-note": "n" * 500, "x-zipline-original-name": "true"})
        assert status == 200, (side.name, raw)
        remember(side, raw)

    step("a file request", 2, requested)
