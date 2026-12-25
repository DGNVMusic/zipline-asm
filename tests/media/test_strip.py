"""Metadata stripping, checked against exiftool and reference decoders.

    python test_strip.py <mediatool>

Needs Pillow, exiftool, cwebp, cjxl, djxl, avifenc and ffmpeg; a format whose
tool is missing is skipped. With UPSTREAM naming the original (and its
node_modules), its own GPS remover is asked about each file too.
"""

import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

TOOL = os.path.abspath(sys.argv.pop(1)) if len(sys.argv) > 1 else "build/mediatool"

try:
    from PIL import Image
except ImportError:
    Image = None


def have(*tools):
    return Image is not None and all(shutil.which(t) for t in tools)


def run(*args, **kwargs):
    return subprocess.run(args, capture_output=True, **kwargs)


def picture(width=61, height=43):
    image = Image.new("RGB", (width, height))
    image.putdata([((x * 7) % 256, (y * 11) % 256, (x * y) % 256) for y in range(height) for x in range(width)])
    return image


# what exiftool is asked to write: a place, a camera, XMP, IPTC and a comment
TAGS = [
    "-GPSLatitude=48.8584", "-GPSLatitudeRef=N", "-GPSLongitude=2.2945", "-GPSLongitudeRef=E",
    "-Make=SecretCam", "-Model=X1", "-Artist=Somebody", "-XMP-dc:Creator=Somebody",
    "-XMP-photoshop:City=Paris", "-IPTC:City=Paris", "-IPTC:By-line=Somebody", "-Comment=taken at home",
]
FORBIDDEN = ("GPS", "SecretCam", "Somebody", "Paris", "taken at home", "48.8584")


UPSTREAM = os.environ.get("UPSTREAM", "")


def upstream_removes(path):
    """What upstream's removeGps says of a copy of the file: whether it found GPS."""
    script = ("import('./src/lib/gps/index.ts').then(m => "
              "process.stdout.write(String((m.removeGps ?? m.default.removeGps)(require('fs').readFileSync(process.argv[1])))))")
    result = run("node", "--import", "tsx", "-e", script, path, cwd=UPSTREAM)
    if result.returncode:
        raise AssertionError(f"upstream's removeGps failed on {path}: {result.stderr.decode()[-800:]}")
    return result.stdout == b"true"


def metadata(path):
    """Every tag exiftool sees, apart from those about the file itself."""
    result = run("exiftool", "-j", "-a", "-G1", "-n", "-b", "-U", path)
    tags = json.loads(result.stdout)[0]
    return {k: v for k, v in tags.items()
            if not k.startswith(("System:", "ExifTool:", "Composite:", "SourceFile"))}


class Strip(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def path(self, name):
        return os.path.join(self.dir, name)

    def strip(self, source):
        target = self.path("stripped-" + os.path.basename(source))
        result = run(TOOL, "strip", source, target)
        self.assertEqual(result.returncode, 0, f"mediatool failed: {result}")
        return target, int(result.stdout)

    def tag(self, path, *extra):
        result = run("exiftool", "-overwrite_original", "-m", *TAGS, *extra, path)
        self.assertEqual(result.returncode, 0, result.stderr)

    def assertClean(self, path):
        for key, value in metadata(path).items():
            for word in FORBIDDEN:
                self.assertNotIn(word, f"{key}={value}", f"{path}: {key}")

    def pixels(self, path):
        """The picture as a decoder that is not ours sees it."""
        if path.endswith(".jxl"):
            out = self.path("decoded.ppm")
            self.assertEqual(run("djxl", path, out).returncode, 0, path)
            with open(out, "rb") as f:
                return f.read()
        if path.endswith(".avif"):
            out = self.path("decoded.rgb")
            result = run("ffmpeg", "-v", "error", "-y", "-i", path, "-frames:v", "1",
                         "-f", "rawvideo", "-pix_fmt", "rgb24", out)
            self.assertEqual(result.returncode, 0, result.stderr)
            with open(out, "rb") as f:
                return f.read()
        with Image.open(path) as image:
            frames = []
            for n in range(getattr(image, "n_frames", 1)):
                image.seek(n)
                frames.append(image.convert("RGBA").tobytes())
            return b"".join(frames)

    def check(self, source, gps=True, orientation=None):
        before = self.pixels(source)
        self.assertTrue(any("GPS" in k for k in metadata(source)) or not gps, "the test file has no GPS")
        target, flags = self.strip(source)
        self.assertEqual(flags & 1, 1, "nothing was reported removed")
        self.assertEqual(flags & 2, 2 if gps else 0, "the GPS flag")
        self.assertClean(target)
        self.assertEqual(hashlib.sha256(self.pixels(target)).digest(), hashlib.sha256(before).digest(),
                         "the picture changed")
        # upstream handles JPEG, PNG and TIFF here (and HEIC, but not AVIF)
        if UPSTREAM and source.endswith((".jpg", ".png", ".tif")):
            self.assertEqual(upstream_removes(source), gps, "upstream disagrees about the original")
            self.assertFalse(upstream_removes(target), "upstream still finds GPS")
        if orientation is not None:
            values = [v for k, v in metadata(target).items() if k.endswith(":Orientation")]
            self.assertEqual(values[:1], [orientation])
        # once stripped there is nothing left to take
        again, flags = self.strip(target)
        self.assertEqual(flags & 2, 0)
        with open(target, "rb") as a, open(again, "rb") as b:
            self.assertEqual(a.read(), b.read(), "stripping twice changes the file")
        return target

    @unittest.skipUnless(have("exiftool"), "needs Pillow and exiftool")
    def test_jpeg(self):
        for options in ({}, {"progressive": True}, {"restart_marker_blocks": 3}):
            source = self.path("a.jpg")
            picture().save(source, quality=92, **options)
            self.tag(source, "-Orientation#=6")
            self.check(source, orientation=6)

    @unittest.skipUnless(have("exiftool"), "needs Pillow and exiftool")
    def test_jpeg_keeps_profile_and_drops_trailer(self):
        source = self.path("a.jpg")
        from PIL import ImageCms
        profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        picture().save(source, icc_profile=profile)
        self.tag(source)
        with open(source, "ab") as f:
            f.write(b"\xff\xd8 SecretCam trailer at Paris \xff\xd9")
        target = self.check(source)
        with Image.open(target) as image:
            self.assertEqual(image.info.get("icc_profile"), profile)
        with open(target, "rb") as f:
            self.assertTrue(f.read().endswith(b"\xff\xd9"))

    @unittest.skipUnless(have("exiftool"), "needs Pillow and exiftool")
    def test_png(self):
        source = self.path("a.png")
        picture().save(source)
        self.tag(source, "-Orientation#=3", "-PNG:Comment=taken at home", "-PNG:Author=Somebody")
        self.check(source, orientation=3)

    @unittest.skipUnless(have("exiftool", "cwebp"), "needs cwebp and exiftool")
    def test_webp(self):
        plain = self.path("a.png")
        picture().save(plain)
        for options in (["-lossless"], ["-q", "80"]):
            source = self.path("a.webp")
            self.assertEqual(run("cwebp", "-quiet", *options, plain, "-o", source).returncode, 0)
            self.tag(source, "-Orientation#=8")
            self.check(source, orientation=8)

    @unittest.skipUnless(have("exiftool"), "needs Pillow and exiftool")
    def test_tiff(self):
        for compression in (None, "tiff_lzw", "tiff_adobe_deflate"):
            source = self.path("a.tif")
            picture().save(source, compression=compression)
            self.tag(source, "-Orientation#=2")
            self.check(source, orientation=2)

    @unittest.skipUnless(have("exiftool", "avifenc", "ffmpeg"), "needs avifenc, ffmpeg and exiftool")
    def test_avif(self):
        plain = self.path("a.png")
        picture(64, 48).save(plain)
        source = self.path("a.avif")
        self.assertEqual(run("avifenc", plain, source).returncode, 0)
        self.tag(source)
        self.check(source)

    @unittest.skipUnless(have("exiftool", "cjxl", "djxl"), "needs cjxl, djxl and exiftool")
    def test_jxl(self):
        jpeg = self.path("a.jpg")
        picture().save(jpeg, quality=90)
        self.tag(jpeg)
        for options in (["--container=1"], ["--container=1", "--lossless_jpeg=0"]):
            source = self.path("a.jxl")
            self.assertEqual(run("cjxl", jpeg, source, *options).returncode, 0)
            self.tag(source)
            self.check(source)

    @unittest.skipUnless(have("exiftool"), "needs Pillow and exiftool")
    def test_gif(self):
        source = self.path("a.gif")
        frames = [picture().convert("P"), picture().rotate(180).convert("P")]
        frames[0].save(source, save_all=True, append_images=frames[1:], duration=50, loop=0)
        result = run("exiftool", "-overwrite_original", "-XMP-photoshop:City=Paris", "-Comment=taken at home", source)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.check(source, gps=False)

    def test_nothing_to_do(self):
        for name, data in (("a.bin", b"not a picture at all, just bytes"), ("a.jxl", b"\xff\x0a" + bytes(40))):
            source = self.path(name)
            with open(source, "wb") as f:
                f.write(data)
            target, flags = self.strip(source)
            self.assertEqual(flags, 0)


if __name__ == "__main__":
    unittest.main()
