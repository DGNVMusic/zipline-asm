# zipline-asm

[Zipline](https://github.com/diced/zipline), a ShareX / file upload server, rewritten in x86-64
assembly. No libc, no libraries, only raw Linux system calls. It is a proof of concept and a joke.

> **Do not expose this to the internet or point it at a database you care about.** It is a
> hand-written network server in assembly.

## Status

Phases 0 and 1 of [PLAN.md](PLAN.md) are done. **It cannot upload files yet.**

| Works | Route or feature |
| --- | --- |
| Healthcheck | `GET /api/healthcheck` (no database check yet: it always passes) |
| robots.txt | `GET /robots.txt` |
| 404 | Upstream's JSON shape under `/api/`, plain text elsewhere |
| Server | HTTP/1.1 with keep-alive and pipelining, pre-forked workers that are replaced if they die |

Known differences from upstream so far:

- IPv4 only; no IPv6 or Unix socket for `CORE_HOSTNAME`.
- No CORS headers or `OPTIONS` preflight.
- Request bodies are discarded and close the connection. Chunked requests get a 501.
- Log timestamps are UTC, not local time.
- Each worker serves one connection at a time, so idle keep-alive connections can delay new ones by
  up to 5 seconds when all workers are taken. Put a reverse proxy in front.

## Build and run

Needs Linux on x86-64, `nasm`, `ld` and `make`. The tests also need Python 3 and `binutils`.

```sh
make
./build/zipline
curl http://127.0.0.1:3000/api/healthcheck
```

```sh
make test
```

## Settings

Names match upstream, including the `NAME_FILE` form that reads the value from a file.

| Variable | Default | Notes |
| --- | --- | --- |
| `CORE_PORT` | `3000` | |
| `CORE_HOSTNAME` | `0.0.0.0` | IPv4 address or `localhost` |
| `FEATURES_HEALTHCHECK` | `true` | |
| `FEATURES_ROBOTS_TXT` | `true` | |
| `ZIPLINE_WORKERS` | `16` | New in this rewrite, 1 to 256 |
| `ZIPLINE_NO_COLOR` | | Any value turns log colour off |

## Layout

```
include/    system call numbers, macros, structs
src/core/   strings, arena, time, logging, environment, settings
src/net/    listening socket, HTTP parser, responses, connection loop
src/app/    routes, master and worker processes
tests/      assembly unit tests, Python end-to-end tests, purity check
```

## Credits

Zipline is by [diced](https://github.com/diced) and contributors, under the MIT licence
([LICENSE](LICENSE)).
