# zipline-asm

[Zipline](https://github.com/diced/zipline), a ShareX / file upload server, rewritten in x86-64
assembly. No libc, no libraries, only raw Linux system calls. It is a proof of concept and a joke.

> **Do not expose this to the internet or point it at a database you care about.** It is a
> hand-written network server in assembly.

## Status

Phases 0 to 4 of [PLAN.md](PLAN.md) are done: **ShareX and curl can upload and download.** There is no
dashboard yet, so accounts are set up with `curl`.

| Works | Routes |
| --- | --- |
| First setup, login with password (and TOTP for accounts that already have it), logout | `/api/setup`, `/api/auth/login`, `/api/auth/logout` |
| Current user, API token, sessions | `/api/user`, `/api/user/token`, `/api/user/sessions` |
| Uploads with upstream's `x-zipline-*` headers and quotas | `POST /api/upload` |
| Downloads with ranges, passwords, expiry and view limits | `/raw/:id`, `/u/:id`, `/r/:id` |
| Short URLs with vanity names, passwords and view limits | `/api/user/urls`, `/go/:id` |
| Password forms for protected files and URLs | `/view/:id`, `/view/url/:id` |
| Healthcheck and robots.txt | `/api/healthcheck`, `/robots.txt` |

It runs on upstream's database: it creates it if needed and applies upstream's migrations, adopting a
Prisma-era database as upstream does. Password hashes, API tokens and encrypted values are in
upstream's formats.

It has had no security review. Keys and passwords are not wiped from memory after use. **There are no
rate limits, so nothing slows down password guessing.**

## Known differences from upstream

Not built yet:

- The dashboard, and everything only it uses: other users, folders, tags, invites, statistics, file
  management and changing settings.
- Thumbnails, image compression, GPS removal (uploads keep their metadata), chunked uploads, file
  requests, webhooks, S3, OAuth, passkeys, Discord component layouts.
- File pages: `/view` only asks for a password or links to the file.
- Rate limits, scheduled clean-up (expired files are removed when someone asks for them).

Different on purpose, or simpler:

- A file over the size limit is refused with `E5001` and the limit. Upstream answers "no files".
- Invalid request bodies get `E1000` without upstream's list of issues.
- Login cookies are this server's own format, so users sign in again when switching.
- The client name of a session comes from a much shorter list of browsers.
- Random-word file names use the whole word list, and date names are in UTC.
- Pages that are not found answer in plain text outside `/api/`.
- Views are de-duplicated by the address of the connection, so behind a reverse proxy by the proxy's.
  `CORE_TRUST_PROXY` is not supported.

Server and database:

- IPv4 only; no IPv6 or Unix socket for `CORE_HOSTNAME`.
- The database host must be an IPv4 address or `localhost`. There is no DNS client yet, so a Docker
  Compose service name does not work.
- Database connections are not encrypted, and `sslmode=require` and stricter are refused. Passwords
  are checked with SCRAM-SHA-256 or sent in clear if the server asks; `md5` is not supported.
- Settings are read once at start-up.
- No CORS headers or `OPTIONS` preflight.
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

### First user, token, upload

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

### ShareX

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
  postgres:16` first) and are skipped without it.
- The differential tests compare crypto and JSON with Node, and run upstream next to the rewrite to
  compare their answers to the same requests. They need `node` and the original with its
  dependencies installed (`UPSTREAM=../zipline` by default), and are skipped otherwise.

## Settings

Names match upstream, including the `NAME_FILE` form that reads the value from a file.

| Variable | Default | Notes |
| --- | --- | --- |
| `CORE_SECRET` | | Required, at least 32 characters |
| `DATABASE_URL` | | `postgresql://user:password@host:port/database` |
| `DATABASE_USERNAME`, `_PASSWORD`, `_HOST`, `_PORT`, `_NAME` | | All five, instead of `DATABASE_URL` |
| `CORE_PORT` | `3000` | |
| `CORE_HOSTNAME` | `0.0.0.0` | IPv4 address or `localhost` |
| `DATASOURCE_TYPE` | `local` | Only `local` |
| `DATASOURCE_LOCAL_DIRECTORY` | `./uploads` | |
| `ZIPLINE_WORKERS` | `16` | New in this rewrite, 1 to 256 |
| `ZIPLINE_NO_COLOR` | | Any value turns log colour off |

The upload, URL and feature settings that upstream keeps in its database (`FILES_*`, `URLS_*`,
`CORE_RETURN_HTTPS_URLS`, `CORE_DEFAULT_DOMAIN`, `CORE_TEMP_DIRECTORY`, `FEATURES_ROBOTS_TXT`,
`FEATURES_HEALTHCHECK`, `FEATURES_DELETE_ON_MAX_VIEWS`) are read from the same table, and the same
variables override them.

## Layout

```
include/    system call numbers, macros, structs
src/core/   strings, text, JSON, arena, time, logging, environment, settings
src/db/     PostgreSQL protocol, SCRAM, migrations
src/crypto/ hashes, HMAC, AES-GCM, argon2id, hex and base64, randomness
src/net/    listening socket, HTTP parser, multipart, responses, connection loop
src/app/    routes, accounts, uploads, file serving, short URLs, master and worker processes
assets/     upstream's migrations, type and word lists, embedded in the binary
tests/      assembly unit tests, end-to-end, differential and database tests, purity check
```

## Credits

Zipline is by [diced](https://github.com/diced) and contributors, under the MIT licence
([LICENSE](LICENSE)).
