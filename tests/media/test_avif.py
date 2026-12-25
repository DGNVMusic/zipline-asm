#!/usr/bin/env python3
"""The AVIF decoder: the HEIF container, AV1 and the conversion to RGBA.

    python3 -I tests/media/test_avif.py build/mediatool

libavif is the reference. What avifenc writes is decoded here and by avifdec,
which uses libaom for the AV1. Lossless RGB files must match exactly; for the
others the planes are the same and only the YUV to RGB rounding and chroma
filtering may differ, by a little. In limited range avifdec's conversion
(libyuv) clips the blue coefficient, so there the source is the reference.
"""
import io
import os
import random
import shutil
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import codec_common as common
from codec_common import CodecTest, REJECTED, run

try:
    from PIL import Image, ImageDraw, ImageOps
except ImportError:
    Image = None

TOOLS = all(shutil.which(t) for t in ("avifenc", "avifdec"))


def photo(width, height, seed=1, alpha=False):
    """Smooth shapes, hard edges and some noise."""
    rng = random.Random(seed)
    small = Image.frombytes("RGB", (9, 7), bytes(rng.randrange(256) for _ in range(9 * 7 * 3)))
    image = small.resize((width, height), Image.BICUBIC)
    draw = ImageDraw.Draw(image)
    for _ in range(12):
        x, y = rng.randrange(width), rng.randrange(height)
        box = (x, y, x + rng.randrange(2, width // 3 + 3), y + rng.randrange(2, height // 3 + 3))
        colour = tuple(rng.randrange(256) for _ in range(3))
        (draw.ellipse if rng.random() < 0.5 else draw.rectangle)(box, fill=colour)
    draw.text((2, 2), "zipline avif 0123456789", fill=(255, 255, 255))
    if alpha:
        mask = Image.new("L", (width, height))
        md = ImageDraw.Draw(mask)
        for x in range(width):
            md.line((x, 0, x, height), fill=x * 255 // max(width - 1, 1))
        md.ellipse((width // 4, height // 4, width * 3 // 4, height * 3 // 4), fill=255)
        md.rectangle((0, 0, width // 5, height // 5), fill=0)
        image.putalpha(mask)
    return image


@unittest.skipUnless(Image and TOOLS, "Pillow, avifenc and avifdec needed")
class Avif(CodecTest):
    def avifenc(self, image, *options, name="in.avif"):
        source = self.path("source.png")
        image.save(source)
        result = run("avifenc", "-s", "8", *options, source, self.path(name))
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        return self.path(name)

    def avifdec(self, path):
        target = self.path("reference.png")
        result = run("avifdec", "-d", "8", path, target)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        return Image.open(target).convert("RGBA")

    def like_avifdec(self, path, what, tolerance=1.0):
        want = self.avifdec(path)
        got = self.decode(path)
        self.assertEqual((got.width, got.height, got.frames), (*want.size, 1), what)
        self.assert_pixels(got.pixels, want.tobytes(), what, tolerance)
        return got

    SIZES = ((1, 1), (2, 3), (16, 16), (17, 33), (31, 5), (200, 150), (319, 241))

    def test_lossless_rgb(self):
        for size in self.SIZES:
            image = photo(*size)
            path = self.avifenc(image, "-l")
            got = self.like_avifdec(path, f"lossless {size}", 0)
            self.assert_pixels(got.pixels, image.convert("RGBA").tobytes(), f"lossless {size} against the source")

    def test_subsampling_and_depth(self):
        for layout in ("444", "422", "420", "400"):
            for depth in ("8", "10", "12"):
                for size in ((64, 48), (201, 133)):
                    path = self.avifenc(photo(*size, seed=3), "-y", layout, "-d", depth, "--min", "10", "--max", "30")
                    self.like_avifdec(path, f"{layout} {depth} bit {size}")

    def test_quantizers(self):
        image = photo(320, 240, seed=5)
        for low, high in ((0, 0), (1, 8), (20, 40), (50, 63)):
            path = self.avifenc(image, "-y", "444", "--min", str(low), "--max", str(high))
            self.like_avifdec(path, f"quantizers {low}..{high}")

    def test_colour_descriptions(self):
        image = photo(96, 80, seed=7)
        for cicp in ("1/13/1", "1/13/6", "9/16/9", "1/13/2"):
            for limited in ("limited", "full"):
                path = self.avifenc(image, "--cicp", cicp, "-r", limited, "-y", "444", "--min", "0", "--max", "10")
                if limited == "full":
                    self.like_avifdec(path, f"cicp {cicp} {limited}")
                else:
                    self.assert_pixels(self.decode(path).pixels, image.convert("RGBA").tobytes(),
                                       f"cicp {cicp} {limited}", 1.5)

    def test_encoder_tools(self):
        image = photo(512, 384, seed=9)
        for options in (["--tilecolslog2", "2", "--tilerowslog2", "1"], ["-a", "tune=ssim", "-a", "sharpness=4"],
                        ["-a", "enable-qm=1"], ["-a", "deltaq-mode=2"], ["-a", "aq-mode=1"],
                        ["-a", "tune-content=screen", "-a", "enable-intrabc=1"]):
            path = self.avifenc(image, "-y", "420", "--min", "20", "--max", "40", *options)
            self.like_avifdec(path, " ".join(options))

    def test_alpha(self):
        for size in ((48, 40), (64, 64), (199, 77)):
            image = photo(*size, seed=11, alpha=True)
            path = self.avifenc(image, "-l")
            got = self.like_avifdec(path, f"lossless alpha {size}", 0)
            self.assertTrue(got.alpha)
            path = self.avifenc(image, "-y", "420", "--min", "20", "--max", "40")
            self.like_avifdec(path, f"lossy alpha {size}", 1.5)

    def test_premultiplied(self):
        image = photo(80, 60, seed=13, alpha=True)
        path = self.avifenc(image, "-p", "-y", "444", "--min", "0", "--max", "0", "--minalpha", "0", "--maxalpha", "0")
        self.like_avifdec(path, "premultiplied", 1.0)

    def test_grid(self):
        for size, grid, options in (((256, 128), "2x1", []), ((192, 192), "3x3", []),
                                    ((384, 256), "3x2", ["-y", "420"])):
            image = photo(*size, seed=15)
            path = self.avifenc(image, "-g", grid, "--min", "10", "--max", "20", *options)
            self.like_avifdec(path, f"grid {grid} {size}", 1.5)
        image = photo(128, 64, seed=17, alpha=True)
        path = self.avifenc(image, "-g", "2x1", "-l")
        self.like_avifdec(path, "grid with alpha", 0)

    def test_transforms(self):
        """Rotation, mirroring and the clean aperture are applied."""
        image = photo(120, 90, seed=19)
        source = image.convert("RGBA")
        turn = {0: None, 1: Image.ROTATE_90, 2: Image.ROTATE_180, 3: Image.ROTATE_270}
        cases = []
        for angle, how in turn.items():
            cases.append((["--irot", str(angle)], source if how is None else source.transpose(how)))
        cases.append((["--imir", "0"], ImageOps.flip(source)))
        cases.append((["--imir", "1"], ImageOps.mirror(source)))
        cases.append((["--crop", "10,20,60,40"], source.crop((10, 20, 70, 60))))
        cases.append((["--crop", "10,20,60,40", "--irot", "1", "--imir", "1"],
                      ImageOps.mirror(source.crop((10, 20, 70, 60)).transpose(Image.ROTATE_90))))
        for options, want in cases:
            path = self.avifenc(image, "-l", *options)
            got = self.decode(path)
            self.assertEqual((got.width, got.height), want.size, options)
            self.assert_pixels(got.pixels, want.tobytes(), " ".join(options))

    def test_profile_and_exif(self):
        image = photo(64, 48, seed=21)
        exif = Image.Exif()
        exif[0x0112] = 6  # avifenc makes an irot of this: a quarter turn
        exif[0x010E] = "kept"
        source = self.path("source.jpg")
        image.save(source, quality=95, exif=exif)
        profile = self.path("profile.icc")
        from PIL import ImageCms
        with open(profile, "wb") as f:
            f.write(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
        target = self.path("meta.avif")
        result = run("avifenc", "-s", "8", "--icc", profile, source, target)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        out = self.convert(target, "out.png")
        with Image.open(out) as converted:
            self.assertEqual(converted.size, (48, 64))
            self.assertEqual(converted.info.get("icc_profile"), self.read(profile))
            self.assertEqual(converted.getexif().get(0x010E), "kept")
            self.assertEqual(converted.getexif().get(0x0112, 1), 1)

    def test_converts(self):
        image = photo(150, 100, seed=23, alpha=True)
        path = self.avifenc(image, "-l")
        for name, quality in (("out.png", 0), ("out.webp", 100), ("out.tif", 100)):  # PNG: every colour
            out = self.convert(path, name, quality)
            self.assert_opens(out)
        with Image.open(self.path("out.png")) as converted:
            self.assert_pixels(converted.convert("RGBA").tobytes(), self.decode(path).pixels, "png")

    def test_damaged(self):
        path = self.avifenc(photo(128, 96, seed=25), "--min", "20", "--max", "40")
        data = self.read(path)
        target = self.path("out.raw")
        for cut in (8, 20, 100, len(data) // 2, len(data) - 10):
            self.assertEqual(self.status("decode", self.write("cut.avif", data[:cut]), target), REJECTED, cut)
        rng = random.Random(1)
        for _ in range(300):
            damaged = bytearray(data)
            for _ in range(rng.choice((1, 2, 8))):
                damaged[rng.randrange(len(damaged))] = rng.randrange(256)
            status = self.status("decode", self.write("damaged.avif", bytes(damaged)), target)
            self.assertIn(status, (0, REJECTED))


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
