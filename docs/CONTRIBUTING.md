# Contributing to zipline-asm

How the madness is organised, the rules the code follows, and how to check you have not broken it.
Build and run instructions are in the [README](../README.md); the design and its phases are in
[PLAN.md](../PLAN.md). Where the plan and the code disagree (the plan says "futex locks"; the code has
spinlocks), the code is right.

## Directory map

| Path | What is there |
| --- | --- |
| `include/` | `macros.inc` (included everywhere), system call numbers, structs, per-subsystem constants |
| `src/start.asm` | `_start`: environment, settings, migrations, then `ctl` or the server |
| `src/core/` | Strings, text parsing, JSON, CBOR, arena, time, logging, environment, settings from the environment |
| `src/db/` | PostgreSQL protocol, SCRAM, migrations, database environment |
| `src/crypto/` | Hashes, HMAC, HKDF, AES-GCM, ChaCha20-Poly1305, argon2id, X25519, P-256, Ed25519, ECDSA, RSA, X.509, SigV4, base32 |
| `src/net/` | HTTP parser, multipart, responses, connection loop, ZIP, DNS, TLS 1.3 client, HTTP client |
| `src/app/` | Master and workers, routes, API handlers, accounts, uploads, file serving, short URLs, tasks, S3, OAuth, webhooks, `ctl`, settings |
| `src/web/` | Dashboard and file pages, templates, static scripts and styles, translations, themes, highlighting, Markdown, LaTeX, sanitizer, QR codes |
| `src/media/` | Metadata removal, image codecs, the sandbox they run in, running `ffmpeg` |
| `assets/` | Upstream's migrations, word and type lists, translations, themes, icons and the OpenAPI file, embedded with `incbin` |
| `scripts/` | Generators: `openapi.py` (OpenAPI file from upstream), `av1_tables.py` (AV1 constant tables) |
| `tests/` | `unit/` (assembly), `tool/` (test front ends), `integration/`, `database/`, `differential/`, `media/`, `browser/`, `data/`, `check_purity.sh` |

## Building

`make` assembles every `src/*.asm` and `src/*/*.asm` with `-w+all -w+error` and links one static binary.
A new file in one of those directories is picked up by itself.

- Use NASM 2.16.01 or another 2.x. See [Newer NASM](../README.md#newer-nasm) for 2.16.03; 3.x fails.
- A change to any `.inc` file rebuilds everything.
- `incbin` is invisible to Make: a new embedded asset needs a dependency line in the `Makefile`
  (see the ones for `i18n.o`, `template.o` and `static.o`).
- Debug information is DWARF (`-g -F dwarf`), so `gdb build/zipline` works. The workers are forked:
  run with `ZIPLINE_WORKERS=1` and `set follow-fork-mode child`.

Two rules are enforced by `make purity`: every binary is static with no undefined symbols and no
writable-and-executable segment, and the numbers in `include/syscalls.inc` match the kernel's headers.
No libc, no libraries.

## Calling convention

System V, as stated at the top of `include/macros.inc`:

| | Registers |
| --- | --- |
| Arguments | `rdi`, `rsi`, `rdx`, `rcx`, `r8`, `r9` |
| Result | `rax`, and `rdx` for a second value |
| Callee-saved | `rbx`, `rbp`, `r12` to `r15` |
| Scratch | everything else |
| System call arguments | `rdi`, `rsi`, `rdx`, `r10`, `r8`, `r9`; the kernel clobbers `rax`, `rcx`, `r11` |

- Strings are `(pointer, length)` pairs. NUL-terminate only what goes to the kernel.
- The direction flag is always clear.
- `_start` aligns `rsp`, and the code generally keeps it 16-byte aligned at calls (`sub rsp, 8` after
  an even number of pushes). Do not count on more: a routine that needs aligned vector moves on the
  stack aligns it itself (`and rsp, -32` in `src/crypto/argon2.asm`).
- `default rel` is set: addresses are RIP-relative.
- Export with `FUNC name`; define constant strings with `LSTR name, "text"`, which also defines
  `name_len`; make system calls with `SYSCALL SYS_name`.
- **Local helpers often have private contracts** ("`r15` = entry, `rbx` = text"), and a few return a
  flag in CF or ZF. The comment above each routine is its signature: read it, and write one for yours.

## Errors

Functions that can fail in the kernel's way return a negative `errno` in `rax`:

```nasm
    call arena_alloc
    test rax, rax
    js .failed
```

A raw system call result is checked the same way. `mmap` is the exception: compare with
`cmp rax, -4095` / `jae`, since a pointer is not a negative number.

Not everything is `-errno`, so check the comment: predicates return 1 or 0, lookups return 0 or a
pointer, some return `-1`, and `db_url_parse` returns a pointer to its error message. Most failures are
logged where they are understood, with `log_begin`, `log_msg`, `log_kv` and `log_end`, and passed up
as "already logged". `log_msg` is for trusted text only; anything from outside goes through `log_kv`,
which escapes it.

## Memory and arenas

There is no `malloc` and no `free`. `src/core/arena.asm` has three functions:

| Function | Does |
| --- | --- |
| `arena_init(arena, size)` | Maps `size`, rounded up to pages, with a `PROT_NONE` page on each side |
| `arena_alloc(arena, size)` | Returns a 16-byte aligned pointer, or `-ENOMEM` |
| `arena_reset(arena)` | Forgets every allocation |

The rules:

1. **Memory is not zeroed.** It is only zero the first time it is touched. After a reset it holds
   whatever was there before.
2. **Nothing allocated in a request outlives it.** The worker's arena (32 MiB of address space) is reset
   before the next request. Settings, translations and themes have arenas of their own.
3. In request code use `ralloc(size)` (`src/app/http.asm`). It does not return failure: a full arena
   executes `ud2`, which ends that worker, and the master starts another. `sb_new(capacity)` gives a
   string builder the same way.
4. A string builder (`SB`) never writes past its capacity: an append that does not fit is dropped whole
   and sets `.overflow`. Check it where a cut-off result would matter.
5. Know the bound of what you allocate, especially for anything sized by input.

Image jobs are different: they run in a forked child and allocate with `m_alloc` (zeroed, aligned to
64), which the parent never sees. Under seccomp's strict mode that child can only `read`, `write` and
`exit`: **no `mmap`, no logging, no opening files** inside a job.

## Processes and shared state

The master forks the workers and one task process. State in `.data` or `.bss` is private to a process
after the fork. Anything workers must agree on needs a `MAP_SHARED | MAP_ANONYMOUS` mapping made before
the fork (see `shared_init`, `ratelimit_init`, `partial_init`, called from `src/start.asm`), and a lock
if more than a single atomic instruction touches it. The locks are spinlocks (`xchg`, `pause`): keep
what they protect short, and never block while holding one.

## Database

SQL is declared with the `SQL` macro and run with `DBCALL`, parameters set with `DBP`. **Pass values as
parameters.** Never build a statement out of anything a user sent.

Migrations are upstream's files, unchanged, under `assets/drizzle/`, recorded with the same hashes so
that upstream and this server can share a database. Do not invent one.

## Tests

```sh
make test
```

`make test` stops at the first failing target. `make -k test` runs the others anyway.

### What to install

On Ubuntu 24.04, for everything except the differential and browser tests:

```sh
sudo apt-get install -y git make nasm binutils curl python3 python3-pil python3-cryptography \
    docker.io ffmpeg libimage-exiftool-perl webp libjxl-tools libavif-bin libjpeg-turbo-progs libtiff-tools
docker pull postgres:16
docker pull versity/versitygw:v1.12.0
```

(If you already have Docker from elsewhere, leave `docker.io` out.) Your user needs to be able to run
`docker`.

**One known failure** with libjxl 0.7.0, Ubuntu 24.04's: `test_jxl` in `tests/media/test_strip.py`
fails with `the GPS flag`. The metadata is removed; that `cjxl` compresses the EXIF, which is then
dropped unread, so the job does not report that it held GPS data.

### One target at a time

| Target | What it checks | Needs |
| --- | --- | --- |
| `make unit` | Assembly tests of core, crypto, HTTP, database URL, TLS, web code | nothing beyond the build tools |
| `make purity` | Static, libc-free binaries; system call numbers | binutils, kernel headers |
| `make integration` | The real binary over HTTP; outgoing TLS, DNS and HTTP against local servers | Python 3, `cryptography` |
| `make media` | Codecs and metadata removal against reference tools | Pillow; `exiftool`, `ffmpeg`, libwebp, libjxl, libavif, libjpeg and libtiff tools. A missing tool skips its tests |
| `make fuzz` | Damaged input to every parser and decoder | Pillow |
| `make database` | Migrations, every route and page, S3, media uploads against a real PostgreSQL | Docker with `postgres:16`; S3 tests also `versity/versitygw:v1.12.0` |
| `make differential` | Answers compared with upstream and Node | see below |
| `make browser` | The dashboard in Chromium | see below |

A skipped suite prints `SKIPPED` and counts as success. **Read the output:** a green run without Docker
has not tested the database at all.

`ZIPLINE_TEST_POSTGRES` and `ZIPLINE_TEST_S3` name other images.

### Differential tests

These send the same input to this code and to the original, and compare. They need:

- `node` (tested with Node 24),
- an upstream Zipline checkout **with its dependencies installed**, by default `../zipline`,
- Docker with `postgres:16`, and Python's `cryptography`.

```sh
git clone --branch v4.8.5 https://github.com/diced/zipline.git ../zipline
(cd ../zipline && corepack enable && pnpm install --frozen-lockfile)
make differential                        # or: make differential UPSTREAM=/path/to/zipline
```

4.8.5 is the version this server follows. A few differences from it are expected, and the comparison
prints them as `expected difference`. `tests/differential/tlscrypto.py` also runs
Project Wycheproof's vectors when `WYCHEPROOF` names a directory with its `testvectors_v1` files.

### Browser tests

These need Playwright, and Docker with `postgres:16`; on Ubuntu, `python3-venv` too.

```sh
python3 -m venv venv && venv/bin/pip install playwright
venv/bin/playwright install --with-deps --only-shell chromium
make browser PYTHON=venv/bin/python
```

One test, which reads the two-factor QR code, is skipped unless `zxing-cpp` and `pillow` are installed
in the same environment.

### Fuzzing

```sh
make fuzz                 # 3000 inputs
make fuzz FUZZ=40000      # more
python3 -I tests/media/fuzz.py build/mediatool 40000 7    # rounds, then seed
```

The fuzzer mangles valid pictures and runs `strip`, `decode` and `convert` on each. A job may succeed
or refuse its input; any other exit, or a timeout, is a failure. The offending files are kept in a
`fuzz-*` directory under the system's temporary directory and named in the output. The same seed gives
the same mutations.

HTTP and X.509 parsers are also fuzzed by the unit tests (`test_http_fuzz`, `test_x509_fuzz`).

### Adding a unit test

Write `test_something` with `FUNC` in a `tests/unit/test_*.asm`, using `CHECK_EQ` and `CHECK_BYTES` from
`test.inc`, and add its name to the `TESTS` list in `tests/unit/runner.asm`. A failure prints the test's
name and the number of the failed check.

### Test tools

`build/cryptool`, `build/dbtool`, `build/nettool` and `build/mediatool` put single units behind a
command line, for the Python and Node tests. Each one's header in `tests/tool/` says how to call it.

```sh
make build/mediatool
build/mediatool strip in.jpg out.jpg
```

## Before you send a change

- `make` with no warnings, and `make test` (read the `SKIPPED` lines).
- A parser or decoder you touched: `make fuzz FUZZ=40000`.
- Behaviour you changed on purpose compared with upstream: add it to
  [Known differences](../README.md#known-differences-from-upstream).
- A new environment variable: add it to the [Configuration reference](../README.md#configuration-reference).
