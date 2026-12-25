"""Uploads of pictures and videos: metadata removal, compression and video
thumbnails, against the real binary and a real PostgreSQL. Needs Docker; the
parts that use ffmpeg are skipped without it.

    python3 -I tests/database/test_media.py build/zipline
"""

import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_app import App, IMAGE, PASSWORD, USERNAME, Postgres, docker  # noqa: E402

FFMPEG = shutil.which("ffmpeg")
AVIFENC = shutil.which("avifenc")


def jpeg_with_gps():
    """Not a picture that can be shown, but the segments the stripper walks:
    EXIF with a camera name and a GPS directory, XMP, a comment."""
    # IFD0: Make (ASCII), GPS pointer
    make = b"SECRETCAM\0"
    ifd0 = 8
    gps = ifd0 + 2 + 2 * 12 + 4 + len(make)
    tiff = b"MM\0*" + struct.pack(">I", ifd0)
    tiff += struct.pack(">H", 2)
    tiff += struct.pack(">HHII", 0x010F, 2, len(make), ifd0 + 2 + 2 * 12 + 4)
    tiff += struct.pack(">HHII", 0x8825, 4, 1, gps)
    tiff += struct.pack(">I", 0) + make
    tiff += struct.pack(">H", 1) + struct.pack(">HHI4s", 1, 2, 2, b"N\0\0\0") + struct.pack(">I", 0)

    def segment(marker, data):
        return bytes([0xFF, marker]) + struct.pack(">H", len(data) + 2) + data

    return (b"\xff\xd8" + segment(0xE1, b"Exif\0\0" + tiff)
            + segment(0xE1, b"http://ns.adobe.com/xap/1.0/\0<x>SECRETPLACE</x>")
            + segment(0xFE, b"SECRETNOTE") + segment(0xDB, bytes(65))
            + segment(0xDA, bytes(10)) + b"\x12\x34\xff\x00\x56\xff\xd9")


def png(width=64, height=48):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + bytes(v for x in range(width) for v in ((x * 4) % 256, (y * 5) % 256, (x * y) % 256))
                    for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def video():
    with tempfile.TemporaryDirectory() as directory:
        path = os.path.join(directory, "v.mp4")
        subprocess.run([FFMPEG, "-v", "error", "-f", "lavfi", "-i", "testsrc=size=800x600:rate=10:duration=2",
                        "-pix_fmt", "yuv420p", path], check=True)
        with open(path, "rb") as f:
            return f.read()


class Media(unittest.TestCase):
    ENV = {}

    @classmethod
    def setUpClass(cls):
        # PATH is how the server finds ffmpeg
        cls.app = App(workers=4, PATH=os.environ["PATH"], **cls.ENV)
        credentials = {"username": USERNAME, "password": PASSWORD}
        assert cls.app.request("POST", "/api/setup", json_body=credentials).status == 200
        login = cls.app.request("POST", "/api/auth/login", json_body=credentials)
        cls.cookie = login.cookies[0]
        cls.app.token = cls.app.request("GET", "/api/user/token", cookie=cls.cookie).json["token"]

    @classmethod
    def tearDownClass(cls):
        cls.app.close()

    def upload(self, name, content_type, data, **headers):
        body = (f'--bb\r\nContent-Disposition: form-data; name="file"; filename="{name}"\r\n'
                f"Content-Type: {content_type}\r\n\r\n").encode() + data + b"\r\n--bb--\r\n"
        sent = {"content-type": "multipart/form-data; boundary=bb"}
        sent.update({k.replace("_", "-"): v for k, v in headers.items()})
        r = self.app.request("POST", "/api/upload", body=body, headers=sent, auth=True)
        self.assertEqual(r.status, 200, r)
        return r.json["files"][0]

    def raw(self, name):
        r = self.app.request("GET", "/raw/" + name)
        self.assertEqual(r.status, 200, r)
        return r.body


class Metadata(Media):
    ENV = {"FILES_REMOVE_GPS_METADATA": "true"}

    def test_stripped_on_upload(self):
        file = self.upload("p.jpg", "image/jpeg", jpeg_with_gps())
        self.assertIs(file.get("removedGps"), True)
        stored = self.raw(file["name"])
        for word in (b"SECRETCAM", b"SECRETPLACE", b"SECRETNOTE"):
            self.assertNotIn(word, stored)
        self.assertTrue(stored.startswith(b"\xff\xd8") and stored.endswith(b"\x12\x34\xff\x00\x56\xff\xd9"))
        size = self.app.sql(f"""SELECT "size" FROM "File" WHERE "id" = '{file["id"]}'""")
        self.assertEqual(int(size), len(stored))

    def test_nothing_to_remove(self):
        file = self.upload("p.png", "image/png", png())
        self.assertNotIn("removedGps", file)
        self.assertEqual(self.raw(file["name"]), png())

    def test_not_an_image_type(self):
        data = jpeg_with_gps()
        file = self.upload("p.bin", "application/octet-stream", data)
        self.assertEqual(self.raw(file["name"]), data)

    def test_damaged_picture_is_refused(self):
        body = (b'--bb\r\nContent-Disposition: form-data; name="file"; filename="x.jpg"\r\n'
                b"Content-Type: image/jpeg\r\n\r\n\xff\xd8\xff\xe1\x00\x00 broken\r\n--bb--\r\n")
        r = self.app.request("POST", "/api/upload", body=body, auth=True,
                             headers={"content-type": "multipart/form-data; boundary=bb"})
        self.assertEqual(r.status, 500, r)


class Compression(Media):
    def compressed(self, percent="60", **headers):
        return self.upload("p.png", "image/png", png(), x_zipline_image_compression_percent=percent, **headers)

    def test_formats(self):
        for kind, extension, magic in (("jpg", "jpg", b"\xff\xd8\xff"), ("jpeg", "jpg", b"\xff\xd8\xff"),
                                       ("png", "png", b"\x89PNG"), ("webp", "webp", b"RIFF"),
                                       ("jxl", "jxl", None), (None, "jpg", b"\xff\xd8\xff")):
            headers = {"x_zipline_image_compression_type": kind} if kind else {}
            file = self.compressed(**headers)
            subtype = {"jpg": "jpeg"}.get(extension, extension)
            self.assertEqual(file.get("compressed"), {"mimetype": "image/" + subtype, "ext": extension}, kind)
            self.assertEqual(file["type"], "image/" + subtype)
            self.assertTrue(file["name"].endswith("." + extension), file)
            stored = self.raw(file["name"])
            if magic:
                self.assertTrue(stored.startswith(magic), (kind, stored[:8]))
            else:
                self.assertIn(stored[:2], (b"\xff\x0a", b"\x00\x00"))

    def test_quality_that_is_none(self):
        for percent in ("0", "50.5"):
            file = self.compressed(percent)
            self.assertNotIn("compressed", file, percent)
            self.assertEqual(self.raw(file["name"]), png())

    def test_type_without_percent(self):
        file = self.upload("p.png", "image/png", png(), x_zipline_image_compression_type="webp")
        self.assertNotIn("compressed", file)

    def test_bad_headers(self):
        for headers in ({"x-zipline-image-compression-type": "bmp"},
                        {"x-zipline-image-compression-percent": "101"}):
            r = self.app.request("POST", "/api/upload", body=b"--bb--\r\n", auth=True,
                                 headers={"content-type": "multipart/form-data; boundary=bb", **headers})
            self.assertEqual(r.status, 400, r)

    def keeps(self, name, mimetype, data):
        file = self.upload(name, mimetype, data, x_zipline_image_compression_percent="60")
        self.assertNotIn("compressed", file)
        self.assertEqual(file["type"], mimetype)
        self.assertEqual(self.raw(file["name"]), data)

    def test_jpeg_xl_input_is_kept(self):
        # we write JPEG XL but do not read it; upstream's sharp does not either
        self.keeps("p.jxl", "image/jxl", b"\xff\x0a" + bytes(range(200)))

    def avif(self, pixels):
        with tempfile.TemporaryDirectory() as directory:
            source, target = os.path.join(directory, "a.png"), os.path.join(directory, "a.avif")
            with open(source, "wb") as f:
                f.write(pixels)
            subprocess.run([AVIFENC, source, target], check=True, stdout=subprocess.DEVNULL)
            with open(target, "rb") as f:
                return f.read()

    @unittest.skipUnless(AVIFENC, "needs avifenc")
    def test_avif_input(self):
        data = self.avif(png())
        for kind, magic in (("jpg", b"\xff\xd8\xff"), ("png", b"\x89PNG"), ("webp", b"RIFF"), ("jxl", b"")):
            file = self.upload("p.avif", "image/avif", data, x_zipline_image_compression_percent="80",
                               x_zipline_image_compression_type=kind)
            self.assertIn("compressed", file, kind)
            stored = self.raw(file["name"])
            self.assertTrue(stored.startswith(magic), (kind, stored[:8]))
            if kind == "png":
                self.assertEqual(struct.unpack(">II", stored[16:24]), (64, 48))
        self.assertEqual(os.listdir(self.app.temp), [], "temporary files left behind")

    @unittest.skipUnless(AVIFENC, "needs avifenc")
    def test_transparent_avif(self):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

        rows = b"".join(b"\0" + bytes(v for x in range(32) for v in (200, 20, 20, x * 8)) for _ in range(32))
        source = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 32, 32, 8, 6, 0, 0, 0))
                  + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
        file = self.upload("p.avif", "image/avif", self.avif(source), x_zipline_image_compression_percent="80",
                           x_zipline_image_compression_type="webp")
        self.assertIn("compressed", file)
        stored = self.raw(file["name"])
        self.assertTrue(stored.startswith(b"RIFF"), stored[:8])
        self.assertTrue(b"ALPH" in stored or b"VP8L" in stored, "the transparency is gone")

    def test_broken_avif_is_kept(self):
        self.keeps("p.avif", "image/avif", struct.pack(">I", 20) + b"ftypavif" + bytes(8) + bytes(range(200)))

    def test_broken_picture_is_kept(self):
        data = b"\x89PNG\r\n\x1a\n" + bytes(range(200))
        file = self.upload("p.png", "image/png", data, x_zipline_image_compression_percent="50")
        self.assertNotIn("compressed", file)
        self.assertEqual(self.raw(file["name"]), data)


@unittest.skipUnless(FFMPEG, "needs ffmpeg")
class Thumbnails(Media):
    ENV = {"FEATURES_THUMBNAILS_INSTANTANEOUS": "true"}

    def thumbnail(self, file_id, other_than=None):
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            path = self.app.sql(f"""SELECT "path" FROM "Thumbnail" WHERE "fileId" = '{file_id}'""")
            if path and path != other_than:
                return path
            time.sleep(0.2)
        self.fail("no thumbnail:\n" + self.app.output()[-4000:])

    def test_made_served_and_remade(self):
        file = self.upload("v.mp4", "video/mp4", video())
        path = self.thumbnail(file["id"])
        self.assertRegex(path, r"^\.thumbnail\.%s\.[a-z0-9]{16}\.jpg$" % file["id"])
        r = self.app.request("GET", "/raw/" + path)
        self.assertEqual((r.status, r.headers["content-type"], r.headers["cache-control"]),
                         (200, "image/jpeg", "no-store"), r)
        self.assertTrue(r.body.startswith(b"\xff\xd8\xff"))
        listed = self.app.request("GET", f"/api/user/files/{file['id']}", auth=True).json
        self.assertEqual(listed["thumbnail"], {"path": path})

        page = self.app.request("GET", "/dashboard/files", cookie=self.cookie)
        self.assertIn(("/raw/" + path.replace(".", "%2E")).encode() if b"%2E" in page.body else
                      ("/raw/" + path).encode(), page.body)

        r = self.app.request("POST", "/api/server/thumbnails", json_body={"rerun": True}, auth=True)
        self.assertEqual(r.status, 200, r)
        self.assertEqual(r.json["status"], "Thumbnails are being generated (rerun). This may take a while, "
                                           "check your logs for progress.")
        again = self.thumbnail(file["id"], other_than=path)
        self.assertEqual(self.app.request("GET", "/raw/" + again).status, 200)
        self.assertEqual(self.app.request("GET", "/raw/" + path).status, 404)

    def test_protected(self):
        file = self.upload("s.mp4", "video/mp4", video(), x_zipline_password="hunter2")
        path = self.thumbnail(file["id"])
        self.assertEqual(self.app.request("GET", "/raw/" + path).status, 404)
        token = self.app.request("POST", f"/api/user/files/{file['id']}/password",
                                 json_body={"password": "hunter2"}).json["token"]
        self.assertEqual(self.app.request("GET", f"/raw/{path}?token={token}").status, 200)
        page = self.app.request("GET", "/dashboard/files", cookie=self.cookie).body
        self.assertIn(path.encode(), page)
        self.assertIn(b"token=", page)

    def test_not_a_video_inside(self):
        file = self.upload("n.mp4", "video/mp4", b"not a video at all")
        deadline = time.monotonic() + 20
        while "failed to generate thumbnail" not in self.app.output():
            self.assertLess(time.monotonic(), deadline, self.app.output()[-4000:])
            time.sleep(0.2)
        self.assertEqual(self.app.sql(f"""SELECT count(*) FROM "Thumbnail" WHERE "fileId" = '{file["id"]}'"""), "0")

    def test_unknown_thumbnail(self):
        self.assertEqual(self.app.request("GET", "/raw/.thumbnail.nothing.jpg").status, 404)


class ThumbnailsOff(Media):
    ENV = {"FEATURES_THUMBNAILS_ENABLED": "false"}

    def test_action(self):
        r = self.app.request("POST", "/api/server/thumbnails", json_body={}, auth=True)
        self.assertEqual(r.json.get("code"), 4011, r)


if __name__ == "__main__":
    if not shutil.which("docker") or docker("image", "inspect", IMAGE, check=False).returncode:
        print(f"media tests SKIPPED: need Docker and the {IMAGE} image")
        sys.exit(0)
    Postgres.start()
    try:
        unittest.main()
    finally:
        Postgres.stop()
