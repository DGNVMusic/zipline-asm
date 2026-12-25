# zipline-asm

> Are you tired of your ShareX uploads being handled by a slow, memory-hungry Node.js server? Do you want a file upload server that is fast, lightweight, and written entirely in assembly language? Do you want to have a mental breakdown when reading source code while simultaneously sharing memes in record speed? Then look no further than zipline-asm, the ultimate ShareX/file upload server that will make your head spin and your files fly!
> `libc` is bloat, `node` is for losers, and `C` is for people who can't handle the raw power of assembly. With zipline-asm, you'll experience the thrill of writing code that is so low-level, it makes your brain hurt. You'll be able to upload files faster than you can say "I don't know what I'm doing," and you'll be able to do it all without any pesky libraries getting in your way.

## Control your server like it was designed for

Tired of a huge `node_modules` folder that takes half of your hosting space? Want to be in total control (while having mental fatigue by looking at what is basically a wall of unintelligble words)? Want to have a mental breakdown when reading source code while simultaneously sharing memes in record speed? Then zipline-asm is the answer to your prayers. With zipline-asm, you'll be able to control your server like it was designed for, without any unnecessary bloat or complexity. You'll be able to upload files faster than you can say "I don't know what I'm doing," and you'll be able to do it all without any pesky libraries getting in your way.

Using state-of-the-art assembly language techniques, straight from the depths of the Linux kernel, zipline-asm is a file upload server that will make your head spin and your files fly. With its lightning-fast performance and minimal resource usage, you'll be able to handle even the largest file uploads with ease. And with its simple, intuitive interface, you'll be able to manage your files like a pro, without any unnecessary complexity or confusion.

[Zipline](https://github.com/diced/zipline), a ShareX / file upload server, rewritten in x86-64
assembly. No libc, no libraries, only raw Linux system calls. It is a proof of concept and a joke.

> [!WARNING]
> **Do not expose this to the internet or point it at anything you care about be it a server, database or any other things.** It is a hand-written —read vibecoded— network server in assembly. It has **NO** actual security measures. This entire project is a total joke and is not meant to be used in production. It is a fun experiment in low-level programming and a way to learn about the inner workings of network servers. Please do not take it seriously or use it for anything important.

## Status

Phases 0 to 11 of [PLAN.md](PLAN.md) are done. **ShareX and curl can upload and download, and there is a
dashboard** for files, folders, tags, short URLs, file requests, statistics, users, invites and the
server's settings. It is rendered on the server and most of it works without JavaScript; a small script
adds drag and drop, copy buttons, delete confirmations, uploads in chunks, choosing an avatar,
importing an export and passkeys. A file's page previews it, with highlighted code, Markdown and LaTeX
rendered by the server and a small terminal player for asciinema recordings. It has upstream's 13 languages, its built-in themes (plus `./themes/*.theme.json`)
and the PWA manifest. Some labels on the newer pages are in English only.

| Works | Routes |
| --- | --- |
| Dashboard: home with statistics, files, uploads, URLs, settings, ShareX configs | `/dashboard`, `/auth/login`, `/auth/register`, `/auth/setup`, `/folder/:id` |
| Your files: list, search, sort, edit, rename, favourite, delete, in bulk | `/api/user/files`, `/api/user/recent`, `/api/user/stats` |
| Changing your username and password | `PATCH /api/user` |
| First setup, login with password and two-factor code, logout | `/api/setup`, `/api/auth/login`, `/api/auth/logout` |
| Two-factor codes (TOTP), set up by scanning a QR code | `/api/user/mfa/totp`, `/dashboard/settings/mfa` |
| Passkeys (WebAuthn): registering them and signing in with one | `/api/user/mfa/passkey`, `/api/auth/webauthn` |
| Current user, API token, sessions | `/api/user`, `/api/user/token`, `/api/user/sessions` |
| Uploads with upstream's `x-zipline-*` headers and quotas | `POST /api/upload` |
| Compressing uploaded pictures to JPEG, PNG, WebP or JPEG XL, with this server's own codecs | `POST /api/upload` |
| Removing EXIF, GPS, XMP, IPTC and comments from uploaded pictures, when the setting is on | `POST /api/upload` |
| Video thumbnails, made by `ffmpeg` | `/api/server/thumbnails` |
| Chunked uploads, and the records they leave | `POST /api/upload/partial`, `/api/user/files/incomplete` |
| ZIP downloads of a folder, or of all your files | `/api/user/folders/:id/export`, `/api/user/export` |
| Downloads with ranges, passwords, expiry and view limits | `/raw/:id`, `/u/:id`, `/r/:id` |
| Short URLs with vanity names, passwords and view limits | `/api/user/urls`, `/go/:id` |
| File pages: previews, highlighted code, Markdown, LaTeX as MathML, asciinema, the owner's text, password forms | `/view/:id` |
| Embeds in Discord and others: OpenGraph and Twitter tags, the owner's embed settings, oEmbed | `/view/:id`, `/oembed` |
| Short URL pages, with a password form | `/view/url/:id` |
| Healthcheck and robots.txt | `/api/healthcheck`, `/robots.txt` |
| File requests: links that let others send you files, with password, limits and a public page | `/api/user/file-requests`, `/api/file-request/:id`, `/request/:id` |
| Folders (also public ones) and tags | `/api/user/folders`, `/api/user/tags`, `/api/server/folder/:id` |
| Users, quotas, invites, registration | `/api/users`, `/api/auth/invites`, `/api/auth/register` |
| Server settings, applied without a restart | `/api/server/settings` |
| Sign-in with Discord, Google, GitHub or an OpenID Connect provider, and linking them to an account | `/api/auth/oauth/*` |
| Webhooks (JSON and Discord) for uploads, short URLs and file requests | |
| Version check | `/api/version` |
| Files on disk, or in an S3 bucket | |
| Avatar, quick links, view settings, activity | `PATCH /api/user`, `/api/user/avatar`, `/api/user/activity` |
| Public and web configuration, themes, disk status | `/api/server/public`, `/api/server/settings/web`, `/api/server/themes`, `/api/server/status` |
| Statistics | `/api/stats` |
| Clean-up actions | `/api/server/clear_temp`, `clear_zeros`, `requery_size` |
| Server export, and import of v3 and v4 exports | `/api/server/export`, `/api/server/import/v3`, `/v4` |
| Command line | `zipline ctl read-config`, `list-users`, `set-user`, `import-dir`, `export-config` |
| OpenAPI description | `ZIPLINE_OUTPUT_OPENAPI=true` writes `./openapi.json` and exits |

Scheduled tasks remove expired and viewed-out files, used-up invites and orphaned thumbnails, and record
statistics. API routes are rate limited as upstream's are, which is on by default, and the password
forms count against the same limits.

It runs on upstream's database: it creates it if needed and applies upstream's migrations, adopting a
Prisma-era database as upstream does. Password hashes, API tokens and encrypted values are in
upstream's formats.

It has had no security review. Keys and passwords are not wiped from memory after use.

> [!TIP]
> Did you know that x86-64 assembly is one of the oldest programming languages still in use today? It has been around since the 1970s and is still used in modern operating systems and applications. Learning assembly language can give you a deeper understanding of how computers work and how to write efficient code. So why not give zipline-asm a try and see what you can learn?

## Known differences from upstream

Not built yet:

- Discord component layouts. A file set to show component layouts gets no embed tags.
- In the dashboard, only images, video and audio are previewed; a file's own page shows the rest.

Different on purpose, or simpler:

- A server export to be imported can be at most 256 MB.
- `ctl` has no commands for the built-in PGlite database, which this server does not have.
- The OpenAPI file is generated from upstream by `scripts/openapi.py`, limited to the routes here, and
  embedded in the binary.
- The dashboard's pages and addresses are its own, not a copy of upstream's React app. The theme and
  language are kept in cookies, and dates are shown in UTC.
- A file over the size limit is refused with `E5001` and the limit. Upstream answers "no files".
- Invalid request bodies get `E1000` without upstream's list of issues.
- ZIP exports store files without compressing them. An export of a very large number of files fails,
  as their list has to fit in 4 MB.
- An export of all your files is built before the request for it is answered, not in the background,
  and its download takes no ranges.
- A chunked upload is complete as soon as its last chunk is answered. Upstream assembles it
  afterwards. With `CHUNKS_ENABLED=false` the first chunk is refused.
- A file request's Discord preview cannot use component layouts, which are refused, and its public
  page has none at all. That page's own texts are in English only, as upstream's are.
- Login cookies are this server's own format, so users sign in again when switching.
- The client name of a session comes from a much shorter list of browsers.
- Random-word file names use the whole word list, and date names are in UTC.
- Pages that are not found answer in plain text outside `/api/`.
- Views are de-duplicated by the address of the connection, so behind a reverse proxy by the proxy's.
  `CORE_TRUST_PROXY` is only used by rate limits, for IPv4 proxies.
- In the `{file.name}` style texts of webhooks and Discord embeds, dates are written in UTC as en-US
  does; a locale or time zone named there is ignored. `::upper` and friends cover ASCII and Latin-1.
- An unfinished OAuth sign-in is kept in a cookie of its own, as there is no session cookie before
  signing in. Profile pictures over 4 MB are not taken.

Pictures and videos:

- Video thumbnails need `ffmpeg` (on `PATH`, or named by `FFMPEG_PATH`), as upstream's do. Pictures
  need no other program.
- AVIF is read, not written, with this server's own AV1 decoder. Of an animated one only the primary
  picture is kept. More than 8 bits become 8, and HDR pictures (PQ, HLG) are not tone mapped.
- HEIC and JPEG XL pictures are not read, so they are not compressed. Upstream does not either.
- JPEG XL can be written. Upstream's image library cannot, and keeps the original when asked to.
- Compressed pictures are not byte for byte upstream's. Lossy JPEG XL files are about 1.5 to 2 times
  the size of libjxl's at similar quality.
- Removing GPS data removes the other metadata too: upstream removes only the GPS tags. The colour
  profile and the orientation stay.
- The codecs and the metadata removal run in a child process under seccomp's strict mode, with
  limits on pixels (16383×16383 over all frames), memory (1.5 GB) and time (60 seconds of processor).
  `ffmpeg` is outside that sandbox, with its own memory limit and timeout.

File pages:

- The page is this server's own HTML, not upstream's React app. The embed tags and statuses are
  compared with upstream's; the layout is not.
- The highlighter is its own. It agrees with upstream's (Shiki) on comments, strings and keywords,
  not on every colour, and fewer languages are coloured.
- LaTeX is converted to MathML by a converter that knows the commonly used part of KaTeX. An unknown
  command is shown as an error.
- Markdown covers the usual constructs; raw HTML in it is shown as text.
- Text is shown up to 1 MB. A Markdown file over 256 KB or a LaTeX file over 64 KB is highlighted,
  not rendered.
- `/oembed` is an addition. Upstream has none.
- The text of a text file is part of the page, which counts its view; upstream's page fetches it.
- A POST of the password form works without JavaScript; upstream's page needs it.
- The copy, show-more and player labels are in English only.

Two-factor sign-in:

- The QR code of a new TOTP secret is an SVG picture; upstream's is a PNG.
- A code that is not digits, or a secret that upstream's library would not take (not base32, or not
  16 to 64 bytes), is an invalid code (`E1045`). Upstream answers these with a 500.
- ML-DSA-44 passkeys, which upstream offers, are neither offered nor accepted. ES256, ES384, Ed25519
  and RSA of 2048 bits or more are.
- A passkey registration's attestation may be none, packed or FIDO U2F. TPM, Android and Apple
  attestations are refused; browsers do not send one unless asked, and none is asked for.
- Registration options asked for again within three minutes keep their challenge but list the
  passkeys as they are now.
- Passkeys and TOTP are checked against upstream and Chromium's virtual authenticator, not against
  real security keys or authenticator apps.

S3:

- A file is fetched from the bucket into `CORE_TEMP_DIRECTORY` before it is served or put in a ZIP,
  so downloads start later than upstream's and need the space. A range is fetched alone.
- Renaming a file over 5 GB fails: it is copied in one request.
- The bucket settings are read from the environment only.
- Tested against versitygw, not against AWS or MinIO. The request signatures are checked against
  AWS's published examples.

Server and database:

- IPv4 only; no IPv6 or Unix socket for `CORE_HOSTNAME`.
- Outgoing connections (database, webhooks, OAuth, S3, version check) are IPv4 only.
- TLS is 1.3 only, so a server limited to 1.2 cannot be reached. It is this project's own code and
  has had no security review. Client certificates are not supported.
- Database passwords are checked with SCRAM-SHA-256 or sent in clear if the server asks; `md5` is
  not supported.
- No CORS headers or `OPTIONS` preflight. Dashboard forms sent from another site are refused.
- Requests sent with `Transfer-Encoding: chunked` get a 501.
- Log timestamps are UTC, not local time.
- Encrypted values with a GCM tag shorter than 16 bytes are refused. Upstream accepts down to 4.
- Each worker serves one connection at a time, so idle keep-alive connections can delay new ones by
  up to 5 seconds when all workers are taken, and slow transfers occupy a worker each. Put a reverse
  proxy in front.

## Build and run

Needs Linux on x86-64 with AVX2, AES-NI and PCLMULQDQ, plus `nasm`, `ld` and `make`, and a
PostgreSQL server.

```sh
make
docker run -d --name zipline-db -e POSTGRES_PASSWORD=zipline -p 127.0.0.1:5432:5432 postgres:16
export DATABASE_URL=postgresql://postgres:zipline@127.0.0.1:5432/zipline
export CORE_SECRET="$(head -c 48 /dev/urandom | base64 | tr -d '/+=\n')"   # keep this
./build/zipline
```

Files go to `./uploads` unless `DATASOURCE_LOCAL_DIRECTORY` says otherwise.

To keep them in a bucket instead:

```sh
export DATASOURCE_TYPE=s3
export DATASOURCE_S3_BUCKET=zipline
export DATASOURCE_S3_ACCESS_KEY_ID=... DATASOURCE_S3_SECRET_ACCESS_KEY=...
export DATASOURCE_S3_REGION=eu-central-1        # default us-east-1
# a server other than AWS:
export DATASOURCE_S3_ENDPOINT=https://s3.example.com DATASOURCE_S3_FORCE_PATH_STYLE=true
```

Then open <http://127.0.0.1:3000>. The first visit asks you to create the administrator. ShareX
configs are under Settings.

### The same with curl

```sh
base=http://127.0.0.1:3000
login='{"username":"me","password":"choose a long one"}'
curl -H 'content-type: application/json' -d "$login" $base/api/setup
curl -c cookies -H 'content-type: application/json' -d "$login" $base/api/auth/login
curl -b cookies $base/api/user/token          # {"token":"..."}

curl -H "authorization: $TOKEN" -F file=@photo.png $base/api/upload
curl -H "authorization: $TOKEN" -H 'content-type: application/json' \
     -d '{"destination":"https://example.com"}' $base/api/user/urls
```

### ShareX by hand

Save as `zipline.sxcu`, put in your address and token, and open it:

```json
{
  "Version": "15.0.0",
  "Name": "zipline-asm",
  "DestinationType": "ImageUploader, TextUploader, FileUploader",
  "RequestMethod": "POST",
  "RequestURL": "http://127.0.0.1:3000/api/upload",
  "Headers": { "authorization": "YOUR_TOKEN" },
  "Body": "MultipartFormData",
  "FileFormName": "file",
  "URL": "{json:files[0].url}"
}
```

For the URL shortener:

```json
{
  "Version": "15.0.0",
  "Name": "zipline-asm shortener",
  "DestinationType": "URLShortener",
  "RequestMethod": "POST",
  "RequestURL": "http://127.0.0.1:3000/api/user/urls",
  "Headers": { "authorization": "YOUR_TOKEN" },
  "Body": "JSON",
  "Data": "{\"destination\":\"{input}\"}",
  "URL": "{json:url}"
}
```

The tests imitate ShareX's requests; these files have not been tried in ShareX itself.

## Tests

```sh
make test
```

Also needs Python 3, `binutils` and `curl`.

- The database and application tests start a throwaway PostgreSQL in Docker (`docker pull
  postgres:16` first) and are skipped without it. The S3 tests also need
  `versity/versitygw:v1.12.0`, or another image named in `ZIPLINE_TEST_S3`.
- The differential tests compare crypto and JSON with Node, and run upstream next to the rewrite to
  compare their answers to the same requests. They need `node` and the original with its
  dependencies installed (`UPSTREAM=../zipline` by default), and are skipped otherwise.
- The media tests need Python with Pillow, and use `exiftool`, `ffmpeg`, the libwebp tools, `cjxl`,
  `djxl`, `avifenc`, `avifdec`, `cjpeg` and libtiff's tools where present. `make fuzz FUZZ=40000` feeds damaged
  pictures to every parser and decoder.
- The browser tests drive the dashboard in Chromium and are skipped without Playwright:

  ```sh
  python3 -m venv venv && venv/bin/pip install playwright
  venv/bin/playwright install --with-deps --only-shell chromium
  make browser PYTHON=venv/bin/python
  ```

## Settings

Names match upstream, including the `NAME_FILE` form that reads the value from a file.

| Variable | Default | Notes |
| --- | --- | --- |
| `CORE_SECRET` | | Required, at least 32 characters |
| `DATABASE_URL` | | `postgresql://user:password@host:port/database`, with `sslmode`, `ssl`, `sslrootcert` and `uselibpqcompat` as upstream reads them |
| `DATABASE_USERNAME`, `_PASSWORD`, `_HOST`, `_PORT`, `_NAME` | | All five, instead of `DATABASE_URL` |
| `PGSSLMODE` | | When the URL says nothing about TLS |
| `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS` | | Replace, or add to, the system's trusted roots |
| `CORE_PORT` | `3000` | |
| `CORE_HOSTNAME` | `0.0.0.0` | IPv4 address or `localhost` |
| `DATASOURCE_TYPE` | `local` | `local` or `s3` |
| `DATASOURCE_LOCAL_DIRECTORY` | `./uploads` | |
| `DATASOURCE_S3_BUCKET`, `_ACCESS_KEY_ID`, `_SECRET_ACCESS_KEY` | | Required for `s3` |
| `DATASOURCE_S3_REGION` | `us-east-1` | |
| `DATASOURCE_S3_ENDPOINT`, `_FORCE_PATH_STYLE`, `_SUBDIRECTORY` | | |
| `ZIPLINE_GITHUB_TOKEN`, `ZIPLINE_GIT_SHA` | | For the version check |
| `ZIPLINE_GITHUB_API_URL`, `ZIPLINE_OAUTH_TEST_URL` | | For the tests only: they redirect the version check and the OAuth providers. Do not set them |
| `FFMPEG_PATH` | | The `ffmpeg` to run, instead of the one on `PATH` |
| `ZIPLINE_WORKERS` | `16` | New in this rewrite, 1 to 256 |
| `ZIPLINE_NO_COLOR` | | Any value turns log colour off |

The upload, URL, website, feature, webhook and OAuth settings that upstream keeps in its database
(`HTTP_WEBHOOK_*`, `DISCORD_*`, `OAUTH_*`, `FILES_*`, `URLS_*`,
`WEBSITE_TITLE`, `WEBSITE_THEME_*`, `PWA_*`,
`CORE_RETURN_HTTPS_URLS`, `CORE_DEFAULT_DOMAIN`, `CORE_TEMP_DIRECTORY`, `FEATURES_ROBOTS_TXT`,
`FEATURES_HEALTHCHECK`, `FEATURES_DELETE_ON_MAX_VIEWS`) are read from the same table, and the same
variables override them.

## Layout

```
include/    system call numbers, macros, structs
src/core/   strings, text, JSON, arena, time, logging, environment, settings
src/db/     PostgreSQL protocol, SCRAM, migrations
src/crypto/ hashes, HMAC, AES-GCM, ChaCha20-Poly1305, argon2id, X25519, Ed25519, ECDSA, RSA,
            X.509, SigV4, base32
src/net/    listening socket, HTTP parser, multipart, responses, connection loop; DNS, TLS 1.3 and
            HTTP clients
src/app/    routes, accounts, TOTP and WebAuthn, uploads, file serving, short URLs, master and
            worker processes
src/web/    dashboard and file pages, HTML templates, translations, themes, stylesheets and scripts,
            highlighting, Markdown, LaTeX, HTML sanitizer, QR codes
src/media/  metadata removal, DEFLATE, PNG, JPEG, GIF, TIFF, WebP, a JPEG XL encoder, AVIF and AV1
            decoders, the sandbox they run in, and running ffmpeg
assets/     upstream's migrations, type and word lists, translations, themes and icons, embedded
scripts/    generators for the OpenAPI file and for AV1's constant tables
tests/      assembly unit tests, end-to-end, media, differential, database and browser tests, fuzzer,
            purity check
```

## Credits

Zipline is by [diced](https://github.com/diced) and contributors, under the MIT licence
([LICENSE](LICENSE)). The AV1 decoder follows the
[AV1 Bitstream & Decoding Process Specification](https://github.com/AOMediaCodec/av1-spec) of the
Alliance for Open Media, and its constant tables are generated from it by `scripts/av1_tables.py`.
