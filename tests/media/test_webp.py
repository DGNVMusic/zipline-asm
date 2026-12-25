#!/usr/bin/env python3
"""The WebP codecs.

    python3 -I tests/media/test_webp.py build/mediatool

libwebp is the reference: what cwebp writes must decode to the very pixels
dwebp gives, and what we write dwebp must read back the same way we do.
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
    from PIL import Image, ImageDraw
except ImportError:
    Image = None

TOOLS = all(shutil.which(t) for t in ("cwebp", "dwebp", "webpmux"))


def photo(width, height, seed=1, alpha=False):
    """Smooth shapes and some noise: every kind of block and prediction."""
    rng = random.Random(seed)
    small = Image.frombytes("RGB", (9, 7), bytes(rng.randrange(256) for _ in range(9 * 7 * 3)))
    image = small.resize((width, height), Image.BICUBIC)
    draw = ImageDraw.Draw(image)
    for _ in range(12):
        x, y = rng.randrange(width), rng.randrange(height)
        box = (x, y, x + rng.randrange(2, width // 3 + 3), y + rng.randrange(2, height // 3 + 3))
        colour = tuple(rng.randrange(256) for _ in range(3))
        (draw.ellipse if rng.random() < 0.5 else draw.rectangle)(box, fill=colour)
    draw.text((2, 2), "zipline webp 0123456789", fill=(255, 255, 255))
    corner = bytes(rng.randrange(256) for _ in range((width // 3 + 1) * (height // 3 + 1) * 3))
    image.paste(Image.frombytes("RGB", (width // 3 + 1, height // 3 + 1), corner), (width // 2, height // 2))
    if alpha:
        mask = Image.new("L", (width, height))
        md = ImageDraw.Draw(mask)
        for x in range(width):
            md.line((x, 0, x, height), fill=x * 255 // max(width - 1, 1))
        md.ellipse((width // 4, height // 4, width * 3 // 4, height * 3 // 4), fill=255)
        md.rectangle((0, 0, width // 5, height // 5), fill=0)
        image.putalpha(mask)
    return image


def psnr(a, b):
    total = sum((x - y) ** 2 for x, y in zip(a, b))
    return 99 if not total else 10 * math.log10(255 * 255 * len(a) / total)


@unittest.skipUnless(Image and TOOLS, "Pillow and the webp tools needed")
class Webp(CodecTest):
    def png(self, image, name="source.png"):
        image.save(self.path(name))
        return self.path(name)

    def cwebp(self, image, *options, name="in.webp"):
        result = run("cwebp", "-quiet", *options, self.png(image), "-o", self.path(name))
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        return self.path(name)

    def dwebp(self, path):
        target = self.path("reference.png")
        result = run("dwebp", "-quiet", path, "-o", target)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        return Image.open(target).convert("RGBA")

    def same_as_dwebp(self, path, what):
        want = self.dwebp(path)
        got = self.decode(path)
        self.assertEqual((got.width, got.height, got.frames), (*want.size, 1), what)
        self.assert_pixels(got.pixels, want.tobytes(), what)
        return got

    SIZES = ((1, 1), (2, 3), (16, 16), (17, 33), (31, 5), (200, 150), (319, 241))

    def test_lossy(self):
        for size in self.SIZES:
            image = photo(*size)
            for options in (("-q", "75"), ("-q", "5"), ("-q", "100"), ("-q", "50", "-f", "100", "-sharpness", "7"),
                            ("-q", "40", "-nostrong", "-f", "60"), ("-q", "30", "-segments", "4", "-sns", "100"),
                            ("-q", "60", "-f", "0"), ("-q", "20", "-m", "6", "-sharpness", "3", "-f", "80"),
                            ("-q", "85", "-partition_limit", "50")):
                self.same_as_dwebp(self.cwebp(image, *options), f"{size} {options}")

    def test_lossy_alpha(self):
        for size in ((5, 7), (64, 64), (201, 99)):
            image = photo(*size, alpha=True)
            for options in (("-q", "75"), ("-q", "75", "-alpha_filter", "best"), ("-q", "75", "-alpha_filter", "none"),
                            ("-q", "75", "-alpha_method", "0"), ("-q", "60", "-alpha_q", "30", "-exact")):
                got = self.same_as_dwebp(self.cwebp(image, *options), f"{size} {options}")
                self.assertTrue(got.alpha)

    def lossless_images(self):
        rng = random.Random(5)
        for size in ((1, 1), (3, 2), (90, 61), (256, 256)):
            yield photo(*size)
            yield photo(*size, alpha=True)
        noise = bytes(rng.randrange(256) for _ in range(100 * 80 * 4))
        yield Image.frombytes("RGBA", (100, 80), noise)
        for colours in (1, 2, 3, 4, 5, 16, 17, 200, 256):
            palette = [tuple(rng.randrange(256) for _ in range(4)) for _ in range(colours)]
            image = Image.new("RGBA", (75, 53))
            image.putdata([palette[(x // 3 + y // 5 * 7 + rng.randrange(2)) % colours]
                           for y in range(53) for x in range(75)])
            yield image
        yield Image.new("RGB", (300, 300), (9, 99, 199))
        gradient = Image.new("RGB", (640, 480))
        gradient.putdata([(x % 256, y % 256, (x + y) % 256) for y in range(480) for x in range(640)])
        yield gradient

    def test_lossless(self):
        for i, image in enumerate(self.lossless_images()):
            for options in (("-lossless", "-exact"), ("-lossless", "-exact", "-q", "100", "-m", "6"),
                            ("-lossless", "-exact", "-q", "0", "-m", "0")):
                got = self.same_as_dwebp(self.cwebp(image, *options), f"image {i} {image.size} {options}")
                self.assertEqual(got.pixels, image.convert("RGBA").tobytes())

    def test_encode_lossless(self):
        for i, image in enumerate(self.lossless_images()):
            what = f"image {i} {image.size}"
            target = self.convert(self.png(image), "out.webp", 0)
            self.assert_opens(target)
            want = image.convert("RGBA").tobytes()
            self.assert_pixels(self.dwebp(target).tobytes(), want, what + " dwebp")
            self.assert_pixels(self.decode(target).pixels, want, what + " ours")

    def test_encode_lossy(self):
        for size in ((1, 1), (7, 9), (16, 16), (33, 47), (320, 240)):
            image = photo(*size, seed=3)
            want = image.convert("RGBA").tobytes()
            last = 0
            for quality in (1, 40, 80, 100):
                what = f"{size} q{quality}"
                target = self.convert(self.png(image), "out.webp", quality)
                self.assert_opens(target)
                # both decoders agree, so what we wrote says what we meant
                got = self.same_as_dwebp(target, what)
                if size == (320, 240):
                    # as good as cwebp at the same setting, in not much more
                    theirs = self.cwebp(image, "-q", str(quality))
                    score = psnr(got.pixels, want)
                    self.assertGreater(score, psnr(self.dwebp(theirs).tobytes(), want) - 0.5, what)
                    self.assertGreater(score, last - 0.1, what)
                    self.assertLess(os.path.getsize(target), 1.4 * os.path.getsize(theirs), what)
                    last = score

    def test_encode_lossy_alpha(self):
        image = photo(150, 110, seed=7, alpha=True)
        target = self.convert(self.png(image), "out.webp", 80)
        self.assert_opens(target)
        got = self.same_as_dwebp(target, "alpha")
        # the alpha channel is kept exactly
        self.assertEqual(got.pixels[3::4], image.tobytes()[3::4])

    def animation(self, name, see_through, **save):
        frames = []
        for i in range(5):
            frame = Image.new("RGBA", (96, 64), (0, 0, 0, 0) if see_through else (30, 40, 50, 255))
            draw = ImageDraw.Draw(frame)
            draw.ellipse((5 + i * 12, 8, 40 + i * 12, 48), fill=(200, 40 * i, 40, 255 if i % 2 else 160))
            draw.rectangle((2, 40 + i * 3, 20, 60), fill=(10, 220, 30 * i, 255))
            frames.append(frame)
        path = self.path(name)
        frames[0].save(path, save_all=True, append_images=frames[1:], duration=[10, 20, 30, 40, 50], **save)
        return path

    def composed(self, path):
        image = Image.open(path)
        frames, delays = [], []
        for i in range(image.n_frames):
            image.seek(i)
            frames.append(image.convert("RGBA").tobytes())
            delays.append(image.info.get("duration", 0))
        return image.size, frames, delays

    def test_animation_decoding(self):
        for see_through in (False, True):
            for options in ({"lossless": True}, {"quality": 60}, {"quality": 80, "method": 6, "minimize_size": True},
                            {"lossless": True, "allow_mixed": True, "kmin": 2, "kmax": 3}):
                what = f"{see_through} {options}"
                path = self.animation("in.webp", see_through, loop=4, **options)
                size, frames, delays = self.composed(path)
                got = self.decode(path)
                self.assertEqual((got.width, got.height, got.frames), (*size, len(frames)), what)
                self.assertEqual(got.delays, delays, what)
                self.assert_pixels(got.pixels, b"".join(frames), what)

    def test_animation_encoding(self):
        for see_through in (False, True):
            source = self.animation("source.gif", see_through, disposal=2 if see_through else 1, loop=3)
            size, frames, delays = self.composed(source)
            want = b"".join(frames)
            for quality in (0, 85):
                what = f"{see_through} q{quality}"
                target = self.convert(source, "out.webp", quality)
                result = self.composed(target)
                self.assertEqual((result[0], result[2]), (size, delays), what)
                # GIF counts repeats, WebP plays: libvips writes one more
                self.assertEqual(Image.open(target).info.get("loop"), 4, what)
                ours = self.decode(target).pixels
                self.assert_pixels(ours, b"".join(result[1]), what + " both decoders")
                seen = self.decode(source).pixels
                if quality:
                    self.assertGreater(psnr(ours, seen), 28, what)
                else:
                    self.assert_pixels(ours, seen, what)

    def test_metadata_is_carried(self):
        image = photo(40, 30)
        profile = bytearray(132)
        profile[16:20] = b"RGB "
        exif = Image.Exif()
        exif[274] = 6
        image.save(self.path("source.png"), icc_profile=bytes(profile), exif=exif.tobytes())
        for quality in (0, 80):
            target = self.convert(self.path("source.png"), "out.webp", quality)
            result = Image.open(target)
            self.assertEqual(result.info.get("icc_profile"), bytes(profile))
            self.assertEqual(result.getexif().get(274), 6)
            # and read again from a WebP
            again = Image.open(self.convert(target, "again.png"))
            self.assertEqual(again.info.get("icc_profile"), bytes(profile))
            self.assertEqual(again.getexif().get(274), 6)

    def test_rejections(self):
        good = self.read(self.cwebp(photo(40, 30), "-q", "80"))
        lossless = self.read(self.cwebp(photo(40, 30), "-lossless"))
        bad = [good[:30], lossless[:len(lossless) // 2], b"RIFF\x04\0\0\0WEBP", good[:12] + b"VP8 " + bytes(40),
               lossless[:20] + b"\x2e" + lossless[21:]]
        for data in bad:
            source = self.write("bad.webp", data)
            self.assertEqual(self.status("decode", source, self.path("bad.raw")), REJECTED, data[:40])


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
