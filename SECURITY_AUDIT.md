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

## CVSS scores

These are the auditor's own CVSS estimates, not official NVD/vendor scores.
Two caveats: (1) CVSS base scores tend to *over-rate* recoverable DoS and
enumeration relative to practical risk, because the base metric ignores
self-recovery, reverse-proxy mitigations and exploit novelty — so several read
higher than the qualitative H/M/L labels below; (2) the CVSS 4.0 figures are
approximate (exact 4.0 values require the FIRST calculator's macrovector
lookup), though the vectors themselves are precise.

### CVSS 3.1

| ID | Finding | Vector (CVSS 3.1) | Base | Rating |
|----|---------|-------------------|------|--------|
| **H1** | Pre-auth worker-crash DoS | `AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H` | **7.5** | High |
| M1 | Slowloris / worker-pool exhaustion | `AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:L` | **5.3** | Medium |
| M2 | Long synchronous work holds a worker | `AV:N/AC:L/PR:L/UI:N/S:U/C:N/I:N/A:L` | **4.3** | Medium |
| M3 | Login username enumeration by timing | `AV:N/AC:H/PR:N/UI:N/S:U/C:L/I:N/A:N` | **3.7** | Low |
| M4 | TOTP replay window | `AV:N/AC:H/PR:N/UI:N/S:U/C:L/I:L/A:N` | **4.8** | Medium |
| L1 | Access token in query string (log/referrer leak) | `AV:N/AC:H/PR:N/UI:N/S:U/C:L/I:N/A:N` | **3.7** | Low |
| L2 | State-changing GET logout (CSRF) | `AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:L/A:N` | **4.3** | Medium |
| L3 | Cookie `Secure` only when `return_https` | `AV:N/AC:H/PR:N/UI:N/S:U/C:L/I:N/A:N` | **3.7** | Low |
| L4 | Export ZIP mode 0644 in shared temp | `AV:L/AC:L/PR:L/UI:N/S:U/C:L/I:N/A:N` | **3.3** | Low |
| L5 | Plaintext tokens at rest | `AV:L/AC:L/PR:H/UI:N/S:U/C:L/I:N/A:N` | **2.3** | Low |
| L6 | SSRF via redirect-following (**unconfirmed**) | `AV:N/AC:L/PR:L/UI:N/S:C/C:L/I:N/A:N` | **~5.0** | Medium\* |
| L7 | Partial PKCE (OIDC only) | `AV:N/AC:H/PR:N/UI:R/S:U/C:L/I:N/A:N` | **~3.1** | Low |
| L8 | Username/tag enumeration via registration | `AV:N/AC:L/PR:N/UI:N/S:U/C:L/I:N/A:N` | **5.3** | Medium |
| L9 | Dead `changethis` check | — | **0.0 / N/A** | Informational |
| L10 | Non-PIE, no canaries, spinlock-deadlock risk | — | **0.0 / N/A** | Informational |

### CVSS 4.0 (approximate)

Vector order: `AV/AC/AT/PR/UI/VC/VI/VA/SC/SI/SA`.

| ID | Finding | Vector (CVSS 4.0) | Base (approx) | Rating |
|----|---------|-------------------|---------------|--------|
| **H1** | Pre-auth worker-crash DoS | `AV:N/AC:L/AT:N/PR:N/UI:N/VC:N/VI:N/VA:H/SC:N/SI:N/SA:N` | **~8.7** | High |
| M1 | Slowloris / worker-pool exhaustion | `AV:N/AC:L/AT:N/PR:N/UI:N/VC:N/VI:N/VA:L/SC:N/SI:N/SA:N` | **~6.9** | Medium |
| M2 | Long synchronous work holds a worker | `AV:N/AC:L/AT:N/PR:L/UI:N/VC:N/VI:N/VA:L/SC:N/SI:N/SA:N` | **~5.3** | Medium |
| M3 | Login username enumeration by timing | `AV:N/AC:H/AT:N/PR:N/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~5.1** | Medium |
| M4 | TOTP replay window | `AV:N/AC:H/AT:P/PR:N/UI:N/VC:L/VI:L/VA:N/SC:N/SI:N/SA:N` | **~5.1** | Medium |
| L1 | Access token in query string (log/referrer leak) | `AV:N/AC:H/AT:N/PR:N/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~5.1** | Medium |
| L2 | State-changing GET logout (CSRF) | `AV:N/AC:L/AT:N/PR:N/UI:P/VC:N/VI:L/VA:N/SC:N/SI:N/SA:N` | **~5.3** | Medium |
| L3 | Cookie `Secure` only when `return_https` | `AV:N/AC:H/AT:P/PR:N/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~4.6** | Medium |
| L4 | Export ZIP mode 0644 in shared temp | `AV:L/AC:L/AT:N/PR:L/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~4.8** | Medium |
| L5 | Plaintext tokens at rest | `AV:L/AC:L/AT:N/PR:H/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~2.4** | Low |
| L6 | SSRF via redirect-following (**unconfirmed**) | `AV:N/AC:L/AT:N/PR:L/UI:N/VC:N/VI:N/VA:N/SC:L/SI:N/SA:N` | **~5.1** | Medium\* |
| L7 | Partial PKCE (OIDC only) | `AV:N/AC:H/AT:P/PR:N/UI:P/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~2.3** | Low |
| L8 | Username/tag enumeration via registration | `AV:N/AC:L/AT:N/PR:N/UI:N/VC:L/VI:N/VA:N/SC:N/SI:N/SA:N` | **~6.9** | Medium |
| L9 | Dead `changethis` check | — | **0.0 / N/A** | Informational |
| L10 | Non-PIE, no canaries, spinlock-deadlock risk | — | **0.0 / N/A** | Informational |

### Notes on the debatable scores

- **H1:** scored with `A:H` / `VA:H` (serious availability loss), matching the
  sustained-flood behaviour reproduced. A *single* request self-recovers, which
  is only `A:L` → **5.3** in 3.1. Read it as "~7.5–8.7 while an attacker
  sustains it, lower for a one-off." CVSS 4.0 pulls DoS slightly higher here,
  not lower, because it has no modifier for self-recovery either.
- **M1:** arguably `A:H` / **7.5** (3.1) since ~16 connections can occupy the
  whole default pool; kept at `A:L` because degradation is gradual and
  deployment-dependent.
- **M3 / L1 / L3:** all use `AC:H` (timing measurement, or needing to sit on
  the plaintext path / capture a referrer). With `AC:L` they rise to **5.3**
  (3.1).
- **M4:** largely a hardening gap — the attacker must first obtain a live code;
  `C:L/I:N` gives **3.7** (3.1) if the second-factor reuse is not counted as
  integrity.
- **L6 (starred):** *conditional* — valid only if `client/dial` does not block
  private/link-local ranges, which was **not** confirmed. If those ranges are
  blocked this drops toward **0.0**; score it only after checking.
- **L8:** CVSS rates enumeration as Medium, but this is largely intended /
  upstream behaviour, so practical risk is low.
- **L9 / L10:** no standalone base score. L10 raises the impact of *other*
  memory-safety bugs rather than being exploitable on its own, and its
  spinlock-deadlock aspect feeds into H1's availability.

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
