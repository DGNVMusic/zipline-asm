"""The dashboard in a real browser: sign in, upload, manage files and URLs.

Needs Docker and Playwright with Chromium, and is skipped without Playwright:

    python3 -m venv venv && venv/bin/pip install playwright
    venv/bin/playwright install --with-deps --only-shell chromium
    make browser PYTHON=venv/bin/python

Set ZIPLINE_SCREENSHOTS to a directory to keep a picture of each page.
"""

import base64
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "database"))

try:
    from playwright.sync_api import expect, sync_playwright
except ImportError:
    print("browser tests SKIPPED: need the Playwright Python package")
    sys.exit(0)

from test_app import App, IMAGE, PASSWORD, USERNAME, Postgres  # noqa: E402

PIXEL = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
)
SHOTS = os.environ.get("ZIPLINE_SCREENSHOTS")


def upload(name, data, kind="text/plain"):
    return {"name": name, "mimeType": kind, "buffer": data}


class Dashboard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        Postgres.start()
        cls.app = App(workers=2, PWA_ENABLED="true")
        cls.url = f"http://127.0.0.1:{cls.app.port}"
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


if __name__ == "__main__":
    print(f"browser tests against {IMAGE}")
    unittest.main(verbosity=1)
