"""The dashboard in a real browser: sign in, upload, manage files and URLs.

Needs Docker and Playwright with Chromium, and is skipped without Playwright:

    python3 -m venv venv && venv/bin/pip install playwright
    venv/bin/playwright install --with-deps --only-shell chromium
    make browser PYTHON=venv/bin/python

Set ZIPLINE_SCREENSHOTS to a directory to keep a picture of each page.
"""

import base64
import hashlib
import hmac
import io
import math
import os
import re
import struct
import sys
import time
import unittest
import urllib.parse
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "database"))

try:
    from playwright.sync_api import expect, sync_playwright
except ImportError:
    print("browser tests SKIPPED: need the Playwright Python package")
    sys.exit(0)

from test_app import App, IMAGE, PASSWORD, USERNAME, Postgres  # noqa: E402
from harness import free_port  # noqa: E402

try:
    import zxingcpp  # reads the QR code as an authenticator app would
    from PIL import Image
except ImportError:
    zxingcpp = None

PIXEL = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
)
SHOTS = os.environ.get("ZIPLINE_SCREENSHOTS")
SAMPLES = os.path.join(HERE, "..", "data", "render")


def upload(name, data, kind="text/plain"):
    return {"name": name, "mimeType": kind, "buffer": data}


class Pages(unittest.TestCase):
    """A server, a browser signed in to it, and no errors in its console."""

    @classmethod
    def start(cls):
        cls.app = App(workers=2, PWA_ENABLED="true")
        cls.url = f"http://127.0.0.1:{cls.app.port}"

    @classmethod
    def setUpClass(cls):
        Postgres.start()
        cls.start()
        cls.playwright = sync_playwright().start()
        cls.browser = cls.playwright.chromium.launch()

        context = cls.browser.new_context(base_url=cls.url)
        page = context.new_page()
        page.goto("/auth/login")
        expect(page).to_have_url(re.compile("/auth/setup$"))
        page.fill("[name=username]", USERNAME)
        page.fill("[name=password]", PASSWORD)
        page.fill("[name=confirm]", PASSWORD)
        page.click("main button")
        expect(page).to_have_url(re.compile("/dashboard$"))
        cls.signed_in = context.storage_state()
        context.close()

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.playwright.stop()
        cls.app.close()
        Postgres.stop()

    def setUp(self):
        self.context = self.browser.new_context(
            base_url=self.url,
            storage_state=self.signed_in,
            permissions=["clipboard-read", "clipboard-write"],
        )
        self.context.set_default_timeout(10_000)
        self.page = self.context.new_page()
        self.errors = []
        self.page.on("pageerror", lambda error: self.errors.append(str(error)))
        self.page.on("console", self.console)
        self.page.on("dialog", self.dialog)
        self.accept = True
        self.questions = []

    def tearDown(self):
        self.context.close()
        self.assertEqual(self.errors, [], "errors in the browser console")

    def console(self, message):
        # refused forms answer 4xx on purpose; a blocked script or style does not look like this
        if message.type == "error" and not message.text.startswith("Failed to load resource"):
            self.errors.append(message.text)

    def dialog(self, dialog):
        self.questions.append(dialog.message)
        dialog.accept() if self.accept else dialog.dismiss()

    def shot(self, name):
        if SHOTS:
            self.page.screenshot(path=os.path.join(SHOTS, name + ".png"), full_page=True)

    def assert_image_loads(self, selector):
        # decode() waits for the picture and fails if the server refused it
        width = self.page.locator(selector).first.evaluate("img => img.decode().then(() => img.naturalWidth)")
        self.assertGreater(width, 0)


class Dashboard(Pages):
    def upload(self, *files, **options):
        page = self.page
        page.goto("/dashboard/upload/file")
        page.set_input_files("input[type=file]", list(files))
        for name, value in options.items():
            page.fill(f"[name=x-zipline-{name}]", value)
        page.select_option("[name=x-zipline-format]", "name")
        page.click("text=Upload >> nth=-1")
        expect(page.locator("main table tr")).to_have_count(len(files))

    def open_file(self, name):
        self.page.goto("/dashboard/files")
        self.page.click(f"a.name:has-text('{name}')")
        expect(self.page.locator("h1")).to_have_text(name)

    def test_login_and_logout(self):
        page = self.page
        self.context.clear_cookies()  # logging out must not end the session the other tests share
        page.goto("/dashboard/files")
        expect(page).to_have_url(re.compile("/auth/login$"))

        page.fill("[name=username]", USERNAME)
        page.fill("[name=password]", "not the password")
        page.click("main button")
        expect(page.locator("[role=alert]")).to_contain_text("1044")
        expect(page.locator("[name=username]")).to_have_value(USERNAME)
        self.shot("login")

        page.fill("[name=password]", PASSWORD)
        page.click("main button")
        expect(page).to_have_url(re.compile("/dashboard$"))
        expect(page.locator("h1")).to_contain_text(USERNAME)

        page.click("text=Logout")
        expect(page).to_have_url(re.compile("/auth/login$"))
        page.goto("/dashboard")
        expect(page).to_have_url(re.compile("/auth/login$"))

    def test_upload_and_manage_a_file(self):
        page = self.page
        self.upload(upload("first.txt", b"one\n"), upload("pixel.png", PIXEL, "image/png"))
        self.shot("uploaded")
        with page.expect_popup() as popup:
            page.click("main table a[target=_blank] >> nth=0")
        popup.value.close()

        page.goto("/dashboard")
        self.assert_image_loads("img[src*='/raw']")
        self.shot("home")

        page.goto("/dashboard/files")
        page.fill("[name=q]", "first")
        page.press("[name=q]", "Enter")
        expect(page.locator("article.file")).to_have_count(1)

        self.open_file("first.txt")
        page.fill("[name=name]", "renamed né.txt")
        page.fill("[name=maxViews]", "50")
        page.click("text=Save changes")
        expect(page.locator("h1")).to_have_text("renamed né.txt")
        expect(page.locator(".notice")).to_be_visible()

        page.click("text=Favorite file")
        expect(page.locator("text=★")).to_be_visible()
        self.shot("file")

        page.click("text=Copy file link")
        copied = page.evaluate("navigator.clipboard.readText()")
        self.assertEqual(copied, self.url + "/u/renamed%20n%C3%A9.txt")

        self.accept = False
        page.click("text=Delete file")
        self.assertIn("renamed né.txt", self.questions[-1])
        expect(page.locator("h1")).to_have_text("renamed né.txt")
        self.accept = True
        page.click("text=Delete file")
        expect(page).to_have_url(re.compile("/dashboard/files"))
        expect(page.locator("text=renamed né.txt")).to_have_count(0)

    def test_protected_image_preview(self):
        self.upload(upload("secret.png", PIXEL, "image/png"), password="hunter2")
        self.open_file("secret.png")
        self.assert_image_loads("main img")
        self.page.check("[name=removePassword]")
        self.page.click("text=Save changes")
        expect(self.page.locator("[name=removePassword]")).to_have_count(0)

    def test_drop_and_bulk_delete(self):
        page = self.page
        page.goto("/dashboard/upload/file")
        page.evaluate(
            """() => {
                const data = new DataTransfer();
                for (const name of ['bulk-a.txt', 'bulk-b.txt']) data.items.add(new File([name], name));
                document.querySelector('.drop').dispatchEvent(
                    new DragEvent('drop', {dataTransfer: data, bubbles: true, cancelable: true}));
            }"""
        )
        page.select_option("[name=x-zipline-format]", "name")
        self.shot("upload")
        page.click("text=Upload >> nth=-1")
        expect(page.locator("main table tr")).to_have_count(2)

        page.goto("/dashboard/files?q=bulk-")
        for box in page.locator("[name=id]").all():
            box.check()
        self.shot("files")
        page.click("button[value=delete]")
        self.assertTrue(self.questions)
        page.goto("/dashboard/files?q=bulk-")
        expect(page.locator("article.file")).to_have_count(0)

    def test_upload_text(self):
        page = self.page
        page.goto("/dashboard/upload/text")
        page.select_option("[name=ext]", "py")
        page.fill("[name=text]", "print('née')\nprint(2)\n")
        page.click("text=Upload >> nth=-1")
        link = page.locator("main table a[target=_blank]").get_attribute("href")
        self.assertTrue(link.endswith(".py"))
        body = page.request.get(link.replace("/u/", "/raw/")).body()
        self.assertEqual(body, "print('née')\nprint(2)\n".encode())

    def test_urls(self):
        page = self.page
        page.goto("/dashboard/urls")
        page.fill("[name=destination]", "https://example.com/a?b=1&c=<2>")
        page.fill("[name=vanity]", "docs")
        page.click("text=Create")
        expect(page.locator("a[href='/go/docs']")).to_be_visible()
        self.shot("urls")

        page.click("text=Edit")
        page.fill("[name=vanity]", "manual")
        page.click("text=Save")
        expect(page.locator("a[href='/go/manual']")).to_be_visible()

        page.click("main table >> text=Delete")
        expect(page.locator("main table")).to_have_count(0)

    def test_settings(self):
        page = self.page
        page.goto("/dashboard/settings")
        page.click("summary")
        page.click("details >> text=Copy")
        self.assertGreater(len(page.evaluate("navigator.clipboard.readText()")), 40)
        with page.expect_download() as download:
            page.click("text=Shorten URL")
        self.assertEqual(download.value.suggested_filename, "zipline-url.sxcu")

        def background():
            return page.evaluate("getComputedStyle(document.documentElement).backgroundColor")

        page.emulate_media(color_scheme="dark")
        dark = background()
        page.emulate_media(color_scheme="light")
        self.assertNotEqual(background(), dark)

        page.select_option("[name=theme]", "builtin:cat_mocha")
        page.select_option("[name=language]", "de")
        page.click("form[action$=appearance] button")
        expect(page.locator("html")).to_have_attribute("lang", "de")
        expect(page.locator("h1")).to_have_text("Einstellungen")
        self.assertNotEqual(background(), dark)
        self.shot("settings")

    def test_narrow_screen(self):
        page = self.page
        page.set_viewport_size({"width": 360, "height": 740})
        for path in ("/dashboard", "/dashboard/files", "/dashboard/upload/file", "/dashboard/urls",
                     "/dashboard/settings"):
            page.goto(path)
            width = page.evaluate("document.documentElement.scrollWidth")
            self.assertLessEqual(width, 360, path + " scrolls sideways")
        self.shot("narrow")


def sample(name):
    with open(os.path.join(SAMPLES, name), "rb") as file:
        return file.read().replace(b"\r\n", b"\n")


def wav():
    """Half a second of a 440 Hz tone."""
    out = io.BytesIO()
    with wave.open(out, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(8000)
        audio.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(i * 440 * math.tau / 8000)))
                                   for i in range(4000)))
    return out.getvalue()


PDF = (b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
       b"3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n")


class ViewPages(Pages):
    """/view/:id for a sample of each kind of file."""

    @classmethod
    def start(cls):
        # a worker serves one connection at a time, and a browser keeps several open
        cls.app = App(workers=16)
        cls.url = f"http://127.0.0.1:{cls.app.port}"

    def upload(self, name, data, kind="text/plain", **headers):
        r = self.page.request.post(
            "/api/upload", multipart={"file": upload(name, data, kind)},
            headers={"x-zipline-format": "name", **{f"x-zipline-{k.replace('_', '-')}": v for k, v in headers.items()}},
        )
        self.assertEqual(r.status, 200, r.text())
        return r.json()["files"][0]["name"]

    def view(self, name, data, kind="text/plain", **headers):
        name = self.upload(name, data, kind, **headers)
        response = self.page.goto("/view/" + urllib.parse.quote(name))
        self.assertEqual(response.status, 200)
        self.assertIn("script-src 'nonce-", response.headers["content-security-policy"])
        return name

    def views(self, name):
        return int(self.app.sql(f"""SELECT "views" FROM "File" WHERE "name" = '{name}'"""))

    def view_settings(self, **view):
        r = self.page.request.patch("/api/user", data={"view": view})
        self.assertEqual(r.status, 200, r.text())

    def colour(self, selector):
        return self.page.locator(selector).first.evaluate("e => getComputedStyle(e).color")

    def test_source_files(self):
        page = self.page
        for name in ("sample.py", "sample.js", "sample.c", "sample.rs", "sample.go", "sample.sh", "sample.sql",
                     "sample.html", "sample.css", "sample.yaml", "sample.json", "sample.rb", "sample.java",
                     "sample.toml", "sample.lua", "sample.php"):
            with self.subTest(name):
                data = sample(name)
                stored = self.view(name, data)
                lines = page.locator(".code .line")
                expect(lines).to_have_count(data.count(b"\n") + 1)
                expect(lines.last).to_be_attached()
                self.assertEqual(page.locator(".code code").text_content().encode(), data)
                # something is coloured
                self.assertNotEqual(self.colour(".code code span.line span"), self.colour(".code .line"))
                # one row for each line, in order
                tops = lines.evaluate_all("all => all.map(e => e.getBoundingClientRect().top)")
                self.assertEqual(tops, sorted(set(tops)))
                self.assertEqual(self.views(stored), 1)
        self.shot("view-source")
        page.click(".code button.copy")
        expect(page.locator(".code button.copy")).to_have_text("Copied")
        self.assertEqual(page.evaluate("navigator.clipboard.readText()").encode(), sample("sample.php"))
        self.assertTrue(page.locator("a:has-text('Download file')").get_attribute("href").endswith("?download=true"))

    def test_long_text_is_folded(self):
        page = self.page
        # not one of the code extensions: a code page shows every line
        self.view("long.out", "".join(f"line {i}\n" for i in range(1, 121)).encode(), "text/plain")
        expect(page.locator(".code .line").nth(49)).to_be_visible()
        expect(page.locator(".code .line").nth(50)).to_be_hidden()
        page.check(".showmore input")
        expect(page.locator(".code .line").nth(119)).to_be_visible()

    def test_markdown(self):
        page = self.page
        self.view("sample.md", sample("sample.md"), "text/markdown")
        rendered = page.locator(".rendered.markdown")
        expect(rendered.locator("h1")).to_have_text("Sample document")
        expect(rendered.locator("table tbody tr")).to_have_count(2)
        expect(rendered.locator(".code .line span").first).to_be_visible()
        expect(rendered.locator("a[href='https://example.com']")).to_have_attribute("target", "_blank")
        expect(page.locator(".source")).to_be_hidden()
        self.shot("view-markdown")
        page.click("text=Hide rendered version")
        expect(rendered).to_be_hidden()
        expect(page.locator(".source .code")).to_be_visible()
        page.click("text=Show rendered version")
        expect(rendered).to_be_visible()

    def test_latex(self):
        page = self.page
        self.view("sample.tex", sample("sample.tex"), "text/x-tex")
        math_element = page.locator(".rendered.tex math")
        expect(math_element).to_be_visible()
        expect(page.locator(".rendered.tex .error")).to_have_count(0)
        # Chromium lays MathML out: an aligned display is wide and several rows high
        box = math_element.bounding_box()
        self.assertGreater(box["width"], 200)
        self.assertGreater(box["height"], 80)
        rows = math_element.locator("mtr").evaluate_all("all => all.map(e => e.getBoundingClientRect().top)")
        self.assertGreater(len(set(rows)), 3)
        self.shot("view-latex")
        page.click("text=Hide rendered version")
        expect(page.locator(".source .code")).to_contain_text("\\begin{aligned}")

        self.view("wrong.tex", b"\\frac{1}", "text/x-tex")
        expect(page.locator(".rendered.tex .error")).to_contain_text("KaTeX error")

    def test_asciinema(self):
        page = self.page
        self.view("sample.cast", sample("sample.cast"), "application/x-asciicast")
        screen = page.locator(".cast .screen")
        expect(page.locator(".cast button")).to_have_text("Play")

        def seek(seconds):
            page.locator(".cast input[type=range]").evaluate(
                "(e, value) => { e.value = value; e.dispatchEvent(new Event('input')); }", round(seconds * 100))
            return [line.rstrip() for line in screen.text_content().split("\n")]

        self.assertEqual(seek(0.6)[:3], ["$ echo hello", "hello world", ""])
        self.assertEqual(seek(0.8)[2], "progress 100%")
        # the quiet seconds are cut to one
        expect(page.locator(".cast .time")).to_contain_text("/ 0:02")
        self.assertEqual(seek(60)[:6], ["red blue green", "box \u250c\u2500\u2500\u2510 and inverse",
                                        "abcXY", "$ done", "", ""])
        colours = screen.locator("span").evaluate_all(
            "all => all.map(e => [e.textContent.trim(), e.style.color]).filter(a => a[0])")
        self.assertIn(["red", "rgb(205, 49, 49)"], colours)
        self.assertIn(["blue", "rgb(0, 135, 255)"], colours)
        self.assertIn(["green", "rgb(1, 200, 3)"], colours)
        self.shot("view-cast")
        seek(0)
        page.click(".cast button")
        expect(page.locator(".cast button")).to_have_text("Pause")
        expect(screen).to_contain_text("$ done")  # it played to the end
        expect(page.locator(".cast button")).to_have_text("Play")

    def test_media(self):
        page = self.page
        self.view("pixel.png", PIXEL, "image/png")
        self.assert_image_loads(".preview img")

        self.view("tone.wav", wav(), "audio/wav")
        page.wait_for_function("document.querySelector('audio').duration > 0.4")

        # a short recording of a canvas, made by the browser itself
        clip = page.evaluate("""async () => {
            const canvas = Object.assign(document.createElement('canvas'), {width: 64, height: 48});
            const paint = canvas.getContext('2d');
            const recorder = new MediaRecorder(canvas.captureStream(30), {mimeType: 'video/webm'});
            const parts = [];
            recorder.ondataavailable = (e) => parts.push(e.data);
            recorder.start();
            for (let i = 0; i < 20; i++) {
                paint.fillStyle = i % 2 ? '#c00' : '#00c';
                paint.fillRect(0, 0, 64, 48);
                await new Promise((done) => setTimeout(done, 20));
            }
            await new Promise((done) => { recorder.onstop = done; recorder.stop(); });
            const bytes = new Uint8Array(await new Blob(parts).arrayBuffer());
            return btoa(String.fromCharCode(...bytes));
        }""")
        self.view("clip.webm", base64.b64decode(clip), "video/webm")
        page.wait_for_function("document.querySelector('video').videoWidth === 64")

        name = self.view("page.pdf", PDF, "application/pdf")
        expect(page.locator(".preview iframe")).to_have_attribute("src", f"/raw/{name}#view=FitH")

        name = self.view("data.bin", b"\x00\x01", "application/octet-stream")
        expect(page.locator(".preview a")).to_have_text(f"Click to view file {name} in a new tab")
        self.assertEqual(self.views(name), 0)

    def test_owners_text_and_embeds(self):
        page = self.page
        self.view_settings(
            enabled=True, embed=True, align="center", showMimetype=True,
            embedTitle="{file.name} by {user.username}", embedDescription="{file.size::bytes} \"&\" <b>",
            embedSiteName="Site", embedColor="#ff0000",
            content="<h2 onclick=alert(1)>{file.name}</h2><script>window.ran = 1</script>"
                    "<img src=x onerror=\"window.ran = 2\"><a href=\"javascript:alert(1)\">a</a>"
                    "<a href=\"{link.raw}\">raw</a>",
        )
        try:
            name = self.view("shown.png", PIXEL, "image/png")
            content = page.locator(".user-content")
            expect(content.locator("h2")).to_have_text(name)
            expect(content).to_have_css("text-align", "center")
            expect(content.locator("a", has_text="raw")).to_have_attribute("href", f"{self.url}/raw/{name}")
            self.assertIsNone(page.evaluate("window.ran"))
            self.assertEqual(content.locator("script, [onclick], [onerror], [href^=javascript]").count(), 0)

            def meta(key):
                return page.locator(f"meta[property='{key}'], meta[name='{key}']").first.get_attribute("content")

            self.assertEqual(meta("og:title"), f"{name} by {USERNAME}")
            self.assertEqual(meta("og:description"), f'{len(PIXEL)} B "&" <b>')
            self.assertEqual(meta("og:site_name"), "Site")
            self.assertEqual(meta("theme-color"), "#ff0000")
            self.assertEqual(meta("og:image"), f"{self.url}/raw/{name}")
            self.assertEqual(meta("twitter:card"), "summary_large_image")
            self.assertEqual(meta("og:url"), f"{self.url}/view/{name}")
            self.shot("view-image")

            link = page.locator("link[type='application/json+oembed']").get_attribute("href")
            r = page.request.get(link)
            self.assertEqual(r.status, 200, r.text())
            self.assertEqual(r.json(), {"version": "1.0", "type": "link", "title": f"{name} by {USERNAME}",
                                        "provider_name": "Site", "provider_url": self.url})

            # a protected file tells nothing until the password is given
            hidden = self.upload("hidden.txt", b"the secret text", password="hunter2")
            page.goto(f"/view/{hidden}")
            expect(page).to_have_title("Password Protected")
            self.assertNotIn("the secret text", page.content())
            self.assertEqual(page.locator("meta[property^='og:']").count(), 0)
            self.assertEqual(page.request.get(f"/oembed?url={urllib.parse.quote(self.url + '/view/' + hidden)}")
                             .status, 404)
            page.fill("[name=password]", "hunter2")
            page.click("button")
            expect(page.locator(".code code")).to_have_text("the secret text")
            self.assertEqual(self.views(hidden), 1)
        finally:
            self.view_settings(enabled=False, embed=False, content="", showMimetype=False)

    def test_gone_and_view_limits(self):
        page = self.page
        name = self.upload("once.txt", b"only once", max_views="1")
        self.assertEqual(page.goto(f"/view/{name}").status, 200)
        expect(page.locator(".code code")).to_have_text("only once")
        self.assertEqual(page.request.get(f"/view/{name}").status, 404)
        self.assertEqual(page.request.get("/view/nothing.txt").status, 404)


def totp(secret, offset=0):
    key = base64.b32decode(secret + "=" * (-len(secret) % 8))
    mac = hmac.new(key, struct.pack(">Q", int(time.time()) // 30 + offset), hashlib.sha1).digest()
    at = mac[-1] & 15
    return f"{(struct.unpack('>I', mac[at:at + 4])[0] & 0x7fffffff) % 1000000:06d}"


class TwoFactor(Pages):
    """TOTP and passkeys, the latter with Chromium's virtual authenticator."""

    @classmethod
    def start(cls):
        # a passkey belongs to a host name, so the address has to be known first
        port = free_port()
        cls.url = f"http://localhost:{port}"
        cls.app = App(workers=2, CORE_PORT=str(port), MFA_TOTP_ENABLED="true", MFA_PASSKEYS_ENABLED="true",
                      MFA_PASSKEYS_RP_ID="localhost", MFA_PASSKEYS_ORIGIN=cls.url)

    def authenticator(self):
        client = self.context.new_cdp_session(self.page)
        client.send("WebAuthn.enable")
        added = client.send("WebAuthn.addVirtualAuthenticator", {"options": {
            "protocol": "ctap2", "transport": "internal", "hasResidentKey": True, "hasUserVerification": True,
            "isUserVerified": True, "automaticPresenceSimulation": True}})
        return client, added["authenticatorId"]

    def test_passkey(self):
        page = self.page
        client, authenticator = self.authenticator()
        page.goto("/dashboard/settings")
        page.click("text=Multi-Factor Authentication")
        page.fill("form[data-passkey-add] [name=name]", "this laptop")
        page.click("form[data-passkey-add] button")
        expect(page).to_have_url(re.compile(r"/dashboard/settings/mfa\?ok=1$"))
        expect(page.locator("main")).to_contain_text("this laptop")
        self.shot("passkey")
        stored = client.send("WebAuthn.getCredentials", {"authenticatorId": authenticator})["credentials"]
        self.assertEqual(len(stored), 1)

        # the browser asks the authenticator, and no password is typed
        for _ in range(2):  # twice: the signature counter has to move on
            self.context.clear_cookies()
            page.goto("/auth/login")
            page.click("[data-passkey-login]")
            expect(page).to_have_url(re.compile("/dashboard$"))
            expect(page.locator("h1")).to_contain_text(USERNAME)

        page.goto("/dashboard/settings/mfa")
        page.click("form:has-text('this laptop') button")
        expect(page.locator("main")).not_to_contain_text("this laptop")
        self.assertTrue(self.questions)
        self.context.clear_cookies()
        page.goto("/auth/login")
        page.click("[data-passkey-login]")
        expect(page.locator("[data-passkey-error]")).to_contain_text("1052")
        expect(page).to_have_url(re.compile("/auth/login$"))

    @unittest.skipUnless(zxingcpp, "need zxing-cpp and Pillow to read the QR code")
    def test_totp(self):
        page = self.page
        page.goto("/dashboard/settings/mfa")
        picture = Image.open(io.BytesIO(page.locator("img.qr").screenshot()))
        address = urllib.parse.urlsplit(zxingcpp.read_barcodes(picture)[0].text)
        query = dict(urllib.parse.parse_qsl(address.query))
        self.assertEqual((address.scheme, address.netloc, address.path), ("otpauth", "totp", f"/Zipline:{USERNAME}"))
        self.assertEqual(query["issuer"], "Zipline")
        secret = query["secret"]
        expect(page.locator("[data-totp-secret]")).to_have_text(secret)
        self.shot("totp")

        page.fill("[name=code]", "000000" if totp(secret) != "000000" else "000001")
        page.click("text=Enable 2FA")
        expect(page.locator("[role=alert]").first).to_contain_text("1045")
        expect(page.locator("[data-totp-secret]")).to_have_text(secret)  # not a new one
        page.fill("[name=code]", totp(secret))
        page.click("text=Enable 2FA")
        expect(page.locator("text=Disable 2FA")).to_be_visible()

        self.context.clear_cookies()
        page.goto("/auth/login")
        page.fill("[name=username]", USERNAME)
        page.fill("[name=password]", PASSWORD)
        page.click("main button.primary")
        page.fill("[name=password]", PASSWORD)
        page.fill("[name=code]", totp(secret))
        page.click("main button.primary")
        expect(page).to_have_url(re.compile("/dashboard$"))

        page.goto("/dashboard/settings/mfa")
        page.fill("[name=code]", totp(secret))
        page.click("text=Disable 2FA")
        expect(page.locator("[data-totp-secret]")).to_be_visible()


if __name__ == "__main__":
    print(f"browser tests against {IMAGE}")
    unittest.main(verbosity=1)
