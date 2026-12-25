#!/usr/bin/env python3
"""The JPEG codec.

    python3 -I tests/media/test_jpeg.py build/mediatool

libjpeg's cjpeg (when present) writes every kind of file the decoder reads and
djpeg says what each holds: the two decoders have to agree on every byte.
Pillow supplies CMYK, profiles and EXIF.
"""
import io
import os
import random
import shutil
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import codec_common as common
from codec_common import CodecTest, OK, REJECTED, run

try:
    from PIL import Image, ImageCms
except ImportError:
    Image = None


def netpbm(data):
    """(width, height, RGBA) from djpeg's PGM or PPM."""
    fields = data.split(None, 4)
    channels = 3 if fields[0] == b"P6" else 1
    w, h = int(fields[1]), int(fields[2])
    pixels = data[len(data) - w * h * channels:]
    out = bytearray(b"\xff" * (w * h * 4))
    for i in range(3):
        out[i::4] = pixels[i % channels::channels]
    return w, h, bytes(out)


def scene(size, seed=1):
    """Smooth colour with edges and some noise."""
    rng = random.Random(seed)
    w, h = size
    data = bytearray()
    for y in range(h):
        for x in range(w):
            block = (x // 9 + y // 7) % 3
            data += bytes(((x * 4 + block * 60) % 256, (y * 5 + rng.randrange(8)) % 256,
                           255 if block == 2 else (x + y) % 256))
    return Image.frombytes("RGB", size, bytes(data))


@unittest.skipUnless(Image and shutil.which("cjpeg") and shutil.which("djpeg"), "Pillow, cjpeg and djpeg needed")
class AgainstLibjpeg(CodecTest):
    def check(self, size, *options, mode="RGB", seed=1):
        source = self.path("source.ppm")
        image = scene(size, seed)
        if mode == "L":
            source = self.path("source.pgm")
            image = image.convert("L")
        image.save(source)
        path = self.path("in.jpg")
        result = run("cjpeg", *options, "-outfile", path, source)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        reference = run("djpeg", "-pnm", path)
        self.assertEqual(reference.returncode, 0, reference.stderr.decode())
        w, h, want = netpbm(reference.stdout)
        got = self.decode(path)
        self.assertEqual((got.width, got.height), (w, h))
        self.assert_pixels(got.pixels, want, f"{size} {mode} {options}")

    SIZES = [(1, 1), (2, 2), (3, 5), (4, 4), (8, 8), (17, 9), (33, 31), (100, 75), (227, 149)]
    SAMPLINGS = ["1x1", "2x1", "1x2", "2x2", "4x1", "1x4", "4x2", "3x1"]

    def coded(self, *options):
        for size in self.SIZES:
            self.check(size, *options)

    def test_baseline(self):
        self.coded("-quality", "85")

    def test_samplings(self):
        for sampling in self.SAMPLINGS:
            for size in ((1, 1), (5, 3), (64, 48), (99, 61)):
                self.check(size, "-sample", sampling)
                self.check(size, "-sample", sampling, "-progressive")
        self.check((40, 30), "-sample", "2x2,2x1,1x2")
        self.check((41, 31), "-sample", "1x1,2x2,2x2")

    def test_qualities_and_tables(self):
        for quality in ("1", "10", "50", "95", "100"):
            self.check((64, 40), "-quality", quality)
            self.check((64, 40), "-quality", quality, "-optimize")
        self.check((64, 40), "-quality", "1", "-baseline")

    def test_gray_and_rgb(self):
        for size in self.SIZES:
            self.check(size, "-grayscale")
            self.check(size, mode="L")
        self.check((60, 40), "-rgb")
        self.check((60, 40), "-rgb", "-progressive")

    def test_progressive(self):
        self.coded("-progressive")
        self.coded("-progressive", "-quality", "100", "-sample", "1x1")

    def test_restarts(self):
        for restart in ("1", "3B", "2"):
            self.check((100, 75), "-restart", restart)
            self.check((100, 75), "-restart", restart, "-progressive")
            self.check((100, 75), "-restart", restart, "-arithmetic")
            self.check((100, 75), "-restart", restart, "-arithmetic", "-progressive")

    def test_arithmetic(self):
        self.coded("-arithmetic")
        self.coded("-arithmetic", "-progressive")
        for quality in ("10", "95", "100"):
            self.check((120, 90), "-arithmetic", "-quality", quality)
            self.check((120, 90), "-arithmetic", "-progressive", "-quality", quality, "-sample", "1x1")

    def test_noise(self):
        # large coefficients, long codes
        rng = random.Random(9)
        source = self.path("noise.ppm")
        Image.frombytes("RGB", (160, 120), bytes(rng.choice((0, 255)) for _ in range(160 * 120 * 3))).save(source)
        for options in (["-quality", "100"], ["-quality", "100", "-progressive"], ["-quality", "100", "-arithmetic"],
                        ["-quality", "100", "-optimize", "-sample", "1x1"]):
            path = self.path("in.jpg")
            self.assertEqual(run("cjpeg", *options, "-outfile", path, source).returncode, 0)
            w, h, want = netpbm(run("djpeg", "-pnm", path).stdout)
            self.assert_pixels(self.decode(path).pixels, want, f"noise {options}")


@unittest.skipUnless(Image, "Pillow needed")
class FromPillow(CodecTest):
    def test_cmyk(self):
        image = scene((61, 43)).convert("CMYK")
        for progressive in (False, True):
            path = self.path("in.jpg")
            image.save(path, progressive=progressive, quality=92)
            want = Image.open(path).convert("RGBA").tobytes()
            self.assert_pixels(self.decode(path).pixels, want, "cmyk", tolerance=1)
            # the same data declared YCCK, as Adobe writes CMYK with chroma
            data = bytearray(self.read(path))
            at = data.index(b"Adobe") + 11
            self.assertEqual(data[at], 0)
            data[at] = 2
            path = self.write("ycck.jpg", bytes(data))
            want = Image.open(path).convert("RGBA").tobytes()
            self.assert_pixels(self.decode(path).pixels, want, "ycck", tolerance=1)

    @unittest.skipUnless(shutil.which("jpegtran"), "jpegtran needed")
    def test_transcoded(self):
        path, target = self.path("in.jpg"), self.path("trans.jpg")
        scene((96, 64)).save(path, quality=80)
        for options in (["-progressive"], ["-arithmetic"], ["-rotate", "90"], ["-restart", "1"]):
            self.assertEqual(run("jpegtran", *options, "-outfile", target, path).returncode, 0)
            want = Image.open(target) if options != ["-arithmetic"] else None
            reference = netpbm(run("djpeg", "-pnm", target).stdout)[2]
            self.assert_pixels(self.decode(target).pixels, reference, str(options))

    def test_metadata_and_trailer(self):
        icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        exif = Image.Exif()
        exif[0x0112] = 8
        path = self.path("in.jpg")
        scene((20, 12)).save(path, icc_profile=icc, exif=exif)
        data = self.read(path)
        with open(path, "ab") as f:
            f.write(b"trailing bytes \xff\xd9")
        result = Image.open(self.convert(path, "out.png"))
        self.assertEqual((result.size, result.info.get("icc_profile"), result.getexif().get(274)), ((20, 12), icc, 8))
        self.assertEqual(self.decode(self.write("again.jpg", data)).width, 20)

    def test_rejections(self):
        path = self.path("in.jpg")
        scene((64, 64)).save(path, quality=90)
        good = self.read(path)
        scan = good.index(b"\xff\xda")
        frame = good.index(b"\xff\xc0")
        cases = {
            "cut short": good[:len(good) * 2 // 3],
            "no end": good[:-2],
            "no scan": good[:scan] + b"\xff\xd9",
            "no frame": good[:frame] + b"\xff\xd9",
            "lossless": good[:frame + 1] + b"\xc3" + good[frame + 2:],
            "twelve bits": good[:frame + 4] + b"\x0c" + good[frame + 5:],
            "no height": good[:frame + 5] + b"\0\0" + good[frame + 7:],
            "just a marker": b"\xff\xd8\xff\xd9" + bytes(20),
        }
        for name, data in cases.items():
            source = self.write("bad.jpg", data)
            self.assertEqual(self.status("decode", source, self.path("bad.raw")), REJECTED, name)


@unittest.skipUnless(Image, "Pillow needed")
class Encoding(CodecTest):
    def check(self, image, quality, exact=True, **save):
        source = self.path("source.png")
        image.save(source, **save)
        target = self.convert(source, "out.jpg", quality)
        self.assert_opens(target)
        reference = io.BytesIO()
        image.convert(image.mode if image.mode == "L" else "RGB").save(
            reference, "JPEG", quality=quality, subsampling=2, optimize=True)
        want = Image.open(reference).convert("RGBA").tobytes()
        got = Image.open(target)
        self.assertEqual((got.size, got.mode), (image.size, "L" if image.mode == "L" else "RGB"))
        # the same pixels as libjpeg's own encoding comes to
        self.assert_pixels(got.convert("RGBA").tobytes(), want, f"{image.size} {image.mode} q{quality}",
                           tolerance=0 if exact else 1)
        self.assert_pixels(self.decode(target).pixels, got.convert("RGBA").tobytes(), "our decoder")
        self.assertLessEqual(os.path.getsize(target), len(reference.getvalue()) * 1.02 + 64)

    def test_as_libjpeg(self):
        for size in ((1, 1), (7, 5), (8, 8), (16, 16), (17, 33), (100, 75), (320, 240)):
            for quality in (1, 40, 80, 100):
                self.check(scene(size), quality)
        for size in ((1, 1), (9, 17), (100, 75)):
            self.check(scene(size).convert("L"), 75)

    def test_noise(self):
        rng = random.Random(10)
        image = Image.frombytes("RGB", (240, 160), bytes(rng.choice((0, 3, 128, 255)) for _ in range(240 * 160 * 3)))
        for quality in (50, 100):
            self.check(image, quality)

    def test_transparency_profile_exif(self):
        icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        exif = Image.Exif()
        exif[0x0112] = 3
        image = Image.new("RGBA", (32, 32), (200, 100, 50, 0))
        image.paste((200, 100, 50, 255), (0, 0, 16, 32))
        source = self.path("source.png")
        image.save(source, icc_profile=icc, exif=exif)
        result = Image.open(self.convert(source, "out.jpg", 90))
        self.assertEqual((result.info.get("icc_profile"), result.getexif().get(274)), (icc, 3))
        self.assertLess(max(result.getpixel((28, 8))), 12, "see-through parts go black")
        self.assertGreater(result.getpixel((4, 8))[0], 190)
        # a profile too long for one segment
        big = icc + bytes(200000)
        image.save(source, icc_profile=big)
        self.assertEqual(Image.open(self.convert(source, "out.jpg", 90)).info.get("icc_profile"), big)


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
