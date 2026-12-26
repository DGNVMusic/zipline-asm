# Security Audit — zipline-asm

An independent security review of the NASM x86-64 rewrite of Zipline (a
ShareX-style upload server). Method: close reading of the security-critical
source, plus a live server backed by a real PostgreSQL to reproduce the top
finding. Findings below distinguish **reproduced** from **read-only**.

## Score: 68 / 100

A remarkably disciplined codebase for raw assembly — strict parsers,
constant-time comparisons, bounded builders, careful ownership checks, a
seccomp-sandboxed media child. But it ships one remotely triggerable,
unauthenticated crash that was reproduced into a working DoS, plus several
availability weaknesses inherent to its blocking-worker model. The score
reflects strong confidentiality/integrity engineering dragged down by
availability.

---

## HIGH

### H1 — Pre-auth worker crash → remote DoS (REPRODUCED)

`read_json` accepts a 1 MiB body (`src/app/http.asm:770`). `json_parse`
allocates one 56-byte node per token (`src/core/json.asm:106-109`,
`include/structs.inc:28`), so a body like `[0,0,…,0]` (~524k elements ≈ 29 MB
of nodes) overruns the 32 MiB request arena and returns `-ENOMEM`. The
`.too_large` handler then calls `plain_error` → `sb_new` → `ralloc`, and
`ralloc` on an exhausted arena executes **`ud2`** (`src/app/runtime.asm:421`),
killing the worker with SIGILL.

Because `endpoint_run` validates the body **before** the caller is
authenticated or rate-limited — "the body is checked before the caller is, as
upstream does" (`src/app/endpoint.asm:879-902`, rate at `:927`) — and
`api_login`/`api_setup` call `read_json` before their `RATE` check
(`src/app/api_auth.asm:408` vs `:428`), this is reachable with no credentials.

Reproduced live: workers died with `signal=4` on `/api/auth/login`,
`/api/setup`, `/api/auth/register`, `/api/user/folders`; the kernel logged
`trap invalid opcode ip:40a3f5` = `ralloc.full`. The master respawns fast, so a
single request is survivable — but under a sustained flood (24 concurrent
senders) legitimate availability collapsed to **3 successes / 1 failure over
6 s with >1 s latency and 232 worker deaths**. A trivial, unauthenticated,
remote DoS.

**Fix:** rate-limit/authenticate before parsing the body; make the
arena-exhaustion error path allocation-free (reserve a static error buffer)
instead of trapping.

---

## MEDIUM

### M1 — Blocking-worker exhaustion / slowloris (read-only)

16 blocking workers by default, one connection each, generous per-phase
timeouts and unlimited keep-alive (`src/app/server.asm`, `src/net/conn.asm`).
~16 slow clients can hold the server. Compounds H1.

### M2 — Long synchronous work holds a worker (read-only)

`api_export_create` builds a user's entire ZIP inside the request (its own
comment notes it "holds that worker so long"); OAuth callbacks do synchronous
token + profile + avatar fetches with 30 s timeouts and up to 20 redirects.
Each ties up one of 16 workers.

### M3 — Login username enumeration by timing (REPRODUCED by code path)

`.unknown` (unknown user, or null password hash) returns error `1044` **without**
running argon2 (`src/app/api_auth.asm:514-516`), whereas a wrong password calls
`password_verify` first (`:453`) — argon2id at 64 MiB. The time difference is a
reliable oracle. Login limiting is per-IP only (7/10 s), no per-account
lockout, and skipped entirely if rate-limiting is disabled.

### M4 — TOTP replay window (read-only)

Codes are accepted across the ±step window with no single-use tracking
(`src/app/api_auth.asm:294-`), so a code is replayable for its validity period.
(Passkey counters *are* checked against regression — good.)

---

## LOW

- **L1** — File-request/export access token accepted in the query string
  (`?token=`), which leaks via logs/referrers.
- **L2** — `GET /api/auth/logout` is state-changing via GET.
- **L3** — Session/OAuth cookies are `Secure` only when `st_return_https` is
  set; otherwise sent over plain HTTP.
- **L4** — Export ZIPs created mode `0o644` in a shared temp dir (readable by
  other local users); `O_EXCL`, so not an overwrite risk.
- **L5** — OAuth access/refresh and API tokens stored in plaintext in the DB
  (upstream-compatible, but at rest).
- **L6** — Avatar/webhook fetches follow up to 20 redirects; SSRF depends on
  whether `client/dial` blocks private ranges (not confirmed) — OIDC picture
  fetch is correctly origin-locked with no redirects.
- **L7** — OAuth PKCE only for OIDC, not Discord/GitHub/Google (state nonce is
  cookie-bound for all).
- **L8** — Tag names globally unique and registration reveals taken usernames
  (both enumeration, upstream behaviour).
- **L9** — `'changethis'` secret check is dead code — the literal is defined but
  never compared (`src/app/runtime.asm:332`); harmless, since the 32-char
  minimum IS enforced (`src/app/runtime.asm:1055`) and `'changethis'` is shorter
  than that.
- **L10** — Non-PIE `EXEC` binary, no stack canaries; a worker killed holding a
  shared spinlock would deadlock peers.

---

## Notable positives

Strict HTTP parser with CR/LF/NUL filtering in response headers; extended-query
SQL everywhere (no string concatenation) with constant SQL text; AES-256-GCM
with full tags on all cookie/token classes; argon2id 64 MiB with constant-time
compare; media jobs in a forked child under `SECCOMP_MODE_STRICT` +
`NO_NEW_PRIVS` + `RLIMIT_AS`/`RLIMIT_CPU` (`src/media/core.asm:206-214`); TLS 1.3
client with full chain/SAN/EKU/name-constraint/path-length checks and
CertificateVerify + Finished; RSA verify enforces a 2048-bit minimum
(`src/crypto/rsa.asm`); WebAuthn verification mirrors `@simplewebauthn` (UP/UV
required, counter-regression rejected, attestation subject/AAGUID checks);
ownership and role checks consistently enforced; `/raw` served with
`content-security-policy: sandbox` + nosniff; `O_EXCL` temps, `linkat` never
overwrites, single-use chunk tokens, quota recheck under lock, unbiased random
selection.

---

## Scope not covered

PLAN.md states this code has had no prior security review and says not to expose
it to the internet. H1 was reproduced live and the M3 code path was confirmed
live; everything else is from code reading. Not exercised live:
multipart/anonymous-upload arena pressure, SSRF reachability, the image
decoders / `ffmpeg` argv handling, and the static JS. The unit tests were run
(passed); the Docker-based integration/fuzz/database suites were not run.
