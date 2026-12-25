#!/usr/bin/env python3
"""Damaged and random input for every image parser and decoder.

    python3 -I tests/media/fuzz.py build/mediatool [rounds] [seed]

A job may succeed or refuse its input; it may not crash or run out of time.
Offending inputs are kept and named in the output. Seeds are made with Pillow
and whatever encoders are present.
"""
import concurrent.futures
import io
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_png
from PIL import Image


def picture(mode="RGB", size=(48, 32)):
    w, h = size
    rng = random.Random(7)
    data = bytes((x * 5 + y * 3 + rng.randrange(20)) % 256 for y in range(h) for x in range(w * 4))
    return Image.frombytes("RGBA", size, data).convert(mode)


def saved(image, kind, **kwargs):
    out = io.BytesIO()
    image.save(out, kind, **kwargs)
    return out.getvalue()


def encoded(temp, image, name, *command):
    """Run an external encoder over a PNG of the image; {} are in and out."""
    if not shutil.which(command[0]):
        return None
    source, target = os.path.join(temp, "seed.ppm" if command[0] == "cjpeg" else "seed.png"), os.path.join(temp, name)
    if os.path.exists(target):
        os.unlink(target)
    image.save(source)
    done = subprocess.run([a.replace("{in}", source).replace("{out}", target) for a in command], capture_output=True)
    if not os.path.exists(target):
        sys.exit(f"fuzz: no seed from {command}: {done.stderr[-300:]}")
    with open(target, "rb") as f:
        return f.read()


def seeds(temp):
    out = []
    add = lambda name, data: data and out.append((name, data))
    for mode in ("RGB", "RGBA", "L", "P"):
        add("png", saved(picture(mode), "PNG"))
    for color, depth, interlace in ((0, 1, 1), (2, 16, 0), (3, 4, 1), (4, 8, 1), (6, 16, 1)):
        palette = [(i, i * 2, i * 3) for i in range(16)] if color == 3 else None
        add("png", test_png.make_png(19, 13, color, depth, lambda x, y: tuple(
            (x * 7 + y + c) % (16 if color == 3 else 1 << depth) for c in range(test_png.CHANNELS[color])),
            palette=palette, interlace=interlace))
    for options in (["-arithmetic"], ["-arithmetic", "-progressive"], ["-progressive", "-restart", "2B"],
                    ["-sample", "4x1", "-optimize"], ["-grayscale"]):
        add("jpg", encoded(temp, picture(), "c.jpg", "cjpeg", *options, "-outfile", "{out}", "{in}"))
    add("jpg", saved(picture().convert("CMYK"), "JPEG"))
    add("tif", saved(picture(), "TIFF", compression="jpeg"))
    exif = Image.Exif()
    exif[0x0112] = 6
    add("jpg", saved(picture(), "JPEG", quality=80, exif=exif))
    add("jpg", saved(picture(), "JPEG", quality=80, progressive=True))
    add("jpg", saved(picture("L"), "JPEG", restart_marker_blocks=2))
    add("webp", saved(picture("RGBA"), "WEBP", quality=70, exif=exif))
    add("webp", saved(picture("RGBA"), "WEBP", lossless=True))
    add("webp", saved(picture(), "WEBP", save_all=True, append_images=[picture("RGB").rotate(90)], duration=40))
    add("webp", saved(picture("RGBA", (130, 90)), "WEBP", save_all=True, lossless=True,
                      append_images=[picture("RGBA", (130, 90)).rotate(45)], duration=10))
    # few colours (indexed), and every VP8L transform at full effort
    add("webp", saved(picture("RGB").quantize(5).convert("RGB"), "WEBP", lossless=True))
    add("webp", saved(picture("RGB", (200, 160)), "WEBP", lossless=True, quality=100, method=6))
    add("webp", saved(picture("RGB", (90, 90)), "WEBP", quality=30, method=6))
    add("gif", saved(picture("P"), "GIF"))
    add("gif", saved(picture("P"), "GIF", save_all=True, append_images=[picture("P").rotate(180)], duration=20))
    for compression in (None, "packbits", "tiff_lzw", "tiff_adobe_deflate"):
        add("tif", saved(picture(), "TIFF", compression=compression))
    add("tif", saved(picture("RGBA"), "TIFF", compression="tiff_lzw"))
    add("jxl", encoded(temp, picture(), "a.jxl", "cjxl", "{in}", "{out}", "-q", "80"))
    add("jxl", encoded(temp, picture("RGBA"), "b.jxl", "cjxl", "{in}", "{out}", "-q", "100"))
    add("avif", encoded(temp, picture(), "a.avif", "avifenc", "--min", "20", "--max", "40", "{in}", "{out}"))
    add("avif", encoded(temp, picture("RGBA"), "b.avif", "avifenc", "--min", "20", "--max", "40", "{in}", "{out}"))
    add("avif", encoded(temp, picture("RGB", (128, 64)), "c.avif", "avifenc", "--grid", "2x1", "{in}", "{out}"))
    # the decoder's other paths: depths, subsamplings, lossless, turns, the
    # screen tools and film grain
    for options in (["-d", "10", "-y", "420", "-p"], ["-d", "12", "-y", "422"], ["-y", "400"], ["-l"],
                    ["--irot", "1", "--imir", "0", "--crop", "2,2,40,28", "-y", "444"],
                    ["-a", "tune-content=screen", "-a", "enable-intrabc=1"], ["-a", "enable-qm=1", "-a", "aq-mode=1"],
                    ["--tilecolslog2", "1", "--tilerowslog2", "1"], ["-a", "denoise-noise-level=40"]):
        mode = "RGBA" if "-p" in options else "RGB"
        size = (200, 140) if "--tilecolslog2" in options else (96, 64)
        add("avif", encoded(temp, picture(mode, size), "d.avif", "avifenc", "-s", "8", *options, "{in}", "{out}"))
    # a slow encode reaches for loop restoration; SVT can also shrink the width
    add("avif", encoded(temp, picture("RGB", (160, 96)), "e.avif", "avifenc", "-s", "2", "--min", "30",
                        "--max", "50", "{in}", "{out}"))
    if shutil.which("ffmpeg") and b"libsvtav1" in subprocess.run(["ffmpeg", "-encoders"], capture_output=True).stdout:
        add("avif", encoded(temp, picture("RGB", (160, 96)), "f.avif", "ffmpeg", "-v", "error", "-i", "{in}",
                            "-pix_fmt", "yuv420p", "-c:v", "libsvtav1", "-crf", "35", "-svtav1-params",
                            "superres-mode=1:superres-kf-denom=12:superres-denom=12:enable-overlays=0",
                            "-f", "avif", "{out}"))
    return out


def mangle(data, rng):
    data = bytearray(data)
    for _ in range(rng.choice((1, 1, 2, 4, 16, 64))):
        if not data:
            break
        at = rng.randrange(len(data))
        how = rng.randrange(8)
        if how == 0:
            data[at] ^= 1 << rng.randrange(8)
        elif how == 1:
            data[at] = rng.choice((0, 1, 0x7F, 0x80, 0xFF, rng.randrange(256)))
        elif how == 2:
            data[at:at + 4] = rng.choice((b"\xff\xff\xff\xff", b"\0\0\0\0", b"\x7f\xff\xff\xff", b"\0\0\0\1",
                                          struct.pack("<I", rng.randrange(1 << 20))))
        elif how == 3:
            data[at:at + 2] = struct.pack(rng.choice("<>") + "H", rng.choice((0, 1, 255, 256, 0x7FFF, 0xFFFF)))
        elif how == 4:
            del data[at:at + rng.randrange(1, 64)]
        elif how == 5:
            data[at:at] = data[rng.randrange(len(data)):][:rng.randrange(1, 64)]
        elif how == 6:
            data[at:] = b"" if rng.random() < 0.5 else bytes(rng.randrange(256) for _ in range(len(data) - at))
        else:
            data[at:at + 8] = bytes(rng.randrange(256) for _ in range(8))
    return bytes(data)


def png_chunks(data):
    at, out = 8, []
    while at + 12 <= len(data):
        n = struct.unpack_from(">I", data, at)[0]
        out.append([data[at + 4:at + 8], data[at + 8:at + 8 + n]])
        at += 12 + n
    return out


def mangle_png(data, rng):
    """Damage inside a chunk, or inside the pixel stream, with the checksums
    put right so the damage is reached."""
    chunks = png_chunks(data)
    which = rng.randrange(len(chunks))
    if chunks[which][0] == b"IDAT" and rng.random() < 0.6:
        try:
            chunks[which][1] = zlib.compress(mangle(zlib.decompress(chunks[which][1]), rng))
        except zlib.error:
            chunks[which][1] = mangle(chunks[which][1], rng)
    else:
        chunks[which][1] = mangle(chunks[which][1], rng)
    return data[:8] + b"".join(test_png.chunk(kind, body) for kind, body in chunks)


def one(tool, temp, index, kind, data, seed):
    rng = random.Random(seed)
    if rng.random() < 0.02:
        data = data[:rng.randrange(16)] + bytes(rng.randrange(256) for _ in range(rng.randrange(2000)))
    elif kind == "png" and rng.random() < 0.7:
        data = mangle_png(data, rng)
    else:
        data = mangle(data, rng)
    source = os.path.join(temp, f"{index}.{kind}")
    with open(source, "wb") as f:
        f.write(data)
    target = source + ".out"
    jobs = [("strip", source, target), ("decode", source, target),
            ("convert", source, target, str(rng.randrange(1, 8)), str(rng.randrange(0, 101)))]
    bad = []
    for job in jobs:
        status = subprocess.run([tool, *job], capture_output=True, timeout=200).returncode
        if status not in (0, 1):
            bad.append((job[0], status, job[3:]))
    if os.path.exists(target):
        os.unlink(target)
    if not bad:
        os.unlink(source)
    return source, bad


def main():
    tool = os.path.abspath(sys.argv[1])
    rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    temp = tempfile.mkdtemp(prefix="fuzz-")
    inputs = seeds(temp)
    failures = []
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        work = [pool.submit(one, tool, temp, i, *inputs[i % len(inputs)], seed * 1000003 + i) for i in range(rounds)]
        for done in concurrent.futures.as_completed(work):
            source, bad = done.result()
            if bad:
                failures.append((source, bad))
    for source, bad in failures[:20]:
        print(f"{source}: {bad}")
    print(f"fuzz: {rounds} inputs from {len(inputs)} seeds, {len(failures)} crashed")
    if failures:
        sys.exit(1)
    shutil.rmtree(temp, ignore_errors=True)


if __name__ == "__main__":
    main()
