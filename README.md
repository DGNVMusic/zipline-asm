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

## Contents

- [Status](#status)
- [System requirements](#system-requirements)
- [Quick start](#quick-start)
- [Docker image](#docker-image)
- [Drop-in replacement for upstream Zipline](#drop-in-replacement-for-upstream-zipline)
- [Configuration reference](#configuration-reference)
- [`zipline ctl` reference](#zipline-ctl-reference)
- [How this madness works](#how-this-madness-works)
- [Known differences from upstream](#known-differences-from-upstream)
- [Troubleshooting](#troubleshooting)
- [Contributing](docs/CONTRIBUTING.md)

## Status

Phases 0 to 11 of [PLAN.md](PLAN.md) are done. **ShareX and curl can upload and download, and there is a
dashboard** for files, folders, tags, short URLs, file requests, statistics, users, invites and the
server's settings. It is rendered on the server and most of it works without JavaScript; a small script
adds drag and drop, copy buttons, delete confirmations, uploads in chunks, choosing an avatar,
importing an export and passkeys. A file's page previews it, with highlighted code, Markdown and LaTeX
rendered by the server and a small terminal player for asciinema recordings. It has upstream's 13
languages, its built-in themes (plus `./themes/*.theme.json`) and the PWA manifest. Some labels on the
newer pages are in English only.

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
| Video thumbnails, made by `ffmpeg`, [which you install](#system-requirements) | `/api/server/thumbnails` |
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
> Did you know that x86 assembly has been around since 1978? The 64-bit flavour used here is a youngster
> from the early 2000s, and it is still found at the bottom of every modern operating system. Learning it
> gives you a deeper understanding of how computers work, and an appreciation for every other language.

## System requirements

| | Requirement |
| --- | --- |
| Operating system | Linux on x86-64. Tested on Ubuntu 24.04 and Debian 12 (kernel 6.6, WSL2) |
| CPU | AVX2, AES-NI and PCLMULQDQ. There is no check at startup: on a CPU without them the server dies with "Illegal instruction" |
| To build | `make`, `ld` (binutils) and `nasm` **2.x** (tested: 2.16.01). NASM 3.x does not build it, and 2.16.03 needs [a flag](#newer-nasm) |
| To run | PostgreSQL **14 or newer** (tested: 14, 16, 17, 18) with `scram-sha-256` passwords. `md5` is not supported |
| Install first | `ffmpeg`, for video thumbnails. It is not included: install it **before** you pull the [Docker image](#docker-image) or start the server |

The built program is one static file: no libc and no shared libraries. The one program to install next to
it is `ffmpeg`, which makes the video thumbnails; everything else works without it.

Check your CPU:

```sh
for f in avx2 aes pclmulqdq; do grep -qw "$f" /proc/cpuinfo && echo "$f ok" || echo "$f MISSING"; done
```

## Quick start

Everything below is for Ubuntu 24.04 or Debian 12, in one terminal, from nothing to a downloaded file.
It uses Docker for PostgreSQL; [your own PostgreSQL](#without-docker) works too.

### 1. Install the tools and build

```sh
sudo apt-get update
sudo apt-get install -y git make nasm binutils curl ffmpeg
git clone https://github.com/DGNVMusic/zipline-asm.git
cd zipline-asm
make
```

If `git clone` asks for a password, your account needs access to the repository.

### 2. Start PostgreSQL

This needs Docker, and a free port 5432.

```sh
docker run -d --name zipline-db -e POSTGRES_PASSWORD=zipline -p 127.0.0.1:5432:5432 postgres:16
for i in $(seq 60); do docker exec zipline-db pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done
```

### 3. Create `.env`

`zipline-asm` reads its **process environment only**. It does not open `.env` files itself; the last
line below is what loads this one into your shell.

```sh
cat > .env <<EOF
CORE_SECRET=$(head -c 48 /dev/urandom | base64 | tr -d '/+=\n')
DATABASE_URL=postgresql://postgres:zipline@127.0.0.1:5432/zipline
CORE_HOSTNAME=127.0.0.1
CORE_PORT=3000
EOF
chmod 600 .env
set -a; . ./.env; set +a
```

Keep `CORE_SECRET`. API tokens (so every ShareX config) are encrypted with it.
`CORE_HOSTNAME=127.0.0.1` keeps the server off the network; without it, it listens on every interface.

### 4. Database migrations

There is nothing to run. The server creates the `zipline` database if it is missing and applies any
missing migrations every time it starts, before it listens.

### 5. Start the server

```sh
./build/zipline > build/zipline.log 2>&1 &
curl -sS --retry 30 --retry-delay 1 --retry-connrefused http://127.0.0.1:3000/api/healthcheck; echo
cat build/zipline.log
```

The healthcheck answers `{"pass":true}`, and the log ends like this. (A `curl: (7)` line before it only
means curl got there before the server; curl tries again.)

```
[... INFO   migrations] database is up to date applied=11
[... INFO   server] server started hostname="127.0.0.1" port=3000 workers=16
```

Run `./build/zipline` without the redirection to keep it in the foreground; Ctrl-C stops it.

### 6. Create the administrator

Open <http://127.0.0.1:3000> and fill in the form, **or** do it with curl. Use your own password.

```sh
login='{"username":"administrator","password":"change-me-please"}'
curl -sS -H 'content-type: application/json' -d "$login" http://127.0.0.1:3000/api/setup; echo
```

This works once. The first account is the super administrator.

### 7. Upload a file and download it back

```sh
curl -sS -c build/cookies -H 'content-type: application/json' -d "$login" http://127.0.0.1:3000/api/auth/login; echo
TOKEN=$(curl -sS -b build/cookies http://127.0.0.1:3000/api/user/token | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
head -c 1000000 /dev/urandom > build/test.bin
URL=$(curl -sS -H "authorization: $TOKEN" -F file=@build/test.bin http://127.0.0.1:3000/api/upload | sed -n 's/.*"url":"\([^"]*\)".*/\1/p')
echo "$URL"
curl -sS -o build/downloaded.bin -w '%{http_code}\n' "$(echo "$URL" | sed 's#/u/#/raw/#')"
cmp build/test.bin build/downloaded.bin && echo identical
```

The last two commands print `200` and `identical`. Files are stored in `./uploads`.

`/raw/<name>` always gives the bytes. `/u/<name>`, the address in the upload's reply, redirects text
and code files to their page, so use `curl -L` there.

### 8. Stop, and start again later

```sh
kill %1
```

To start again, from the same directory (`./uploads` is relative to it):

```sh
docker start zipline-db
for i in $(seq 60); do docker exec zipline-db pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done
set -a; . ./.env; set +a
./build/zipline
```

### Newer NASM

On Debian 13, and wherever `nasm -v` says 2.16.03, plain `make` stops with thousands of
`section-crossing relocation` errors. They are new warnings that the Makefile turns into errors.
Build without that:

```sh
make NASMFLAGS='-f elf64 -g -F dwarf -I include/ -I tests/unit/'
```

NASM 3.x (Ubuntu 26.04 ships 3.01) does not build this code with any flags. Build on an older release
or in a container, then copy `build/zipline` to where you want it: it is static.

```sh
docker run --rm -v "$PWD":/src -w /src ubuntu:24.04 sh -c 'apt-get update && apt-get install -y make nasm binutils && make && chown -R "$(stat -c %u:%g .)" build'
```

### Without Docker

With PostgreSQL from the distribution, replace step 2 with:

```sh
sudo apt-get install -y postgresql
sudo -u postgres psql -c "CREATE ROLE zipline LOGIN CREATEDB PASSWORD 'zipline';"
```

and in step 3 use `DATABASE_URL=postgresql://zipline:zipline@127.0.0.1:5432/zipline`. `CREATEDB` lets
the server create its database.

### Connect ShareX

ShareX configs can be generated under Settings in the dashboard. By hand: save this as `zipline.sxcu`,
put in your address and token, and open it.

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

## Docker image

`ghcr.io/dgnvmusic/zipline-asm` is the server in an otherwise empty image, built from `main` (`latest`)
and from each release (such as `2026.12.0`). The warning at the top applies.

> [!IMPORTANT]
> **Install `ffmpeg` on the host BEFORE you pull the image. The image does not contain it.**
> It has to be a **fully static** build, which you mount into the container. Your distribution's package
> (`apt-get install ffmpeg`) does **not** work there: it needs libraries the image does not have.
> Without `ffmpeg`, video thumbnails do not work; everything else does.

### 1. Install a static ffmpeg

This is [John Van Sickle's build](https://johnvansickle.com/ffmpeg/) (GPLv3), the version CI tests with.

```sh
f=ffmpeg-7.0.2-amd64-static.tar.xz
curl -fLO https://johnvansickle.com/ffmpeg/releases/$f || curl -fLO https://johnvansickle.com/ffmpeg/old-releases/$f
echo "abda8d77ce8309141f83ab8edf0596834087c52467f6badf376a6a2a4c87cf67  $f" | sha256sum -c - &&
  sudo mkdir -p /opt/ffmpeg-static &&
  sudo tar -xJf $f -C /opt/ffmpeg-static --strip-components=1 --no-same-owner
```

### 2. Pull the image and run it

While the package is private, log in first, with a GitHub token that has `read:packages`:
`docker login ghcr.io -u YOUR_GITHUB_USERNAME`.

```sh
docker pull ghcr.io/dgnvmusic/zipline-asm:latest
docker network create zipline-net
docker run -d --name zipline-pg --network zipline-net -e POSTGRES_PASSWORD=zipline \
  -v zipline-pg:/var/lib/postgresql/data postgres:16
for i in $(seq 60); do docker exec zipline-pg pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done

cat > zipline.env <<EOF
CORE_SECRET=$(head -c 48 /dev/urandom | base64 | tr -d '/+=\n')
DATABASE_URL=postgresql://postgres:zipline@zipline-pg:5432/zipline
EOF
chmod 600 zipline.env

docker run -d --name zipline --network zipline-net -p 127.0.0.1:3000:3000 --env-file zipline.env \
  --mount type=bind,src=/opt/ffmpeg-static/ffmpeg,dst=/usr/local/bin/ffmpeg,readonly \
  -v zipline-data:/data ghcr.io/dgnvmusic/zipline-asm:latest
curl -sS --retry 30 --retry-delay 1 --retry-all-errors http://127.0.0.1:3000/api/healthcheck; echo
```

Then open <http://127.0.0.1:3000> and create the administrator. Keep `zipline.env`: API tokens are
encrypted with `CORE_SECRET`.

- The `--mount` line is what gives the server its `ffmpeg`. Docker refuses to start the container if the
  file is missing.
- The server runs as uid 65532 and keeps its files in `/data`. A host directory mounted there has to
  belong to that user.
- There is no shell in the image, so check the healthcheck from outside.
- `zipline ctl` runs as `docker exec zipline /zipline ctl list-users`.

## Drop-in replacement for upstream Zipline

`zipline-asm` can take over the PostgreSQL database and `uploads/` directory of an existing
[Zipline](https://github.com/diced/zipline) v4 installation. These steps were tested against upstream
**4.8.5** installed with its `docker-compose.yml`. An installation newer than 4.8.5 has not been tried;
do not use one.

Read the warning at the top again. This is your real data and a joke server.

**What carries over** (tested): users and passwords, API tokens and therefore ShareX configs, files
(also password-protected ones), short URLs.

**What does not:**

- Login sessions. Everyone signs in again in the browser.
- Passkeys of type ML-DSA-44.
- Custom favicons in upstream's `./public` folder; the built-in ones are served.

Two-factor codes, other passkeys, OAuth links and S3 use upstream's formats, but were not part of this
switch-over test.

### 1. Back up

Build `zipline-asm` first ([step 1](#1-install-the-tools-and-build)). Then, in the folder with your
upstream `docker-compose.yml`:

```sh
export ZIPLINE_ASM="$HOME/zipline-asm"    # where you cloned and built it
docker compose stop zipline
docker compose exec -T postgresql pg_dump -U zipline -d zipline > zipline-backup.sql
sudo cp -a uploads uploads.backup
```

If you changed `POSTGRESQL_USER` or `POSTGRESQL_DB`, use your values instead of `zipline`, here and below.

### 2. Make the database reachable

Upstream's compose file does not publish PostgreSQL's port. Add it with an override file, on localhost
only (if you already have a `docker-compose.override.yml`, merge this into it):

```sh
cat > docker-compose.override.yml <<'EOF'
services:
  postgresql:
    ports:
      - '127.0.0.1:5432:5432'
EOF
docker compose up -d postgresql
for i in $(seq 60); do docker compose exec -T postgresql pg_isready -q -h 127.0.0.1 -U zipline && break; sleep 1; done
```

### 3. Take ownership of the files

Upstream's container writes files as `root`, readable by `root` alone. **Skip this and old files answer
404 and uploads fail with 500**, which looks exactly like losing everything.

```sh
sudo chown -R "$(id -u):$(id -g)" uploads
```

### 4. Write the environment

Start from your upstream `.env`, so `CORE_SECRET` and your other settings stay the same, and add three
lines. Later lines win.

```sh
cp .env zipline-asm.env
cat >> zipline-asm.env <<EOF

DATABASE_URL=postgresql://zipline:$(sed -n 's/^POSTGRESQL_PASSWORD=//p' .env)@127.0.0.1:5432/zipline
DATASOURCE_LOCAL_DIRECTORY=$PWD/uploads
CORE_TEMP_DIRECTORY=$PWD/uploads/.tmp
EOF
chmod 600 zipline-asm.env
```

- **`CORE_TEMP_DIRECTORY` is required here.** The database remembers the container's path
  (`/zipline/uploads/.tmp`), and without this line the server stops with `could not create a directory`.
- If your password has quotes around it in `.env`, or characters such as `@ : / ? # %`, write the
  `DATABASE_URL` line by hand with the password percent-encoded.
- The file is read by your shell, not by a dotenv library: quote values that contain spaces or `$`.
- If you use S3, `DATASOURCE_S3_REGION` must be set, and step 3 does not apply to the bucket.

### 5. Start it

From the upstream folder, so that `./themes` is found:

```sh
set -a; . ./zipline-asm.env; set +a
"$ZIPLINE_ASM/build/zipline"
```

It listens on port 3000 on every interface, as upstream does (`CORE_PORT`, `CORE_HOSTNAME`). Coming
from 4.8.5 the log says `database is up to date applied=0`. Point the same domain or reverse proxy at
it and ShareX keeps working unchanged. Open an old file's link to check.

A reverse proxy must buffer request bodies (nginx's default): requests sent with
`Transfer-Encoding: chunked` get a 501.

### Going back

Stop `zipline-asm`, then:

```sh
docker compose start zipline
```

Upstream runs as `root`, so it can read the files you now own, including new ones. This is safe when
the log said `applied=0`. If `zipline-asm` applied migrations (your upstream was older), restore
`zipline-backup.sql` before starting the old version.

## Configuration reference

### How settings are read

1. **Environment only**: the server, database and storage variables in the first three tables.
2. **Database settings with an environment override**: everything else lives in upstream's `Zipline`
   table and is edited in the dashboard. A variable, when set, wins over the table, and a change made in
   the dashboard to that setting has no effect while the variable is set.

Only `CORE_SECRET` and a database are required.

`NAME_FILE=/path` reads the value of `NAME` from a file, with surrounding whitespace trimmed, and wins
over `NAME`. It works for every variable except `PGSSLMODE`, `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`,
`PATH`, `ZIPLINE_NO_COLOR`, `ZIPLINE_GIT_SHA`, `ZIPLINE_GITHUB_TOKEN`, `ZIPLINE_GITHUB_API_URL` and
`ZIPLINE_OAUTH_TEST_URL`.

| Type | Accepted |
| --- | --- |
| boolean | exactly `true` or `false` |
| integer | digits only |
| string | anything; an empty string counts as a value |
| list | comma-separated; items are trimmed, empty ones dropped |
| size | a number, optionally with `kb`, `mb`, `gb`, `tb` or `pb` (powers of 1024): `100mb`, `1.5 GB`. A bare number is bytes |
| duration | a number with `ms`, `s`, `m`, `h`, `d`, `w` or `y` (or the long words): `30m`, `7 days`. A bare number is milliseconds |
| route | a path starting with `/`; lower-cased |
| JSON | a JSON document |

A value of the wrong type is logged (`ignoring invalid value`) and skipped. Values are not checked
further: the ranges and choices noted below are what the dashboard allows.

### Server

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `CORE_SECRET` | string | **required** | At least 32 characters. Keep it: tokens and sessions depend on it |
| `CORE_PORT` | integer | `3000` | 1 to 65535. A non-number is ignored with a warning; `0` or too large stops the server |
| `CORE_HOSTNAME` | string | `0.0.0.0` | An IPv4 address or `localhost`. No IPv6 |
| `ZIPLINE_WORKERS` | integer | `16` | New in this rewrite. 1 to 256 worker processes |

### Database

Set `DATABASE_URL`, **or** all five `DATABASE_` parts. One of the two is required.

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `DATABASE_URL` | string | | `postgresql://user:password@host:port/database` (or `postgres://`). Percent-encode special characters. Port 5432 if left out; database named after the user if left out. Query: `sslmode`, `ssl`, `sslrootcert`, `uselibpqcompat`; `sslcert` and `sslkey` are refused |
| `DATABASE_USERNAME` | string | | Used only without `DATABASE_URL` |
| `DATABASE_PASSWORD` | string | | |
| `DATABASE_HOST` | string | | Host name or IPv4 address |
| `DATABASE_PORT` | integer | | 1 to 65535. No default in this form |
| `DATABASE_NAME` | string | | |
| `PGSSLMODE` | string | no TLS | Used when the URL says nothing about TLS. `prefer`, `require`, `verify-ca`, `verify-full`: TLS with full verification; `no-verify`: TLS without |
| `SSL_CERT_FILE` | path | system's | PEM file of trusted roots, replacing the system's (for all outgoing TLS) |
| `NODE_EXTRA_CA_CERTS` | path | | PEM file of roots to trust in addition |

Database TLS is 1.3 only.

### Storage

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `DATASOURCE_TYPE` | string | `local` | `local` or `s3`. Anything else stops the server |
| `DATASOURCE_LOCAL_DIRECTORY` | path | `./uploads` | Relative to the directory the server is started in |
| `DATASOURCE_S3_BUCKET` | string | **required for s3** | |
| `DATASOURCE_S3_ACCESS_KEY_ID` | string | **required for s3** | |
| `DATASOURCE_S3_SECRET_ACCESS_KEY` | string | **required for s3** | |
| `DATASOURCE_S3_REGION` | string | **required for s3** | There is no default; upstream requires it too |
| `DATASOURCE_S3_ENDPOINT` | string | AWS | For a server other than AWS, e.g. `https://s3.example.com` |
| `DATASOURCE_S3_FORCE_PATH_STYLE` | boolean | `false` | Only `true` turns it on |
| `DATASOURCE_S3_SUBDIRECTORY` | string | | Prefix inside the bucket |

The bucket is checked at startup; one that cannot be used stops the server.

### Programs, logging, versions

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `FFMPEG_PATH` | path | found on `PATH` | The `ffmpeg` to run, which you install yourself. The Docker image sets `/usr/local/bin/ffmpeg`, where you [mount it](#docker-image) |
| `PATH` | list (`:`) | | Searched for `ffmpeg` |
| `ZIPLINE_NO_COLOR` | string | | Any non-empty value turns log colour off. Colour is only used on a terminal |
| `ZIPLINE_GITHUB_TOKEN` | string | | Sent with the version check |
| `ZIPLINE_GIT_SHA` | string | `unknown` | Reported by the version check |
| `ZIPLINE_OUTPUT_OPENAPI` | boolean | `false` | `true`: write `./openapi.json` and exit |
| `ZIPLINE_GITHUB_API_URL` | string | GitHub | For the tests only |
| `ZIPLINE_OAUTH_TEST_URL` | string | | For the tests only: redirects the OAuth providers. **Do not set it** |
| `ZIPLINE_NO_DATABASE` | string | | For the tests only: `1` starts without a database |

### Database settings and their overrides

The default is what a new database gets. "none" means unset.

#### Core

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `CORE_RETURN_HTTPS_URLS` | boolean | `false` | Return `https://` addresses |
| `CORE_DEFAULT_DOMAIN` | string | none | Domain used in returned addresses |
| `CORE_TEMP_DIRECTORY` | path | `<start directory>/uploads/.tmp` | The absolute path is saved in the database at first start and stays when you move the installation |
| `CORE_TRUST_PROXY` | boolean | `false` | Used by rate limits only: take the client's address from the proxy |
| `CORE_TRUSTED_PROXIES` | list | none | IPv4 addresses or CIDR ranges |
| `DOMAINS` | list | none | Other domains that can be chosen for addresses |

#### Files and short URLs

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `FILES_ROUTE` | route | `/u` | Must differ from `URLS_ROUTE` unless both are `/` |
| `FILES_LENGTH` | integer | `6` | Length of random names (1 to 64) |
| `FILES_DEFAULT_FORMAT` | string | `random` | `random`, `date`, `uuid`, `name`, `gfycat`, `random-words` |
| `FILES_DEFAULT_DATE_FORMAT` | string | `YYYY-MM-DD_HH:mm:ss` | For `date` names, in UTC |
| `FILES_RANDOM_WORDS_NUM_ADJECTIVES` | integer | `2` | 1 to 20 |
| `FILES_RANDOM_WORDS_SEPARATOR` | string | `-` | |
| `FILES_MAX_FILE_SIZE` | size | `100mb` | |
| `FILES_MAX_FILES_PER_UPLOAD` | integer | `1000` | |
| `FILES_DEFAULT_EXPIRATION` | duration | none | |
| `FILES_MAX_EXPIRATION` | duration | none | |
| `FILES_DISABLED_TYPES` | list | none | MIME types |
| `FILES_DISABLED_TYPES_DEFAULT` | string | none | Store a disabled type as this type instead of refusing it |
| `FILES_DISABLED_EXTENSIONS` | list | none | Without the dot |
| `FILES_ASSUME_MIMETYPES` | boolean | `false` | Take the type from the extension |
| `FILES_REMOVE_GPS_METADATA` | boolean | `false` | Strips EXIF, GPS, XMP, IPTC and comments from pictures. See [Troubleshooting](#troubleshooting) about the warning it logs |
| `FILES_DEFAULT_COMPRESSION_FORMAT` | string | `jpg` | `jpg`, `jpeg`, `png`, `webp`, `jxl` |
| `FILES_EXTENSIONLESS_URLS` | boolean | `false` | |
| `URLS_ROUTE` | route | `/go` | |
| `URLS_LENGTH` | integer | `6` | 1 to 64 |
| `FILE_REQUESTS_ROUTE` | string | `/request` | One path segment |

#### Chunked uploads and tasks

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `CHUNKS_ENABLED` | boolean | `true` | |
| `CHUNKS_MAX` | size | `95mb` | Larger files are sent in chunks |
| `CHUNKS_SIZE` | size | `25mb` | Size of a chunk |
| `TASKS_DELETE_INTERVAL` | duration | `30m` | Delete expired files |
| `TASKS_MAX_VIEWS_INTERVAL` | duration | `30m` | Delete files and URLs at their view limit |
| `TASKS_CLEAR_INVITES_INTERVAL` | duration | `30m` | |
| `TASKS_THUMBNAILS_INTERVAL` | duration | `30m` | |
| `TASKS_CLEAN_THUMBNAILS_INTERVAL` | duration | `1d` | |
| `TASKS_METRICS_INTERVAL` | duration | `30m` | |

#### Features

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `FEATURES_IMAGE_COMPRESSION` | boolean | `true` | Accepted and stored. Upload headers that ask for compression are honoured either way |
| `FEATURES_ROBOTS_TXT` | boolean | `true` | |
| `FEATURES_HEALTHCHECK` | boolean | `true` | `/api/healthcheck` |
| `FEATURES_USER_REGISTRATION` | boolean | `false` | |
| `FEATURES_OAUTH_REGISTRATION` | boolean | `false` | |
| `FEATURES_DELETE_ON_MAX_VIEWS` | boolean | `true` | |
| `FEATURES_FILE_REQUESTS` | boolean | `true` | |
| `FEATURES_THUMBNAILS_ENABLED` | boolean | `true` | Needs `ffmpeg`, [installed by you](#system-requirements) |
| `FEATURES_THUMBNAILS_NUM_THREADS` | integer | `4` | Accepted, no effect: one process makes thumbnails |
| `FEATURES_THUMBNAILS_FORMAT` | string | `jpg` | `jpg`, `png`, `webp` |
| `FEATURES_THUMBNAILS_INSTANTANEOUS` | boolean | `false` | |
| `FEATURES_METRICS_ENABLED` | boolean | `true` | |
| `FEATURES_METRICS_ADMIN_ONLY` | boolean | `false` | |
| `FEATURES_METRICS_SHOW_USER_SPECIFIC` | boolean | `true` | |
| `FEATURES_VERSION_CHECKING` | boolean | `true` | |
| `INVITES_ENABLED` | boolean | `true` | |
| `INVITES_LENGTH` | integer | `6` | 1 to 64 |

#### Website and PWA

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `WEBSITE_TITLE` | string | `Zipline` | |
| `WEBSITE_TITLE_LOGO` | string | none | URL |
| `WEBSITE_EXTERNAL_LINKS` | JSON | GitHub and Documentation | `[{"name":"..","url":".."}]` |
| `WEBSITE_LOGIN_BACKGROUND` | string | none | URL |
| `WEBSITE_LOGIN_BACKGROUND_BLUR` | boolean | `true` | |
| `WEBSITE_DEFAULT_AVATAR` | path | none | A picture file |
| `WEBSITE_TOS` | path | none | A `.md` file |
| `WEBSITE_THEME_DEFAULT` | string | `system` | `system` or a theme id |
| `WEBSITE_THEME_DARK` | string | `builtin:dark_gray` | |
| `WEBSITE_THEME_LIGHT` | string | `builtin:light_gray` | |
| `PWA_ENABLED` | boolean | `false` | |
| `PWA_TITLE` | string | `Zipline` | |
| `PWA_SHORT_NAME` | string | `Zipline` | |
| `PWA_DESCRIPTION` | string | `Zipline` | |
| `PWA_THEME_COLOR` | string | `#000000` | |
| `PWA_BACKGROUND_COLOR` | string | `#000000` | |

#### Sign-in

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `MFA_TOTP_ENABLED` | boolean | `false` | |
| `MFA_TOTP_ISSUER` | string | `Zipline` | |
| `MFA_PASSKEYS_ENABLED` | boolean | `false` | |
| `MFA_PASSKEYS_RP_ID` | string | none | e.g. `zipline.example.com` |
| `MFA_PASSKEYS_ORIGIN` | string | none | e.g. `https://zipline.example.com` |
| `OAUTH_BYPASS_LOCAL_LOGIN` | boolean | `false` | |
| `OAUTH_LOGIN_ONLY` | boolean | `false` | |
| `OAUTH_DISCORD_CLIENT_ID` | string | none | |
| `OAUTH_DISCORD_CLIENT_SECRET` | string | none | |
| `OAUTH_DISCORD_REDIRECT_URI` | string | none | Ends in `/api/auth/oauth/discord` |
| `OAUTH_DISCORD_ALLOWED_IDS` | list | none | |
| `OAUTH_DISCORD_DENIED_IDS` | list | none | |
| `OAUTH_GOOGLE_CLIENT_ID` | string | none | |
| `OAUTH_GOOGLE_CLIENT_SECRET` | string | none | |
| `OAUTH_GOOGLE_REDIRECT_URI` | string | none | Ends in `/api/auth/oauth/google` |
| `OAUTH_GITHUB_CLIENT_ID` | string | none | |
| `OAUTH_GITHUB_CLIENT_SECRET` | string | none | |
| `OAUTH_GITHUB_REDIRECT_URI` | string | none | Ends in `/api/auth/oauth/github` |
| `OAUTH_OIDC_CLIENT_ID` | string | none | |
| `OAUTH_OIDC_CLIENT_SECRET` | string | none | |
| `OAUTH_OIDC_AUTHORIZE_URL` | string | none | |
| `OAUTH_OIDC_TOKEN_URL` | string | none | |
| `OAUTH_OIDC_USERINFO_URL` | string | none | |
| `OAUTH_OIDC_END_SESSION_URL` | string | none | |
| `OAUTH_OIDC_REDIRECT_URI` | string | none | Ends in `/api/auth/oauth/oidc` |

#### Rate limits

| Variable | Type | Default | Notes |
| --- | --- | --- | --- |
| `RATELIMIT_ENABLED` | boolean | `true` | |
| `RATELIMIT_MAX` | integer | `10` | Requests per window |
| `RATELIMIT_WINDOW` | integer | none (60000) | Milliseconds |
| `RATELIMIT_ADMIN_BYPASS` | boolean | `true` | |
| `RATELIMIT_ALLOW_LIST` | list | none | Keys of the form `<user id or address>-<route>-POST` |

#### Webhooks

All are unset by default.

| Variable | Type | Notes |
| --- | --- | --- |
| `HTTP_WEBHOOK_ON_UPLOAD` | string | URL |
| `HTTP_WEBHOOK_ON_SHORTEN` | string | URL |
| `HTTP_WEBHOOK_ON_FILE_REQUEST` | string | URL |
| `DISCORD_WEBHOOK_URL` | string | Used by events without their own |
| `DISCORD_USERNAME` | string | |
| `DISCORD_AVATAR_URL` | string | |
| `DISCORD_ON_UPLOAD_WEBHOOK_URL` | string | |
| `DISCORD_ON_UPLOAD_USERNAME` | string | |
| `DISCORD_ON_UPLOAD_AVATAR_URL` | string | |
| `DISCORD_ON_UPLOAD_CONTENT` | string | Text with `{file.name}`-style fields |
| `DISCORD_ON_UPLOAD_EMBED` | JSON | |
| `DISCORD_ON_SHORTEN_WEBHOOK_URL` | string | |
| `DISCORD_ON_SHORTEN_USERNAME` | string | |
| `DISCORD_ON_SHORTEN_AVATAR_URL` | string | |
| `DISCORD_ON_SHORTEN_CONTENT` | string | |
| `DISCORD_ON_SHORTEN_EMBED` | JSON | |
| `DISCORD_ON_FILE_REQUEST_WEBHOOK_URL` | string | |
| `DISCORD_ON_FILE_REQUEST_USERNAME` | string | |
| `DISCORD_ON_FILE_REQUEST_AVATAR_URL` | string | |
| `DISCORD_ON_FILE_REQUEST_CONTENT` | string | |
| `DISCORD_ON_FILE_REQUEST_EMBED` | JSON | |

A server export (`/api/server/export`) includes every environment variable of the server process,
secrets too. Treat the file accordingly.

## `zipline ctl` reference

```
zipline ctl <command>
```

`ctl` talks to the database directly, so it works whether or not the server is running. It needs the
same environment as the server (`CORE_SECRET` and the database at least), and it does not migrate: start
the server once first. Exit status is 0 on success and 1 on failure or bad usage.

`ctl` must be the first argument. Any other first argument, `--help` included, is ignored and starts the
server.

```console
$ ./build/zipline ctl
Usage: zipline ctl <command>
  read-config [-f]                               the configuration as JSON, as the server sees it
  list-users [-f] [-e key...] [-i user_id]       all users; -e list shows the extra keys
  set-user -i <user_id> <property> <value>       username, password, role, avatar, token or totpSecret
  import-dir [-i user_id] [-f folder_id] [--skip-db] [--skip-ds] <directory>
  export-config [-y] [-d]                        the settings as environment variables
```

### `read-config`

Prints the effective configuration as one line of JSON.

| Flag | Meaning |
| --- | --- |
| `-f`, `--format` | Indented |

**The output contains `CORE_SECRET` and the database password.** `datasource` always reads `local`,
also when S3 is configured.

```console
$ ./build/zipline ctl read-config -f
{
  "mfa": {
    "totp": {
      "issuer": "Zipline",
      "enabled": false
    },
  ...
```

### `list-users`

| Flag | Meaning |
| --- | --- |
| `-f`, `--format` | Indented |
| `-i`, `--id <user_id>` | One user |
| `-e`, `--extra <key>...` | More fields. `-e list` prints the possible keys |

```console
$ ./build/zipline ctl list-users
[{"id":"ysxcln598uebljys92e8o98b","role":"SUPERADMIN","username":"administrator","createdAt":"2026-12-25T20:41:10.543Z","updatedAt":"2026-12-25T20:41:10.543Z"}]

$ ./build/zipline ctl list-users -e list
Listing possible keys:
id
username
createdAt
updatedAt
role
view
avatar
quickLinks
sessions
oauthProviders
totpEnabled
passkeys
quota

$ ./build/zipline ctl list-users -f -i ysxcln598uebljys92e8o98b -e totpEnabled quota
[
  {
    "id": "ysxcln598uebljys92e8o98b",
    "role": "SUPERADMIN",
    "quota": null,
    "username": "administrator",
    "createdAt": "2026-12-25T20:41:10.543Z",
    "updatedAt": "2026-12-25T20:41:10.543Z",
    "totpEnabled": false
  }
]
```

### `set-user`

```
zipline ctl set-user -i <user_id> <property> <value>
```

| Property | Value |
| --- | --- |
| `username` | The new name |
| `password` | The new password; it is hashed, and the user's sessions are ended |
| `role` | `USER`, `ADMIN` or `SUPERADMIN`, in any case |
| `avatar` | Stored as given |
| `token` | The secret behind the API token, stored as given. Clients need the new token from `/api/user/token` |
| `totpSecret` | Base32 secret; turns two-factor codes on for the user |

`true` and `false` are refused as values, except for `password`.

```console
$ ./build/zipline ctl set-user -i ysxcln598uebljys92e8o98b password 'another long one'
updated user(ysxcln598uebljys92e8o98b) -> password = *********

$ ./build/zipline ctl set-user -i ysxcln598uebljys92e8o98b role superadmin
updated user(ysxcln598uebljys92e8o98b) -> role = SUPERADMIN

$ ./build/zipline ctl set-user -i ysxcln598uebljys92e8o98b role boss
Invalid role: boss
```

Other failures: `User not found`, `Unsupported field: <name>`.

A password given on the command line is visible in your shell history and to other users in `ps`.

### `import-dir`

Adds the files of a directory to the server: rows in the database, and copies in the storage.

| Flag | Meaning |
| --- | --- |
| `-i`, `--id <user_id>` | Owner. Default: the super administrator named `administrator`, else the oldest super administrator |
| `-f`, `--folder <folder_id>` | A folder of that owner |
| `--skip-db` | Copy only |
| `--skip-ds` | Database only |

Only regular files directly in the directory are taken: no subdirectories, no names starting with
`.thumbnail`, no names over 255 bytes or not UTF-8. The originals stay. Existing files are never
replaced: a copy that fails stops the import and removes the rows of the files not yet copied.

```console
$ ./build/zipline ctl import-dir /tmp/imp
Inserted 2 files into the database.
Uploading a.txt (6 B)...
Uploaded a.txt in 0ms (6 B) 1/2 6 B/2.86 MB 5.86 KB/s
Uploading b.png (2.86 MB)...
Uploaded b.png in 2ms (2.86 MB) 2/2 2.86 MB/2.86 MB 1.4 GB/s
Done importing 2 files.
```

Failures: `Not a directory: <path>`, `Folder not found: <id>`,
`A file name is already in use. No files imported.`, `Could not copy a file into the datasource:`.

### `export-config`

Prints the database's settings as environment variables.

| Flag | Meaning |
| --- | --- |
| `-y`, `--yml` | Each line starts with a dash and a space, for a compose file |
| `-d`, `--show-defaults` | Include settings at their default |

Without `-d` it prints what differs from upstream's built-in defaults. A new database differs from
those in a few places, so it is not empty on a fresh install.

```console
$ ./build/zipline ctl export-config -y
- TASKS_DELETE_INTERVAL="30m"
- TASKS_CLEAR_INVITES_INTERVAL="30m"
- TASKS_MAX_VIEWS_INTERVAL="30m"
...
```

## How this madness works

**One file.** About 130,000 lines of NASM, linked statically with `ld`. Migrations, templates, themes,
translations, word lists and icons are embedded in the binary.

**Processes.** A master owns the listening socket and forks `ZIPLINE_WORKERS` workers (16) plus one
process for scheduled tasks and thumbnails. Workers use plain blocking I/O, one connection at a time.
The master takes signals synchronously, so there are no signal handlers. A worker that crashes is
replaced; its neighbours carry on. Webhooks are sent from a short-lived forked process.

**Memory.** There is no `malloc`. Each worker has a bump-allocated arena with an inaccessible guard
page on both sides, reset for every request. Its 32 MiB are only address space until touched. Running
off the end faults instead of corrupting something else.

**Shared state.** Before forking, the master maps anonymous shared memory for what workers must agree
on: the settings generation, rate limits, view de-duplication, chunked uploads, two-factor challenges
and thumbnail requests. A settings change bumps a counter with `lock inc`, and each worker reloads
before its next request. Tables that need a lock use small spinlocks (`xchg` and `pause`). No futexes,
no threads.

**TLS 1.3, by hand.** For outgoing connections only: database, webhooks, OAuth, S3 and the version
check. X25519 or P-256, ChaCha20-Poly1305 or AES-256-GCM, with its own X.509 verification. The server
speaks plain HTTP/1.1; put a reverse proxy in front for HTTPS.

**Database.** Its own PostgreSQL protocol 3 client with SCRAM-SHA-256. Values travel as bound
parameters.

**Codecs, no libraries.** Metadata removal, DEFLATE, PNG, JPEG, GIF, TIFF, WebP, a JPEG XL encoder and
AVIF/AV1 decoders, all in assembly. Each job runs in a forked child under seccomp's strict mode (it can
read, write and exit, nothing else) with limits on pixels, memory and processor time. `ffmpeg`, used for
video thumbnails only, is the one outside program.

More for the brave: [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md).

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
- Favicons in a `./public` folder are not served; the built-in ones are.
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

- Video thumbnails need `ffmpeg` (on `PATH`, or named by `FFMPEG_PATH`), as upstream's do. Install it
  before you start: neither the releases nor the [Docker image](#docker-image) include it. Pictures need
  no other program.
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

## Troubleshooting

| What you see | Why, and what to do |
| --- | --- |
| `section-crossing relocation` errors from `make` | Newer NASM: see [Newer NASM](#newer-nasm) |
| `cannot find ffmpeg executable` in the log, or videos without thumbnails | `ffmpeg` is not installed, or in Docker not mounted: see [System requirements](#system-requirements) and [Docker image](#docker-image). Restart the server or recreate the container afterwards |
| `Illegal instruction` | The CPU lacks AVX2, AES-NI or PCLMULQDQ |
| `no database configured` | The environment is not loaded: `set -a; . ./.env; set +a` |
| `CORE_SECRET must be set, at least 32 characters long` | As it says |
| `the server asks for an authentication method that is not supported` | The role's password is stored as `md5`. Set `password_encryption = scram-sha-256` and set the password again |
| `could not create a directory` | `CORE_TEMP_DIRECTORY` or `DATASOURCE_LOCAL_DIRECTORY` cannot be made. A path saved by another installation is overridden with the variable |
| Old files 404, uploads 500 | The files belong to another user: [take ownership](#3-take-ownership-of-the-files) |
| `429 Rate limit exceeded` | Some routes, login among them, are rate limited. Wait the seconds it says |
| `filesRemoveGpsMetadata is on but GPS removal is not implemented yet` | **A wrong, outdated warning.** Metadata is removed |
| `import-dir` fails with `Could not copy a file into the datasource:` and no name | A known bug: the name is not printed. It is the last `Uploading` line: usually a file of that name already exists |

## Tests

`make test` runs them all. What each needs, and how to run one alone, is in
[docs/CONTRIBUTING.md](docs/CONTRIBUTING.md#tests).

## Credits

Zipline is by [diced](https://github.com/diced) and contributors, under the MIT licence
([LICENSE](LICENSE)). The AV1 decoder follows the
[AV1 Bitstream & Decoding Process Specification](https://github.com/AOMediaCodec/av1-spec) of the
Alliance for Open Media, and its constant tables are generated from it by `scripts/av1_tables.py`.
