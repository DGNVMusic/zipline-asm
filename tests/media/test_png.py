#!/usr/bin/env python3
"""The PNG codec and the DEFLATE under it.

    python3 -I tests/media/test_png.py build/mediatool

Files are written here chunk by chunk, so the pixels they hold are known;
Pillow and ffmpeg (when present) judge what the encoder writes.
"""
import io
import os
import random
import struct
import sys
import unittest
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import codec_common as common
from codec_common import CodecTest, OK, REJECTED

try:
    from PIL import Image, ImageCms
except ImportError:
    Image = None

CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
ADAM7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else b if pb <= pc else c


def pack(samples, depth):
    if depth == 8:
        return bytes(samples)
    if depth == 16:
        return b"".join(struct.pack(">H", s) for s in samples)
    out, value, bits = bytearray(), 0, 0
    for s in samples:
        value = value << depth | s
        bits += depth
        if bits == 8:
            out.append(value)
            value, bits = 0, 0
    if bits:
        out.append(value << (8 - bits))
    return bytes(out)


def filtered(rows, bpp, choose):
    out, prior = bytearray(), bytes(len(rows[0]))
    for y, row in enumerate(rows):
        kind = choose(y)
        out.append(kind)
        for i, x in enumerate(row):
            a = row[i - bpp] if i >= bpp else 0
            b = prior[i]
            c = prior[i - bpp] if i >= bpp else 0
            out.append((x - [0, a, b, (a + b) // 2, paeth(a, b, c)][kind]) & 255)
        prior = row
    return bytes(out)


def make_png(width, height, color, depth, pixel, palette=None, trns=None, interlace=0, level=6, strategy=None,
             choose=lambda y: y % 5, extra=(), split=1):
    """pixel(x, y) gives the samples of a pixel."""
    channels = CHANNELS[color]
    bpp = max(1, channels * depth // 8)
    data = bytearray()
    for x0, y0, dx, dy in (ADAM7 if interlace else [(0, 0, 1, 1)]):
        xs, ys = range(x0, width, dx), range(y0, height, dy)
        if not xs or not ys:
            continue
        rows = [pack([s for x in xs for s in pixel(x, y)], depth) for y in ys]
        data += filtered(rows, bpp, choose)
    if strategy is None:
        compressed = zlib.compress(bytes(data), level)
    else:
        c = zlib.compressobj(level, zlib.DEFLATED, 15, 8, strategy)
        compressed = c.compress(bytes(data)) + c.flush()
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, depth, color, 0, 0, interlace))
    for kind, body in extra:
        out += chunk(kind, body)
    if palette:
        out += chunk(b"PLTE", bytes(v for rgb in palette for v in rgb))
    if trns is not None:
        out += chunk(b"tRNS", trns)
    step = max(1, len(compressed) // split + 1)
    for i in range(0, len(compressed), step):
        out += chunk(b"IDAT", compressed[i:i + step])
    return out + chunk(b"IEND", b"")


def expected(width, height, color, depth, pixel, palette=None, trns=None):
    top = (1 << depth) - 1

    def eight(v):
        return v >> 8 if depth == 16 else v * 255 // top

    out = bytearray()
    for y in range(height):
        for x in range(width):
            s = pixel(x, y)
            if color == 3:
                i = s[0]
                rgba = [*palette[i], trns[i] if trns is not None and i < len(trns) else 255]
            else:
                alpha = 255
                if color in (0, 2) and trns is not None:
                    key = [struct.unpack_from(">H", trns, 2 * i)[0] for i in range(len(s))]
                    if list(s) == key:
                        alpha = 0
                if color == 0:
                    rgba = [eight(s[0])] * 3 + [alpha]
                elif color == 2:
                    rgba = [eight(v) for v in s] + [alpha]
                elif color == 4:
                    rgba = [eight(s[0])] * 3 + [eight(s[1])]
                else:
                    rgba = [eight(v) for v in s]
            out += bytes(rgba)
    return bytes(out)


def variety():
    """Every colour type at every depth it allows, plain and interlaced."""
    rng = random.Random(1)
    for color, depths in ((0, (1, 2, 4, 8, 16)), (2, (8, 16)), (3, (1, 2, 4, 8)), (4, (8, 16)), (6, (8, 16))):
        for depth in depths:
            for interlace in (0, 1):
                for width, height in ((33, 19), (1, 1), (3, 5)):
                    top = (1 << depth) - 1
                    palette = None
                    if color == 3:
                        palette = [(rng.randrange(256), rng.randrange(256), rng.randrange(256))
                                   for _ in range(min(1 << depth, 200))]
                        top = len(palette) - 1
                    values = [[tuple(rng.randint(0, top) for _ in range(CHANNELS[color])) for _ in range(width)]
                              for _ in range(height)]
                    yield color, depth, interlace, width, height, palette, (lambda x, y, v=values: v[y][x])


class Decoding(CodecTest):
    def check(self, color, depth, pixel, width, height, palette=None, trns=None, **kwargs):
        data = make_png(width, height, color, depth, pixel, palette=palette, trns=trns, **kwargs)
        picture = self.decode(self.write("in.png", data))
        what = f"type {color} depth {depth} {width}x{height} {kwargs}"
        self.assertEqual((picture.width, picture.height, picture.frames), (width, height, 1), what)
        want = expected(width, height, color, depth, pixel, palette, trns)
        self.assert_pixels(picture.pixels, want, what)
        self.assertEqual(picture.alpha, any(a != 255 for a in want[3::4]), what)
        self.assertEqual(picture.gray, want[0::4] == want[1::4] == want[2::4], what)

    def test_types_depths_interlace(self):
        for color, depth, interlace, width, height, palette, pixel in variety():
            self.check(color, depth, pixel, width, height, palette=palette, interlace=interlace)

    def test_each_filter(self):
        rng = random.Random(2)
        values = [[(rng.randrange(256), x % 256, (x + y) % 256, 255 - x) for x in range(40)] for y in range(12)]
        for kind in range(5):
            self.check(6, 8, lambda x, y: values[y][x], 40, 12, choose=lambda y, kind=kind: kind)

    def test_transparent_colour(self):
        self.check(0, 8, lambda x, y: ((x + y) % 4,), 8, 8, trns=struct.pack(">H", 2))
        self.check(0, 16, lambda x, y: (x * 500,), 8, 8, trns=struct.pack(">H", 1500))
        self.check(0, 2, lambda x, y: (x % 4,), 9, 3, trns=struct.pack(">H", 1))
        self.check(2, 8, lambda x, y: (x % 3, y % 3, 7), 8, 8, trns=struct.pack(">HHH", 1, 2, 7))
        self.check(2, 16, lambda x, y: (x, y, 7), 8, 8, trns=struct.pack(">HHH", 1, 2, 7))
        self.check(3, 4, lambda x, y: ((x + y) % 4,), 8, 8, palette=[(1, 2, 3), (4, 5, 6), (7, 8, 9), (9, 9, 9)],
                   trns=bytes([0, 128]))

    def test_streams(self):
        rng = random.Random(3)
        noise = bytes(rng.randrange(256) for _ in range(300 * 200))
        repeat = bytes((x // 50) % 3 for x in range(300 * 200))
        for data in (noise, repeat):
            pixel = lambda x, y, d=data: (d[y * 300 + x],)
            for kwargs in ({"level": 0}, {"level": 1}, {"level": 9}, {"strategy": zlib.Z_FIXED},
                           {"strategy": zlib.Z_HUFFMAN_ONLY}, {"strategy": zlib.Z_RLE}, {"split": 97}):
                self.check(0, 8, pixel, 300, 200, choose=lambda y: 0, **kwargs)

    def test_rejections(self):
        good = make_png(20, 20, 2, 8, lambda x, y: (x, y, 0))
        data_at = good.index(b"IDAT") + 4
        cases = {
            "cut short": good[:len(good) // 2],
            "no end": good[:-12],
            "bad checksum": good[:data_at + 5] + bytes([good[data_at + 5] ^ 1]) + good[data_at + 6:],
            "too large": make_png(1, 1, 0, 8, lambda x, y: (0,)).replace(
                chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0)),
                chunk(b"IHDR", struct.pack(">IIBBBBB", 60000, 60000, 8, 0, 0, 0, 0))),
            "bad depth": make_png(1, 1, 0, 8, lambda x, y: (0,)).replace(
                chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0)),
                chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 7, 0, 0, 0, 0))),
            "index past the palette": make_png(2, 2, 3, 8, lambda x, y: (5,), palette=[(0, 0, 0)]),
        }
        for name, data in cases.items():
            source = self.write("bad.png", data)
            self.assertEqual(self.status("decode", source, self.path("bad.raw")), REJECTED, name)

    def test_damaged_ancillary_chunk(self):
        data = make_png(4, 4, 0, 8, lambda x, y: (x,), extra=[(b"tEXt", b"a\0b")])
        at = data.index(b"tEXt") + 4
        data = data[:at] + b"z" + data[at + 1:]
        self.assertEqual(self.decode(self.write("in.png", data)).width, 4)


@unittest.skipUnless(Image, "Pillow needed")
class Encoding(CodecTest):
    def through(self, image, quality=0, name="out.png", **save):
        source = self.path("source.png")
        image.save(source, **save)
        target = self.convert(source, name, quality)
        self.assert_opens(target)
        result = Image.open(target)
        result.load()
        return result, target

    def test_lossless_each_type(self):
        rng = random.Random(4)
        w, h = 75, 53
        base = bytes(rng.randrange(256) if (x // 3) % 5 == 0 else (x * 2) % 256 for x in range(w * h * 4))
        rgba = Image.frombytes("RGBA", (w, h), base)
        for mode, kept in (("RGBA", "RGBA"), ("RGB", "RGB"), ("L", "L"), ("LA", "LA"), ("P", "RGB")):
            image = rgba.convert("RGB").convert("P") if mode == "P" else rgba.convert(mode)
            result, _ = self.through(image)
            self.assertEqual(result.mode, kept, mode)
            self.assertEqual(result.convert("RGBA").tobytes(), image.convert("RGBA").tobytes(), mode)

    def test_large_and_repetitive(self):
        rng = random.Random(5)
        noise = Image.frombytes("RGB", (400, 400), bytes(rng.randrange(256) for _ in range(400 * 400 * 3)))
        flat = Image.new("RGB", (2000, 1500), (7, 8, 9))
        stripes = Image.frombytes("L", (1000, 700), bytes((x // 7) % 11 for x in range(700000)))
        for image in (noise, flat, stripes):
            result, target = self.through(image)
            self.assertEqual(result.tobytes(), image.tobytes())
            reference = io.BytesIO()
            image.save(reference, "PNG")
            self.assertLess(os.path.getsize(target), len(reference.getvalue()) * 1.15 + 100)

    def test_palette_exact(self):
        image = Image.new("RGBA", (60, 40))
        image.putdata([((x // 10) * 40, (y // 10) * 60, 128, 0 if x < 10 else 255) for y in range(40)
                       for x in range(60)])
        result, _ = self.through(image, quality=80)
        self.assertEqual(result.mode, "P")
        want = bytes(0 if image.getpixel((x, y))[3] == 0 else image.getpixel((x, y))[i]
                     for y in range(40) for x in range(60) for i in range(4))
        self.assertEqual(result.convert("RGBA").tobytes(), want)

    def test_palette_reduced(self):
        image = Image.new("RGBA", (256, 192))
        image.putdata([(x, y, (x + y) // 2, 0 if (x // 32 + y // 32) % 4 == 0 else 255) for y in range(192)
                       for x in range(256)])
        for quality, limit in ((100, 6), (60, 8), (1, 30)):
            result, _ = self.through(image, quality=quality)
            self.assertEqual(result.mode, "P", quality)
            self.assertLessEqual(len(result.getcolors(100000)), 256)
            got = result.convert("RGBA")
            total = count = 0
            for a, b in zip(got.getdata(), image.getdata()):
                self.assertEqual(a[3] == 0, b[3] == 0, "transparency moved")
                if b[3]:
                    total += sum(abs(p - q) for p, q in zip(a[:3], b[:3]))
                    count += 3
            self.assertLess(total / count, limit, quality)

    def test_profile_and_exif_kept(self):
        icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        exif = Image.Exif()
        exif[0x0112] = 6
        result, _ = self.through(Image.new("RGB", (8, 8), (1, 2, 3)), icc_profile=icc, exif=exif)
        self.assertEqual(result.info.get("icc_profile"), icc)
        self.assertEqual(result.getexif().get(0x0112), 6)
        # a colour profile cannot go with a gray picture written as gray
        result, _ = self.through(Image.new("L", (8, 8), 9), icc_profile=icc)
        self.assertEqual((result.mode, result.info.get("icc_profile")), ("RGB", icc))


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
