#!/usr/bin/env python3
"""The JPEG XL encoder.

    python3 -I tests/media/test_jxl.py build/mediatool

libjxl's djxl is the judge: lossless files must give back the very pixels,
lossy ones must be close to them, and ffmpeg must open both.
"""
import io
import math
import os
import random
import shutil
import struct
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import codec_common as common
from codec_common import CodecTest, REJECTED, run

try:
    from PIL import Image, ImageDraw, ImageFilter
except ImportError:
    Image = None

TOOLS = all(shutil.which(t) for t in ("djxl", "cjxl"))


def photo(width, height, seed=1, alpha=False):
    """Soft colour, some edges and a little grain."""
    rng = random.Random(seed)
    small = Image.frombytes("RGB", (9, 7), bytes(rng.randrange(256) for _ in range(9 * 7 * 3)))
    image = small.resize((width, height), Image.BICUBIC)
    draw = ImageDraw.Draw(image)
    for _ in range(8):
        x, y = rng.randrange(width), rng.randrange(height)
        box = (x, y, x + rng.randrange(2, width // 3 + 3), y + rng.randrange(2, height // 3 + 3))
        colour = tuple(rng.randrange(256) for _ in range(3))
        (draw.ellipse if rng.random() < 0.5 else draw.rectangle)(box, fill=colour)
    grain = bytes(rng.randrange(7) for _ in range(width * height * 3))
    image = Image.frombytes("RGB", image.size, bytes(min(255, a + b) for a, b in zip(image.tobytes(), grain)))
    image = image.filter(ImageFilter.GaussianBlur(0.6))
    if alpha:
        mask = Image.new("L", (width, height))
        md = ImageDraw.Draw(mask)
        for x in range(width):
            md.line((x, 0, x, height), fill=x * 255 // max(width - 1, 1))
        md.ellipse((width // 4, height // 4, width * 3 // 4, height * 3 // 4), fill=255)
        image.putalpha(mask)
    return image


def psnr(a, b):
    total = sum((x - y) ** 2 for x, y in zip(a, b))
    return 99 if not total else 10 * math.log10(255 * 255 * len(a) / total)


def matrix_profile(red, green, blue, gamma):
    """A small RGB profile: three primaries (D50) and one gamma."""
    def fixed(v):
        return struct.pack(">i", round(v * 65536))

    def xyz(v):
        return b"XYZ \0\0\0\0" + b"".join(map(fixed, v))

    curve = b"curv\0\0\0\0" + struct.pack(">IH", 1, round(gamma * 256)) + b"\0\0"
    text = b"desc\0\0\0\0" + struct.pack(">I", 5) + b"test\0" + bytes(79)
    text += bytes(-len(text) % 4)
    tags = [(b"desc", text), (b"wtpt", xyz((0.9642, 1.0, 0.8249))), (b"rXYZ", xyz(red)), (b"gXYZ", xyz(green)),
            (b"bXYZ", xyz(blue)), (b"rTRC", curve), (b"gTRC", curve), (b"bTRC", curve),
            (b"cprt", b"text\0\0\0\0none\0\0\0\0")]
    table, body, at = [], b"", 128 + 4 + 12 * len(tags)
    for name, data in tags:
        table.append(name + struct.pack(">II", at + len(body), len(data)))
        body += data
    size = at + len(body)
    header = struct.pack(">I4sI4s4s4s", size, b"none", 0x02400000, b"mntr", b"RGB ", b"XYZ ")
    header += struct.pack(">6H", 2026, 1, 1, 0, 0, 0) + b"acsp" + bytes(28)
    header += fixed(0.9642) + fixed(1.0) + fixed(0.8249)
    header += bytes(128 - len(header))
    return header + struct.pack(">I", len(tags)) + b"".join(table) + body


# Display P3's primaries adapted to D50, and Adobe RGB's
P3 = ((0.5151, 0.2412, -0.0011), (0.2920, 0.6922, 0.0419), (0.1571, 0.0666, 0.7841))


@unittest.skipUnless(Image and TOOLS, "Pillow and the libjxl tools needed")
class Jxl(CodecTest):
    def png(self, image, name="source.png", **options):
        image.save(self.path(name), **options)
        return self.path(name)

    def djxl(self, path, name="out.png"):
        target = self.path(name)
        result = run("djxl", path, target)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        return Image.open(target)

    def exact(self, image, what, quality=0):
        target = self.convert(self.png(image), "out.jxl", quality)
        got = self.djxl(target).convert("RGBA")
        self.assertEqual(got.size, image.size, what)
        self.assert_pixels(got.tobytes(), image.convert("RGBA").tobytes(), what)
        return target

    SIZES = ((1, 1), (2, 3), (8, 8), (9, 17), (64, 1), (1, 300), (256, 256), (257, 9), (300, 270))

    def test_lossless(self):
        for size in self.SIZES:
            for alpha in (False, True):
                target = self.exact(photo(*size, seed=size[0], alpha=alpha), f"{size} alpha={alpha}")
        self.assert_opens(target)
        self.exact(photo(90, 70, seed=2), "quality 100", quality=100)

    def test_lossless_kinds(self):
        self.exact(photo(120, 80).convert("L"), "grey")
        self.exact(Image.new("RGB", (500, 400), (3, 200, 77)), "flat")
        noise = Image.frombytes("RGBA", (300, 100), random.Random(5).randbytes(300 * 100 * 4))
        self.exact(noise, "noise")
        # a flat picture costs next to nothing
        flat = self.convert(self.png(Image.new("RGB", (512, 512), (9, 9, 9))), "flat.jxl", 0)
        self.assertLess(os.path.getsize(flat), 200)

    def test_many_groups(self):
        # past 2048 pixels there is a second low-frequency group
        image = photo(2100, 270, seed=3)
        self.exact(image, "wide")
        target = self.convert(self.png(image), "lossy.jxl", 90)
        got = self.djxl(target).convert("RGB")
        self.assertGreater(psnr(got.tobytes(), image.tobytes()), 34)

    def cjxl(self, source, quality):
        """libjxl's own encoder on the same picture: the yardstick."""
        target = self.path("theirs.jxl")
        self.assertEqual(run("cjxl", source, target, "-q", str(quality), "--quiet").returncode, 0)
        return target

    def test_lossy(self):
        for size in self.SIZES:
            image = photo(*size, seed=size[1])
            source = self.png(image)
            target = self.convert(source, "out.jxl", 90)
            got = self.djxl(target).convert("RGB")
            self.assertEqual(got.size, size)
            theirs = self.djxl(self.cjxl(source, 90)).convert("RGB")
            # tiny noisy pictures score low for both: only the gap matters
            self.assertGreater(psnr(got.tobytes(), image.tobytes()), psnr(theirs.tobytes(), image.tobytes()) - 3.5, size)
        self.assert_opens(target)

    def test_lossy_qualities(self):
        image = photo(400, 300, seed=11)
        source = self.png(image)
        last = (0, 0)
        for quality, floor in ((5, 24), (30, 28), (60, 31), (80, 34), (90, 36), (99, 40)):
            target = self.convert(source, "out.jxl", quality)
            got = self.djxl(target).convert("RGB")
            score = (os.path.getsize(target), psnr(got.tobytes(), image.tobytes()))
            self.assertGreater(score[1], floor, quality)
            self.assertGreater(score[0], last[0], quality)
            self.assertGreater(score[1], last[1], quality)
            last = score

    def test_against_cjxl(self):
        image = photo(512, 384, seed=4)
        source = self.png(image)
        for quality in (75, 90):
            ours = self.convert(source, "ours.jxl", quality)
            theirs = self.cjxl(source, quality)
            scores = [psnr(self.djxl(p).convert("RGB").tobytes(), image.tobytes()) for p in (ours, theirs)]
            what = f"q{quality}: {os.path.getsize(ours)} {scores[0]:.1f} / {os.path.getsize(theirs)} {scores[1]:.1f}"
            # not libjxl's equal (no adaptive quantisation): these bound the gap
            self.assertGreater(scores[0], scores[1] - 4, what)
            self.assertLess(os.path.getsize(ours), 2.5 * os.path.getsize(theirs), what)

    def test_lossy_alpha(self):
        for size in ((40, 30), (400, 270)):
            image = photo(*size, seed=7, alpha=True)
            target = self.convert(self.png(image), "out.jxl", 80)
            got = self.djxl(target).convert("RGBA")
            self.assertEqual(got.getchannel("A").tobytes(), image.getchannel("A").tobytes(), size)
            self.assert_opens(target)

    def test_animation(self):
        frames = []
        for i in range(4):
            frame = Image.new("RGB", (300, 280), (30, 40, 50))
            draw = ImageDraw.Draw(frame)
            draw.ellipse((5 + i * 40, 8, 90 + i * 40, 100), fill=(200, 60 * i, 40))
            frames.append(frame)
        source = self.path("in.gif")
        frames[0].save(source, save_all=True, append_images=frames[1:], duration=[100, 200, 300, 400], loop=0)
        decoded = self.decode(source)
        for quality in (0, 90):
            target = self.convert(source, "out.jxl", quality)
            out = self.djxl(target, "out.apng")
            self.assertEqual(getattr(out, "n_frames", 1), 4)
            size = 300 * 280 * 4
            for i in range(4):
                out.seek(i)
                self.assertEqual(round(out.info["duration"]), 100 * (i + 1))
                want = decoded.pixels[i * size:(i + 1) * size]
                self.assert_pixels(out.convert("RGBA").tobytes(), want, f"frame {i} q{quality}",
                                   tolerance=0 if quality == 0 else 2)

    def test_profile_kept_when_lossless(self):
        profile = matrix_profile(*P3, 2.2)
        image = photo(60, 40, seed=8)
        source = self.png(image, icc_profile=profile)
        target = self.convert(source, "out.jxl", 0)
        got = self.djxl(target)
        self.assertEqual(got.info.get("icc_profile"), profile)
        self.assertEqual(got.convert("RGB").tobytes(), image.tobytes())

    def test_profile_converted_when_lossy(self):
        from PIL import ImageCms
        for primaries, gamma in ((P3, 2.2), (((0.6097, 0.3111, 0.0195), (0.2053, 0.6257, 0.0609),
                                              (0.1492, 0.0632, 0.7446)), 2.19921875)):
            profile = matrix_profile(*primaries, gamma)
            for colour in ((200, 100, 50), (40, 180, 90), (90, 90, 200), (128, 128, 128)):
                image = Image.new("RGB", (32, 32), colour)
                source = self.png(image, icc_profile=profile)
                got = self.djxl(self.convert(source, "out.jxl", 99)).convert("RGB")
                want = ImageCms.profileToProfile(image, ImageCms.ImageCmsProfile(io.BytesIO(profile)),
                                                 ImageCms.createProfile("sRGB"))
                for a, b in zip(got.getpixel((9, 9)), want.getpixel((9, 9))):
                    self.assertLessEqual(abs(a - b), 4, (colour, got.getpixel((9, 9)), want.getpixel((9, 9))))

    def test_damaged_profiles(self):
        good = matrix_profile(*P3, 2.2)
        image = photo(24, 24, seed=9)
        rng = random.Random(3)
        for i in range(120):
            bad = bytearray(good)
            for _ in range(rng.randrange(1, 8)):
                bad[rng.randrange(128, len(bad))] = rng.randrange(256)
            source = self.png(image, icc_profile=bytes(bad))
            for quality in ("0", "80"):
                self.assertIn(self.status("convert", source, self.path("out.jxl"), "6", quality), (0, 1))

    def test_metadata(self):
        image = photo(48, 32, seed=10)
        exif = Image.Exif()
        exif[0x010F] = "Zipline Test"
        source = self.png(image, exif=exif)
        target = self.convert(source, "out.jxl", 90)
        data = self.read(target)
        self.assertEqual(data[:12], b"\0\0\0\x0cJXL \r\n\x87\n")
        self.assertIn(b"Exif", data)
        self.assertIn(b"Zipline Test", data)
        self.djxl(target)
        self.assert_opens(target)
        if shutil.which("exiftool"):
            out = run("exiftool", "-s3", "-Make", target).stdout.decode().strip()
            self.assertEqual(out, "Zipline Test")
        # and our own stripper takes it off again
        self.assertEqual(self.status("strip", target, self.path("stripped.jxl")), 0)
        stripped = self.read(self.path("stripped.jxl"))
        self.assertNotIn(b"Zipline Test", stripped)
        self.djxl(self.path("stripped.jxl"))

    def test_not_decoded(self):
        target = self.convert(self.png(photo(8, 8)), "out.jxl", 0)
        self.assertEqual(self.status("decode", target, self.path("x.raw")), REJECTED)


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main(verbosity=2)
