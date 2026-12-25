"""What the codec tests share: running mediatool and judging the results."""
import os
import shutil
import struct
import subprocess
import tempfile
import unittest

TOOL = None  # the path of build/mediatool, set by each test's main

FORMATS = {"jpg": 1, "png": 2, "webp": 3, "gif": 4, "tif": 5, "jxl": 6, "avif": 7}
OK, REJECTED, CRASHED = 0, 1, 2


def run(*command):
    return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180)


class Picture:
    def __init__(self, raw):
        self.width, self.height, self.frames, flags = struct.unpack_from("<4I", raw)
        self.alpha, self.gray = bool(flags & 1), bool(flags & 2)
        size = self.width * self.height * 4 * self.frames
        self.pixels = raw[16:16 + size]
        self.delays = list(struct.unpack_from(f"<{self.frames}I", raw, 16 + size))


class CodecTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.mkdtemp(prefix="codec-")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.temp, ignore_errors=True)

    def path(self, name):
        return os.path.join(self.temp, name)

    def write(self, name, data):
        with open(self.path(name), "wb") as f:
            f.write(data)
        return self.path(name)

    def read(self, path):
        with open(path, "rb") as f:
            return f.read()

    def status(self, *args):
        return run(TOOL, *args).returncode

    def decode(self, source):
        target = self.path("decoded.raw")
        self.assertEqual(self.status("decode", source, target), OK, f"mediatool could not decode {source}")
        return Picture(self.read(target))

    def convert(self, source, name, quality=0):
        target = self.path(name)
        kind = name.rsplit(".", 1)[1]
        self.assertEqual(self.status("convert", source, target, str(FORMATS[kind]), str(quality)), OK,
                         f"mediatool could not turn {source} into {kind}")
        return target

    def assert_pixels(self, got, want, what, tolerance=0):
        self.assertEqual(len(got), len(want), f"{what}: size")
        if got == want:
            return
        worst, total, at = 0, 0, 0
        for i, (a, b) in enumerate(zip(got, want)):
            d = abs(a - b)
            total += d
            if d > worst:
                worst, at = d, i
        if tolerance:
            self.assertLessEqual(total / len(got), tolerance, f"{what}: mean difference (worst {worst} at {at})")
        else:
            self.fail(f"{what}: pixel {at // 4} channel {at % 4} is {got[at]}, not {want[at]}")

    def assert_opens(self, path):
        """ffprobe reads it and ffmpeg decodes it without a complaint."""
        if not shutil.which("ffmpeg"):
            return
        result = run("ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height", "-of", "csv=p=0", path)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(result.stderr, b"", path)
        result = run("ffmpeg", "-v", "error", "-xerror", "-i", path, "-f", "null", "-")
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(result.stderr, b"", path)
