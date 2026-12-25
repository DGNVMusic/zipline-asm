# zipline-asm: Zipline rewritten in x86-64 assembly

## Context

A proof of concept (and a joke): rebuild this fork of diced/zipline as a new project in native
x86-64 assembly, with no libc and raw Linux syscalls only.

Your choices:

| Question | Choice |
| --- | --- |
| Scope | Full feature parity |
| Storage | PostgreSQL wire protocol, existing schema |
| Web UI | Server-rendered HTML |

Today's app is about 54k lines of TypeScript and React plus its libraries (Fastify, Drizzle, sharp,
argon2, AWS SDK, and more). All of that behaviour has to be written by hand. The plan is ordered so
that each phase ends in something that runs, and the joke already works after phase 4.

The result will be a network server with hand-written crypto, TLS and image parsers. Treat it as a
toy: do not expose it to the internet or point it at a database you care about.

## Project setup

- New repo at `/workspaces/zipline-asm` with its own git history. This fork stays untouched and
  serves as the reference implementation.
- NASM (Intel syntax) + `ld`, one statically linked ELF, a `Makefile`. NASM is not installed yet.
- CPU baseline: x86-64 with AVX2, AES-NI and PCLMULQDQ (this machine has all three).
- Keep the MIT `LICENSE` with the dicedtomato copyright notice and credit upstream.

## Architecture

- **Processes:** a master that pre-forks a pool of workers, plus one scheduler process for timed
  tasks and one for thumbnails. Workers use blocking I/O with timeouts, one connection at a time.
  A crashed worker is respawned, so one segfault does not take down the server.
- **Shared state:** a `MAP_SHARED` region with futex locks for rate limits, view de-duplication and
  chunked-upload locks.
- **Memory:** a per-request arena with guard pages, reset after each response. No general `malloc`.
- **Conventions:** strings are `(pointer, length)` slices; System V register use; negative `errno`
  style error returns.
- **Database:** protocol v3 with SCRAM-SHA-256. Only the extended query protocol with bound
  parameters, so SQL is never built by joining user input. One connection per worker.
- **HTML:** templates embedded with `incbin`, values escaped by default.
- **HTTP:** HTTP/1.1 only, behind a reverse proxy for inbound TLS, as upstream expects.
- **Compatibility:** same database, `CORE_SECRET`, environment variables, API routes and error
  codes, so existing users, passwords and ShareX configs keep working. Login cookies do not carry
  over; users sign in again.

```
zipline-asm/
  Makefile
  include/   syscall numbers, macros, structs
  src/core/  arena, strings, json, time, log, config
  src/net/   http server and client, multipart, dns, tls
  src/crypto/
  src/db/    wire protocol, scram, migrations, queries
  src/app/   routes, auth, upload, tasks, datasource (local, s3), webhooks, oauth
  src/web/   templates, themes, i18n, highlight, markdown
  src/media/ exif, deflate, png, jpeg, gif, webp, jxl
  assets/    copied from upstream (see below)
  tests/
```

## Reuse from this repo

Copied into `assets/` and embedded in the binary:

- `drizzle/*/migration.sql`. Record them in `drizzle.__drizzle_migrations` with the same SHA-256
  hashes, so upstream and the rewrite can share a database. Check the exact columns against
  `node_modules/drizzle-orm/migrator.js` and `up-migrations/pg.js`.
- `mimes.json`, `code.json`, `src/lib/uploader/wordlists/`
- `src/lib/theme/builtins/*.json`, `src/lib/i18n/locales/`, the images in `public/`

Used as the specification while porting:

| Area | Source |
| --- | --- |
| Tables | `src/lib/db/schema.ts`, `src/lib/db/models/` |
| Settings and env vars | `src/lib/config/read/env.ts`, `src/lib/config/validate.ts` |
| Routes | `src/server/routes/`, `src/server/startup/routes.ts` |
| Errors | `src/lib/api/errors.ts` |
| Upload headers | `src/lib/uploader/parseHeaders.ts` |
| Tokens, hashes | `src/lib/crypto.ts`, `src/lib/accessToken.ts` |
| Template strings | `src/lib/parser/index.ts` |
| Storage backends | `src/lib/datasource/` |

## Phases

| # | Build | Done when |
| --- | --- | --- |
| 0 | Makefile, syscall macros, arena, strings, logging, env parsing, unit test runner | `make test` passes; `ldd` reports a static binary |
| 1 | HTTP server, worker pool, healthcheck, robots.txt | `curl` gets a 200; a killed worker respawns |
| 2 | SHA-1/256/384/512, HMAC, PBKDF2, base64, AES-256-GCM, BLAKE2b, argon2id, randomness | Published test vectors pass; hashes and tokens made by upstream verify |
| 3 | PostgreSQL client, SCRAM, migrations, JSON | An empty database is migrated and upstream starts on it |
| 4 | Setup, login, sessions, tokens, multipart upload, file serving with ranges, passwords, expiry, view limits, short URLs | **ShareX and curl upload and download** |
| 5 | Dashboard pages, themes, 13 locales, PWA manifest | Login, upload and file management work in a browser |
| 6 | Folders, tags, file requests, invites, users, quotas, settings, stats and SVG charts, chunked uploads, rate limits, scheduled tasks, ZIP export, v3/v4 import, `ctl` commands, OpenAPI file | Every non-external route matches upstream in differential tests |
| 7 | DNS, HTTP client, TLS 1.3 client (X25519, ChaCha20-Poly1305, ECDSA, RSA, X.509 chain checks), database TLS | Connects to real hosts and rejects bad, expired and wrong-host certificates |
| 8 | Webhooks, version check, OAuth (Discord, Google, GitHub, OIDC), S3 with SigV4 and multipart | Works against MinIO, a mock OIDC server and a local webhook receiver |
| 9 | TOTP with SVG QR code, passkeys (CBOR, P-256, Ed25519, RSA) | A real authenticator app and a browser virtual authenticator both work |
| 10 | Syntax highlighting, Markdown, LaTeX to MathML, asciinema, Discord embeds | View pages render the sample files correctly |
| 11 | GPS removal, ffmpeg thumbnails, then codecs in order: DEFLATE/PNG, JPEG, GIF, WebP, JXL, TIFF, AVIF input | Each codec round-trips a corpus and opens in ffmpeg |

### Phase 6 status (2026-12-24)

Done. The routes match upstream in the side-by-side tests (835 checks, 0 differences): file requests,
chunked uploads, ZIP exports, folders, tags, users and quotas, invites and registration, server
settings, profile and view settings, activity, configuration, themes, disk status, statistics, rate
limits, the clean-up actions, server export, v3 and v4 import and the `ctl` commands. The OpenAPI file
is upstream's, filtered to the routes here. Scheduled tasks run in their own process; the tests check
only that they delete what has expired. The dashboard pages are covered by
`tests/database/test_pages.py`; its JavaScript has no automated test.

Upstream's `ctl export-config` crashes, so the comparison patches the temporary copy of upstream that
it runs.

Known gaps: the thumbnails action answers `9002` until phase 11; unknown keys in
`websiteExternalLinks` are kept, where upstream drops them; the `issues` of a `1022` are worded
differently.

### Phase 7 status (2026-12-25)

Done. The crypto primitives are tested against RFC and NIST vectors in unit tests, and against
Node on random inputs (`tests/differential/tlscrypto.py`). `tests/integration/test_net.py` runs the
resolver against a mock name server and the TLS client against OpenSSL servers, including bad,
expired and wrong-host certificates; the same were checked by hand against real hosts.
`build/nettool` resolves names and fetches URLs for those tests. IPv4 and TLS 1.3 only. No security
review.

### Phase 8 status (2026-12-25)

Done. Webhooks and OAuth are compared with upstream on the same requests, against mock receivers and
a mock OpenID Connect provider, and S3 with both servers on one bucket. MinIO's images could not be
pulled, so the S3 server in the tests is versitygw; the request signatures are also checked against
AWS's published examples in the unit tests. The known differences are listed in the README.

### Phase 9 status (2026-12-25)

Done, apart from one half of "Done when": a browser's virtual authenticator registers and signs in,
and the QR code is read by a barcode library and its codes accepted, but no real authenticator app
or security key has been tried. The QR modules match upstream's `qrcode` library, the WebAuthn checks
give `@simplewebauthn/server`'s verdict on the specification's test vectors, on made-up ceremonies
and on damaged copies of both, and the routes are compared with upstream on the same requests. The
known differences are listed in the README.

### Phase 10 status (2026-12-25)

Done. The sample files in `tests/data/render/` render in Chromium (`tests/browser/test_browser.py`,
`ViewPages`): highlighted code, Markdown, LaTeX as MathML, an asciicast played, media and PDF
previews, and the owner's text. `tests/differential/render.cjs` compares the LaTeX converter with
KaTeX, the Markdown renderer with `markdown-to-jsx`, the highlighter with Shiki and the sanitizer with
DOMPurify, and fuzzes the sanitizer. The embed tags and statuses of the view pages are compared with
upstream's on the same files. No link has been posted in Discord itself, so how Discord draws the
embeds, and whether it reads the added oEmbed reply, is untried. Component layouts are not rendered.
The known differences are listed in the README.

### Phase 11 status (2026-12-25)

Done. Metadata removal from JPEG, PNG, WebP, GIF, TIFF, AVIF, HEIC and JPEG XL containers; video
thumbnails through `ffmpeg`; DEFLATE, PNG, TIFF, GIF, JPEG and WebP (lossless and lossy), read and
written; a JPEG XL encoder; and AVIF input, with an ISOBMFF parser and an AV1 decoder for still
pictures (all block sizes and tools of intra frames, the post filters and film grain). Uploads are
compressed with these, and `ffmpeg` is left with video. The media tests compare the codecs with
Pillow (libjpeg, libwebp, libtiff), libjxl, libavif and `ffmpeg`; the AV1 planes were also compared
with libaom's on random encodes from libaom, SVT-AV1 and rav1e, which is not part of the test suite.
`make fuzz` found no crash in the parsers and decoders.

Short of the plan's wording:

- WebP has no VP8 inter prediction, as WebP files hold only key frames.
- AV1 has no inter prediction either: an AVIF still picture is an intra frame, and of an animated one
  only the primary picture is read.
- There is no JPEG XL decoder: nothing Zipline does reads one.
- The JPEG XL encoder is simple (one block size, one quantisation value), so its lossy files are
  about 1.5 to 2 times libjxl's.
- None of the codecs has had a security review.

Notes on specific phases:

- **JavaScript:** a few things cannot work without it in a browser (passkeys, chunked uploads,
  drag-and-drop, the asciinema player). Write these as small hand-written vanilla scripts.
- **ffmpeg:** upstream already runs the `ffmpeg` binary for thumbnails, so keep doing that through
  `fork`/`execve`, with the same memory limit and timeout.
- **Image compression:** upstream uses sharp. Use `ffmpeg` as a stand-in until each hand-written
  codec replaces it. The codecs are the largest and riskiest work, so they come last; AV1 decoding
  (AVIF input) and lossy JXL are the hardest parts.
- **TLS:** 1.3 only. Servers limited to 1.2 will not be reachable.

## Not included

- **Embedded PGlite database** (`pglite:` URLs and its `ctl` commands). PGlite is PostgreSQL built
  to WebAssembly, so it cannot be reproduced here. An external PostgreSQL is required.
- The React app itself, Vite dev mode and other Node-specific tooling.
- Pixel-identical UI and byte-identical image output.

## Verification

- **Differential tests (main check):** run upstream and the rewrite side by side, each on its own
  PostgreSQL in Docker, send identical requests, and compare status codes, headers, JSON bodies and
  resulting rows, ignoring IDs and timestamps.
- **Unit tests:** port the input and expected-output cases from `tests/*.ts` (headers, ranges,
  filenames, parser, folders, MIME types); use NIST and RFC vectors for crypto.
- **Fuzzing:** random and mutated input into the HTTP, multipart, JSON, X.509 and image parsers.
  No crashes allowed.
- **Purity check in `make test`:** the binary is static, has no undefined symbols, and `strace`
  shows no library loading.
- **End to end:** a real ShareX upload config, a browser walk-through of the dashboard, and a
  restart against a database previously used by upstream.

## First session after approval

Phases 0 and 1: create the repo, install NASM, build the scaffold, and serve a healthcheck from the
assembly binary.
