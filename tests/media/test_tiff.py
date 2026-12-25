#!/usr/bin/env python3
"""The TIFF codec (and the LZW and PackBits under it).

    python3 -I tests/media/test_tiff.py build/mediatool

Sources come from Pillow, rewritten by libtiff's tiffcp (when present) into
tiles, separate planes, big-endian and short strips; ffmpeg supplies 16-bit.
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

# how tiffcp may rearrange a file
REWRITES = [
    ["-c", "none"], ["-c", "lzw"], ["-c", "lzw:2"], ["-c", "zip"], ["-c", "zip:2"], ["-c", "packbits"],
    ["-t", "-w", "32", "-l", "16", "-c", "lzw"], ["-t", "-w", "64", "-l", "64", "-c", "zip:2"],
    ["-t", "-w", "16", "-l", "16", "-c", "none"], ["-p", "separate", "-c", "lzw:2"],
    ["-p", "separate", "-t", "-w", "32", "-l", "32", "-c", "zip"], ["-B", "-c", "lzw:2"], ["-B", "-c", "none"],
    ["-r", "1", "-c", "packbits"], ["-r", "7", "-c", "lzw"],
]


def picture(mode, size=(83, 61), seed=1):
    rng = random.Random(seed)
    w, h = size
    data = bytes((x // 3 * 7 + y * 2 + (rng.randrange(256) if x % 11 == 0 else 0)) % 256
                 for y in range(h) for x in range(w * 4))
    image = Image.frombytes("RGBA", size, data)
    if mode == "P":
        return image.convert("RGB").convert("P")
    if mode == "1":
        return image.convert("L").point(lambda v: 255 if v > 100 else 0).convert("1")
    return image.convert(mode)


def rgba(image):
    return image.convert("RGBA").tobytes()


@unittest.skipUnless(Image, "Pillow needed")
class Decoding(CodecTest):
    def check(self, path, want, what, size, tolerance=0):
        got = self.decode(path)
        self.assertEqual((got.width, got.height), size, what)
        self.assert_pixels(got.pixels, want, what, tolerance)

    def test_modes_and_compressions(self):
        for mode in ("1", "L", "LA", "P", "RGB", "RGBA", "CMYK"):
            image = picture(mode)
            for compression in (None, "packbits", "tiff_lzw", "tiff_adobe_deflate"):
                path = self.path("in.tif")
                image.save(path, compression=compression)
                self.check(path, rgba(image), f"{mode} {compression}", image.size,
                           tolerance=1 if mode == "CMYK" else 0)

    @unittest.skipUnless(shutil.which("tiffcp"), "tiffcp needed")
    def test_layouts(self):
        for mode in ("L", "P", "RGB", "RGBA", "1"):
            image = picture(mode, size=(131, 77))
            source = self.path("source.tif")
            image.save(source)
            for options in REWRITES:
                # planes and tiles of one-bit pictures are not something libtiff writes
                if mode == "1" and ("-t" in options or "lzw:2" in options or "zip:2" in options):
                    continue
                if mode in ("L", "P") and "separate" in options:
                    continue
                if mode == "P" and ("lzw:2" in options or "zip:2" in options):
                    continue
                path = self.path("in.tif")
                if os.path.exists(path):
                    os.unlink(path)
                result = run("tiffcp", *options, source, path)
                self.assertEqual(result.returncode, 0, result.stderr.decode())
                self.check(path, rgba(image), f"{mode} {options}", image.size)

    @unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg needed")
    def test_sixteen_bits(self):
        w, h = 40, 24
        rng = random.Random(2)
        for pix_fmt, channels in (("rgb48le", 3), ("gray16le", 1), ("rgba64le", 4)):
            values = [rng.randrange(65536) if x % 5 == 0 else (x * 700) % 65536 for x in range(w * h * channels)]
            raw = self.write("raw.bin", b"".join(v.to_bytes(2, "little") for v in values))
            for algo in ("raw", "lzw", "deflate"):
                path = self.path("in.tif")
                result = run("ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", pix_fmt,
                             "-s", f"{w}x{h}", "-i", raw, "-compression_algo", algo, path)
                self.assertEqual(result.returncode, 0, result.stderr.decode())
                want = bytearray()
                for i in range(w * h):
                    p = [v >> 8 for v in values[i * channels:(i + 1) * channels]]
                    want += bytes(p * 3 + [255] if channels == 1 else p + [255] if channels == 3 else p)
                got = self.decode(path)
                # a format with alpha may be stored premultiplied or not, as its tag says
                self.assert_pixels(got.pixels, bytes(want), f"{pix_fmt} {algo}", tolerance=1 if channels == 4 else 0)

    def test_jpeg_compressed(self):
        for mode in ("RGB", "L"):
            image = picture(mode, size=(147, 101))
            path = self.path("in.tif")
            image.save(path, compression="jpeg", quality=85)
            self.check(path, rgba(Image.open(path)), f"jpeg {mode}", image.size)
        if shutil.which("tiffcp"):
            source = self.path("source.tif")
            picture("RGB", size=(147, 101)).save(source)
            for options in (["-c", "jpeg", "-r", "32"], ["-c", "jpeg", "-t", "-w", "64", "-l", "32"], ["-c", "jpeg:r", "-r", "64"],
                            ["-c", "jpeg", "-r", "16"]):
                if os.path.exists(path):
                    os.unlink(path)
                result = run("tiffcp", *options, source, path)
                self.assertEqual(result.returncode, 0, result.stderr.decode())
                self.check(path, rgba(Image.open(path)), f"jpeg {options}", (147, 101))

    def test_pages(self):
        first, second = picture("RGB", seed=3), picture("RGB", seed=4)
        path = self.path("in.tif")
        first.save(path, save_all=True, append_images=[second], compression="tiff_lzw")
        got = self.decode(path)
        self.assertEqual(got.frames, 2)
        self.assert_pixels(got.pixels, rgba(first) + rgba(second), "two pages")
        # a page of another size (a thumbnail, say): only the first counts
        first.save(path, save_all=True, append_images=[second.resize((10, 10))])
        got = self.decode(path)
        self.assertEqual((got.frames, got.width), (1, first.width))
        # written as one picture, pages go one below the other
        first.save(path, save_all=True, append_images=[second])
        result = Image.open(self.convert(path, "out.png"))
        self.assertEqual(result.size, (first.width, first.height * 2))

    def test_rejections(self):
        image = picture("RGB")
        path = self.path("in.tif")
        image.save(path, compression="tiff_adobe_deflate")
        good = self.read(path)
        for name, data in (("cut short", good[:len(good) // 2]), ("no directory", good[:4] + b"\0\0\0\0"),
                           ("directory outside", good[:4] + b"\xff\xff\xff\x7f" + good[8:])):
            source = self.write("bad.tif", data)
            self.assertEqual(self.status("decode", source, self.path("bad.raw")), REJECTED, name)


@unittest.skipUnless(Image, "Pillow needed")
class Encoding(CodecTest):
    def test_round_trip(self):
        icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        for mode in ("L", "LA", "RGB", "RGBA"):
            image = picture(mode, size=(300, 140))
            source = self.path("source.tif")
            image.save(source)
            for how in (0, 1, 2, 3, 4, 75, 100):     # past 3 is Deflate
                target = self.convert(source, "out.tif", how)
                if shutil.which("tiffinfo"):
                    result = run("tiffinfo", "-D", target)
                    self.assertEqual(result.returncode, 0, result.stderr.decode())
                    self.assertNotIn(b"Warning", result.stderr, f"{mode} {how}")
                self.assert_opens(target)
                result = Image.open(target)
                self.assertEqual(rgba(result), rgba(image), f"{mode} {how}")
                self.assert_pixels(self.decode(target).pixels, rgba(image), f"{mode} {how}")
        image = picture("RGB")
        image.save(source, icc_profile=icc)
        self.assertEqual(Image.open(self.convert(source, "out.tif")).info.get("icc_profile"), icc)

    def test_pages_and_orientation(self):
        first, second = picture("RGB", seed=5), picture("RGB", seed=6)
        source = self.path("source.tif")
        first.save(source, save_all=True, append_images=[second], tiffinfo={274: 6})
        result = Image.open(self.convert(source, "out.tif", 3))
        self.assertEqual(result.n_frames, 2)
        self.assertEqual(rgba(result), rgba(first))
        result.seek(1)
        self.assertEqual(rgba(result), rgba(second))
        result = Image.open(self.convert(source, "out.png"))
        self.assertEqual(result.getexif().get(274), 6)


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
