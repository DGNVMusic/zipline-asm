#!/usr/bin/env python3
"""The GIF codec.

    python3 -I tests/media/test_gif.py build/mediatool

Pillow writes animations with local palettes, partial frames and each kind of
disposal; its composed frames are what the decoder has to produce.
"""
import io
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


def scene(i, size=(90, 70), see_through=False):
    image = Image.new("RGBA", size, (0, 0, 0, 0) if see_through else (30, 40, 50, 255))
    draw = ImageDraw.Draw(image)
    draw.ellipse((5 + i * 9, 10, 40 + i * 9, 50), fill=(200, 30 * i % 256, 40, 255))
    draw.rectangle((2, 40 + i * 3, 20, 60), fill=(10, 220, 10 * i % 256, 255))
    return image


def composed(path):
    """Every frame as Pillow shows it, and the delays."""
    image = Image.open(path)
    frames, delays = [], []
    for i in range(getattr(image, "n_frames", 1)):
        image.seek(i)
        frames.append(image.convert("RGBA").tobytes())
        delays.append(image.info.get("duration", 0))
    return image.size, frames, delays


def visible(pixels):
    """Pixels with the colour of see-through ones ignored."""
    out = bytearray(pixels)
    for i in range(0, len(out), 4):
        if out[i + 3] == 0:
            out[i:i + 3] = b"\0\0\0"
    return bytes(out)


def gif(width, height, frames, palette, background=0):
    """frames: (left, top, w, h, indices, disposal, transparent, interlace)."""
    bits = max(1, (len(palette) - 1).bit_length())
    table = bytes(v for c in palette for v in c) + bytes(3 * ((1 << bits) - len(palette)))
    out = b"GIF89a" + struct.pack("<HHBBB", width, height, 0x80 | bits - 1, background, 0) + table
    for left, top, w, h, indices, disposal, transparent, interlace in frames:
        out += b"\x21\xf9\x04" + bytes([disposal << 2 | (transparent is not None)]) + struct.pack("<H", 7)
        out += bytes([transparent or 0, 0])
        rows = [indices[y * w:(y + 1) * w] for y in range(h)]
        if interlace:
            rows = [rows[y] for start, step in ((0, 8), (4, 8), (2, 4), (1, 2)) for y in range(start, h, step)]
        # literals only, with a clear before the table can grow past the first width
        root = max(2, bits)
        clear, end = 1 << root, (1 << root) + 1
        codes = []
        for i, v in enumerate(b"".join(rows)):
            if i % (clear - 2) == 0:
                codes.append(clear)
            codes.append(v)
        codes.append(end)
        value = count = 0
        data = bytearray()
        for code in codes:
            value |= code << count
            count += root + 1
            while count >= 8:
                data.append(value & 255)
                value >>= 8
                count -= 8
        if count:
            data.append(value)
        out += b"\x2c" + struct.pack("<HHHHB", left, top, w, h, 0x40 if interlace else 0) + bytes([root])
        for i in range(0, len(data), 255):
            out += bytes([len(data[i:i + 255])]) + data[i:i + 255]
        out += b"\0"
    return out + b"\x3b"


class ByHand(CodecTest):
    PALETTE = [(1, 2, 3), (200, 0, 0), (0, 200, 0), (0, 0, 200)]

    def frames(self, data):
        picture = self.decode(self.write("in.gif", data))
        size = picture.width * picture.height * 4
        return picture, [picture.pixels[i * size:(i + 1) * size] for i in range(picture.frames)]

    def colours(self, frame):
        """The frame as palette indices, '.' where nothing is."""
        names = {bytes((*c, 255)): str(i) for i, c in enumerate(self.PALETTE)}
        return "".join(names.get(frame[i:i + 4], ".") for i in range(0, len(frame), 4))

    def test_disposal(self):
        for disposal, after in ((0, "11222111" + "1"), (1, "11222111" + "1"), (2, "11...111" + "1"),
                                (3, "11111111" + "1")):
            data = gif(9, 1, [(0, 0, 9, 1, bytes([1] * 9), 1, None, False),
                              (2, 0, 3, 1, bytes([2] * 3), disposal, None, False),
                              (8, 0, 1, 1, bytes([1]), 0, None, False)], self.PALETTE)
            picture, frames = self.frames(data)
            self.assertEqual(picture.delays, [70, 70, 70])
            self.assertEqual(self.colours(frames[0]), "111111111")
            self.assertEqual(self.colours(frames[1]), "112221111")
            self.assertEqual(self.colours(frames[2]), after, disposal)

    def test_interlace_and_transparency(self):
        w, h = 7, 19
        indices = bytes((x + y * 3) % 4 for y in range(h) for x in range(w))
        data = gif(w, h, [(0, 0, w, h, indices, 0, 2, True)], self.PALETTE)
        _, frames = self.frames(data)
        self.assertEqual(self.colours(frames[0]), "".join("." if i == 2 else str(i) for i in indices))

    def test_clipped_and_truncated(self):
        data = gif(4, 4, [(2, 2, 5, 5, bytes([3] * 25), 0, None, False)], self.PALETTE)
        _, frames = self.frames(data)
        self.assertEqual(self.colours(frames[0]), "..........33..33")
        # the file ends in the middle of the second image: what is there counts
        data = gif(9, 1, [(0, 0, 9, 1, bytes([1] * 9), 1, None, False),
                          (0, 0, 9, 1, bytes([2] * 9), 1, None, False)], self.PALETTE)
        picture, _ = self.frames(data[:-6])
        self.assertEqual(picture.frames, 2)

    def test_rejections(self):
        for data in (b"GIF89a" + bytes(7), b"GIF89a\1\0\1\0\0\0\0;", b"GIF89a\1\0\1\0\0\0\0\x2c" + bytes(3)):
            source = self.write("bad.gif", data)
            self.assertEqual(self.status("decode", source, self.path("bad.raw")), REJECTED, data)


@unittest.skipUnless(Image, "Pillow needed")
class Animations(CodecTest):
    def animation(self, name, see_through=False, **save):
        frames = [scene(i, see_through=see_through) for i in range(6)]
        path = self.path(name)
        frames[0].save(path, save_all=True, append_images=frames[1:], duration=[10, 20, 30, 40, 50, 60], **save)
        return path

    def check(self, path, what):
        size, frames, delays = composed(path)
        got = self.decode(path)
        self.assertEqual((got.width, got.height, got.frames), (*size, len(frames)), what)
        self.assertEqual(got.delays, delays, what)
        self.assert_pixels(visible(got.pixels), visible(b"".join(frames)), what)
        return size, frames, delays

    def test_decoding(self):
        for see_through in (False, True):
            for disposal in (1, 2):
                for optimize in (False, True):
                    what = f"{see_through} disposal {disposal} optimize {optimize}"
                    self.check(self.animation("in.gif", see_through, disposal=disposal, optimize=optimize,
                                              loop=0), what)

    def test_still_modes(self):
        rng = random.Random(1)
        noise = Image.frombytes("RGB", (257, 131), bytes(rng.randrange(256) for _ in range(257 * 131 * 3)))
        for image in (noise.convert("P"), noise.convert("L"), noise.convert("1")):
            path = self.path("in.gif")
            image.save(path)
            self.check(path, image.mode)

    def test_round_trip(self):
        for see_through in (False, True):
            source = self.animation("source.gif", see_through, disposal=2 if see_through else 1, loop=3)
            size, frames, delays = composed(source)
            target = self.convert(source, "out.gif")
            self.assert_opens(target)
            result = composed(target)
            self.assertEqual((result[0], result[2]), (size, delays))
            self.assertEqual([visible(f) for f in result[1]], [visible(f) for f in frames])
            self.assertEqual(Image.open(target).info.get("loop"), 3)
            self.assert_pixels(visible(self.decode(target).pixels), visible(b"".join(frames)), "ours, again")

    def test_from_full_colour(self):
        image = Image.new("RGBA", (200, 150))
        image.putdata([(x, y, (x * y) % 256, 255) for y in range(150) for x in range(200)])
        source = self.path("source.png")
        image.save(source)
        target = self.convert(source, "out.gif")
        self.assert_opens(target)
        got = Image.open(target).convert("RGBA")
        total = sum(abs(a - b) for a, b in zip(got.tobytes(), image.tobytes()))
        self.assertLess(total / (200 * 150 * 3), 12)

    def test_frames_stack_for_still_formats(self):
        source = self.animation("source.gif")
        size, frames, _ = composed(source)
        result = Image.open(self.convert(source, "out.png"))
        self.assertEqual(result.size, (size[0], size[1] * 6))
        self.assertEqual(result.convert("RGBA").tobytes(), b"".join(frames))


if __name__ == "__main__":
    common.TOOL = os.path.abspath(sys.argv.pop(1))
    unittest.main()
