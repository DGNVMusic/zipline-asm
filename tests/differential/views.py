"""The view pages: statuses, and the tags that chat apps and crawlers read to
embed a file. Run as part of app.py.

The page bodies are not compared: upstream's is its React application.
"""

import html.parser
import json
import urllib.parse

auth = {"authorization": lambda side: side.token}
MULTIPART = "multipart/form-data; boundary=bb"


class Head(html.parser.HTMLParser):
    """The Open Graph and Twitter tags of a page, in order, and its title."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.tags, self.title, self._in_title = [], None, False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "title":
            self._in_title, self.title = True, ""
        elif tag == "meta":
            key = attrs.get("property") or attrs.get("name") or ""
            if key.startswith(("og:", "twitter:")) or key == "theme-color":
                self.tags.append(["property" if "property" in attrs else "name", key, attrs.get("content")])

    handle_startendtag = handle_starttag

    def handle_endtag(self, tag):
        if tag == "title":
            self._in_title = False

    def handle_data(self, data):
        if self._in_title:
            self.title += data


def multipart(filename, content_type, data):
    return (
        f'--bb\r\nContent-Disposition: form-data; name="file"; filename="{filename}"\r\n'
        f"Content-Type: {content_type}\r\n\r\n"
    ).encode() + data + b"\r\n--bb--\r\n"


FILES = (
    ("image", "shot.png", "image/png", b"\x89PNG\r\n\x1a\n" + bytes(40)),
    ("video", "clip.mp4", "video/mp4", bytes(40)),
    ("audio", "tone.mp3", "audio/mpeg", bytes(40)),
    ("text", "note-v.txt", "text/plain", b"hello <there>\n"),
    ("code", "script.py", "text/x-python", b"print(1)\n"),
    ("pdf", "paper.pdf", "application/pdf", b"%PDF-1.4\n"),
    ("other", "blob.dat", "application/octet-stream", bytes(10)),
    ("odd name", "a & b's.png", "image/png", bytes(8)),
)

EMBED = {
    "enabled": True, "embed": True, "embedMediaOnly": False,
    "embedTitle": "{file.originalName} by {user.username}",
    "embedDescription": '{file.size::bytes} "&" <b>',
    "embedSiteName": "Zipline {file.type}", "embedColor": "#123456",
}


def view_pages(d):
    compared = []  # upstream's tags: the comparison means nothing without any

    def fetch(side, path, headers=None):
        status, _, raw = side.request("GET", path, None, headers or {})
        return status, raw

    def page(label, path, headers=None):
        results = []
        for side in d.sides:
            status, raw = fetch(side, path(side) if callable(path) else path, headers)
            head = Head()
            if status != 404:  # upstream's 404 here is its development server's
                head.feed(raw.decode("utf-8", "replace"))
            results.append((status, head))
        (_, ours), (_, theirs) = results
        compared.extend(theirs.tags)
        # upstream writes a title only along with embed tags; this page always has one
        titles = theirs.title is not None
        shown = [
            json.loads(scrubbed(side, {"status": status, "tags": head.tags, "title": head.title if titles else None}))
            for side, (status, head) in zip(d.sides, results)
        ]
        d.compare(f"view page, {label}", *shown)

    def scrubbed(side, value):
        text = json.dumps(value).replace(str(side.port), "PORT")
        for name, secret in side.vars.items():
            if name.startswith("view "):
                text = text.replace(secret, "{" + name + "}")
        return text

    def settings(view):
        d.check("view settings", "PATCH", "/api/user", json_body={"view": view}, headers=auth, compare_body=False)

    for side in d.sides:
        for key, name, content_type, data in FILES:
            status, _, raw = side.request("POST", "/api/upload", multipart(name, content_type, data), {
                "authorization": side.token, "content-type": MULTIPART,
                "x-zipline-format": "name", "x-zipline-original-name": "true",
            })
            assert status == 200, (side.name, key, status, raw)
            file = json.loads(raw)["files"][0]
            side.vars[f"view {key}"] = file["id"]
            side.vars[f"path {key}"] = "/view/" + urllib.parse.urlsplit(file["url"]).path.rsplit("/", 1)[1]

    def every(label, headers=None):
        for key, *_ in FILES:
            page(f"{label}, {key}", lambda side, key=key: side.vars[f"path {key}"], headers)

    settings({"enabled": False})
    every("no view settings")
    settings(EMBED)
    every("rich embeds")
    every("behind https", {"x-forwarded-proto": "https"})
    page("cf-visitor", lambda side: side.vars["path image"], {"cf-visitor": '{"scheme":"https"}'})
    settings({**EMBED, "embed": False, "embedMediaOnly": True})
    every("media only")
    settings({**EMBED, "embed": False, "embedMediaOnly": False})
    every("view without embeds")
    settings({**EMBED, "embedTitle": "", "embedDescription": None, "embedSiteName": "", "embedColor": ""})
    every("empty templates")
    settings(EMBED)
    d.check("view, no preview for one file", "PATCH", lambda side: f"/api/user/files/{side.vars['view image']}",
            json_body={"discordPreviewMode": "none"}, headers=auth, compare_body=False)
    page("preview mode none", lambda side: side.vars["path image"])

    page("missing file", "/view/nothing.txt")
    for side in d.sides:
        side.sql(f"""UPDATE "File" SET "deletesAt" = now() - interval '1 day' WHERE "id" = '{side.vars["view pdf"]}'""")
        side.sql(f"""UPDATE "File" SET "maxViews" = 1, "views" = 1 WHERE "id" = '{side.vars["view other"]}'""")
    page("expired file", lambda side: side.vars["path pdf"])
    page("spent file", lambda side: side.vars["path other"])
    d.check("view, set a password", "PATCH", lambda side: f"/api/user/files/{side.vars['view code']}",
            json_body={"password": "sesame"}, headers=auth, compare_body=False)
    page("locked file", lambda side: side.vars["path code"])

    for vanity, limit in (("view-open", None), ("view-once", 1)):
        d.check("view, shorten", "POST", "/api/user/urls",
                json_body={"destination": "https://example.com/v", "vanity": vanity},
                headers={**auth, **({"x-zipline-max-views": str(limit)} if limit else {})}, compare_body=False)
    for label, path in (("url", "/view/url/view-open"), ("url once", "/view/url/view-once"),
                        ("url spent", "/view/url/view-once"), ("no url", "/view/url/nothing")):
        d.check(f"view page, {label}", "GET", path, compare_body=False,
                ignore=("content-type", "cache-control", "content-security-policy", "x-content-type-options"))

    # A page without a script counts nothing for media. Text is not listed: the
    # rewrite counts it as the page is made, upstream when its page fetches it.
    d.rows("view counts", """SELECT "name", "views" FROM "File" WHERE "name" IN
        ('shot.png', 'clip.mp4', 'tone.mp3') ORDER BY "name" """)
    d.compare("view pages carried embed tags", len(compared) > 100, True)
    settings({"enabled": False, "embed": False, "embedMediaOnly": False, "embedTitle": None,
              "embedDescription": None, "embedSiteName": None, "embedColor": None})
