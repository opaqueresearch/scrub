# scrub

[![no-ip-leak](https://github.com/opaqueresearch/scrub/actions/workflows/no-ip-leak.yml/badge.svg)](https://github.com/opaqueresearch/scrub/actions/workflows/no-ip-leak.yml)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A source-IP stripping relay. It receives telemetry from the
[UptimeBar](https://github.com/opaqueresearch/uptimebar) app, deletes the client
IP address, and forwards the payload to the service that processes it.

Vanilla Caddy in a 5-line Dockerfile. The whole thing is
[one config file](Caddyfile) you can read in a minute — that's the point.

**What the badge means:** on every push, CI runs a real Caddy against the real
Caddyfile, fires 5 spoofed IPs at 9 code paths (including the error and panic
paths, which are the ones a naive config leaks through), and fails the build if
any of those IPs reach stdout or stderr. It also asserts on the *adapted JSON*
that all four logging controls are still present, so a refactor can't quietly
drop one.

**What it doesn't mean:** that we can't see your IP. We can — see
[What this is not](#what-this-is-not). The badge proves the config does what this
README says it does. It says nothing about what we do with what we hold.

---

## What this is

UptimeBar can send opt-in, anonymous telemetry: which providers you've
configured, roughly how many monitors, app version, OS. It's how we learn whether
the product is useful. It is off by default.

We'd rather not know where you are. `scrub` sits between the app and the
telemetry service so the service never receives your IP address.

```
UptimeBar app  ──HTTPS──>  scrub  ──HTTPS──>  api.uptimebar.app
                        (strips IP)         (never sees your IP)
```

## What this is not

**This is not anonymity.** Read this part before you decide to trust it.

`scrub` and `api.uptimebar.app` are **both operated by Opaque Research LLC**. We
run both ends. This is a policy and operational control, not a cryptographic
guarantee.

What stands between your IP and our data-processing service is: a config that
discards it, CI that proves the config does that on every push, a public repo,
and a `/version` endpoint you can use to check that the running container was
built from a commit in that repo. Changing any of it means a commit and a
deploy — both public.

That's a real barrier. It is not mathematics.

The real guarantee — where we *couldn't* see your IP even if we wanted to —
requires a neutral third party running the relay, via
[Oblivious HTTP](https://www.rfc-editor.org/rfc/rfc9458.html). That costs money
we don't have for a free app. If UptimeBar ever earns revenue, it's the first
thing we'd buy.

So: this reduces what we hold. It does not make it impossible for us to hold it.
Anyone who tells you a relay they own themselves gives you anonymity is
overselling.

---

## How the IP is removed

Fly.io injects `Fly-Client-IP` and `X-Forwarded-For` into every incoming request,
and **this cannot be disabled at the platform level**. So `scrub` unavoidably
*receives* your IP. Two things happen to it:

**1. It is never logged.**

Fly's platform logging captures a process's stdout/stderr — nothing more. So
whatever Caddy prints is exactly what Fly retains, and the
[logging config](Caddyfile) is the complete control surface.

There are **three** ways Caddy can print a client IP, and all three had to be
handled. Only handling the obvious one leaks:

| Path | Why it leaks | What stops it |
|---|---|---|
| **Access log** | `remote_ip`, `client_ip`, `remote_port` | `output discard` — the request is never logged at all |
| **Error log** | carries the *same* request object as the access log; `level ERROR` doesn't help (it gates severity, not request context) | `request delete` — filters apply to whole objects, so the entire request subtree goes, headers included |
| **Panics** | Go's stdlib interpolates the IP **into the message string** (`"http: panic serving %v"`) — no field filter can touch it | `exclude http.stdlib` — the only control that works |

Two things make the naive version of this config quietly wrong, and they're worth
knowing if you're auditing it:

- **Loggers are tee'd.** Every matching logger receives every entry. A carefully
  filtered access logger does *not* stop the `default` logger from emitting the
  same request. The `exclude` list is load-bearing.
- **`delete` on a wrong field path silently no-ops.** A typo'd path is
  indistinguishable from success — the line just keeps the IP. That's why this
  config leans on `discard` and object-level deletes rather than a long list of
  leaf paths that each have to be exactly right.

We don't filter the access log. We don't write one.

**2. It is deleted from the request before forwarding.**

Caddy's `reverse_proxy` *adds* `X-Forwarded-For` by default. The
`header_up -X-Forwarded-For` lines remove it, along with every other client-IP
header Fly or a CDN might set. The upstream receives the payload and nothing
about where it came from.

## What is held, briefly

Your IP exists in the relay's memory for the life of the request. It has to —
that's how TCP works, and no reverse proxy anywhere avoids it. It is not written
to disk, not logged, and not forwarded.

---

## Protections

Deliberately modest. This endpoint accepts one small POST per install per period;
it doesn't need much.

| # | Protection | What it does | Where |
|---|---|---|---|
| 1 | **Method allowlist** | POST only; everything else 405s before any work | [Caddyfile](Caddyfile) |
| 2 | **Shared header** | `X-Scrub-Token` must match; drive-by scanners get 403 | [Caddyfile](Caddyfile) |
| 3 | **Body size cap** | 4KB max. A real payload is ~250 bytes | [Caddyfile](Caddyfile) |
| 4 | **Timeouts** | 5s dial, 10s response header — bounds slow-loris | [Caddyfile](Caddyfile) |
| 5 | **Concurrency ceiling** | 250 hard limit per machine | [fly.toml](fly.toml) |
| 6 | **Admin API off** | Nothing can reconfigure Caddy at runtime | [Caddyfile](Caddyfile) |

### The shared header is not authentication

`X-Scrub-Token` stops lazy abuse. It is **not** a security control, and we're not
going to pretend otherwise:

- UptimeBar is open-source. The token is in the client, on your machine. Anyone
  who looks will find it in minutes.
- More fundamentally: **you cannot authenticate an anonymous client.** That's
  inherent to the design, not an oversight. If we could reliably tell you apart
  from an abuser, we'd be identifying you.

It's a speed bump. Speed bumps are useful. They aren't gates.

### Why no per-IP rate limiting

The obvious ask, and we skipped it on purpose.

Caddy's `rate_limit` is a third-party module requiring an
[`xcaddy`](https://github.com/caddyserver/xcaddy) build. That turns a 5-line
Dockerfile you can audit at a glance into a multi-stage build pulling
third-party Go modules. For a relay whose entire value is *"you can read what it
does"*, that's a bad trade.

It also wouldn't buy much:

- **Per-IP limiting requires retaining IPs to compare against.** In memory only,
  so the claim survives — but it's more IP handling in the box that exists to
  handle less of it.
- **NAT breaks the premise.** An office, a coffee shop, a CGNAT range — many
  users, one IP. Tight per-IP limits silently drop honest telemetry we'd never
  know we lost.
- **It doesn't stop the abuser you'd care about.** Anyone determined rotates IPs.
  Per-IP limits stop the unmotivated, which the shared header already does.

The body cap plus the concurrency ceiling make this endpoint worthless to abuse:
you can't put anything big through it and you can't put much through it. If real
abuse ever shows up, `xcaddy` + `rate_limit` is the answer and we'll take the
auditability hit then.

---

## Deploy

No Docker needed locally — Fly builds remotely.

```bash
fly launch --no-deploy          # first time; creates the app
fly secrets set SCRUB_TOKEN=$(openssl rand -hex 32)
fly secrets set UPSTREAM_URL=https://api.uptimebar.app   # optional; this is the default
fly deploy
```

`UPSTREAM_URL` defaults to `https://api.uptimebar.app` in the
[Caddyfile](Caddyfile), so the published config shows the real destination rather
than a blank. Setting the secret overrides it without a rebuild.

**Note the honest limit of that:** the config in this repo is what's *published*.
A runtime override is invisible to you reading this. That's inherent to any
runtime configuration. What you can verify is the commit, the image, and that we
said so here.

### Verify the strip

**CI does this on every push** — see
[`.github/workflows/no-ip-leak.yml`](.github/workflows/no-ip-leak.yml) and the
badge at the top. It runs a real Caddy against this exact Caddyfile, fires 5
spoofed IPs (RFC 5737 documentation ranges) at 9 code paths — 200, 403 no-token,
403 wrong-token, 405, 404, 413 oversize, the trust page, the config endpoint, and
a malformed request line — with the IP injected via `X-Forwarded-For`,
`Fly-Client-IP`, `X-Real-IP`, `True-Client-IP`, and `CF-Connecting-IP`. If any
reaches stdout or stderr, the build fails.

The upstream is deliberately pointed at a closed port so every proxy request
502s. That forces Caddy's **error** path, which is the case a naive
fields-filter config gets wrong. A happy-path-only test would pass a leaking
config.

CI also asserts on the **adapted JSON** — not the Caddyfile text — that
`output discard`, object-level `request delete`, the three `exclude` namespaces,
and `admin off` are all still present. Asserting on the compiled config means a
rename or refactor can't fake it. And Caddy's version is read out of the
`Dockerfile`, so CI always tests what actually ships.

**Why so much machinery for one config file:** the failure mode is silent.
`delete` on a mistyped path no-ops indistinguishably from success. You cannot
review this config by reading it — it has to be exercised.

#### Verifying on Fly

CI can't test everything: `Fly-Client-IP` is injected by Fly's proxy, and the
logs that ultimately matter are Fly's. Before trusting the claim in production —
including if you're us — deploy to staging and check:

```bash
# 0. Config adapts cleanly (catches syntax errors, not semantic ones)
caddy adapt --config Caddyfile --adapter caddyfile

# 1. Normal path
curl -X POST https://scrub-staging.fly.dev/v1/telemetry \
  -H "X-Scrub-Token: $SCRUB_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"test": true}'

# 2. Error path — 403 and 405 go through the ERROR logger, which carries the
#    same request object as the access log. This is the case a filtered-fields
#    config gets wrong.
curl -X POST https://scrub-staging.fly.dev/v1/telemetry     # no token → 403
curl -X GET  https://scrub-staging.fly.dev/v1/telemetry     # wrong method → 405
curl -X POST https://scrub-staging.fly.dev/v1/telemetry \
  -H "X-Scrub-Token: $SCRUB_TOKEN" --data-binary @/dev/urandom  # oversize → 413

# 3. No IP anywhere in the logs
fly logs -a scrub-staging | grep -inE '([0-9]{1,3}\.){3}[0-9]{1,3}'
#    Expect: no match. Fly's own machine IPs may appear in platform lines —
#    read the hits, don't just count them.

# 4. Upstream sees no client-IP headers
#    Point UPSTREAM_URL at a request bin and read what actually arrived.
fly secrets set UPSTREAM_URL=https://your-request-bin.example -a scrub-staging
```

The check that matters most is **#2**, because that's the one the obvious config
fails.

### What we can't guarantee

Two residuals. Neither is suppressible from inside Caddy:

- **A fatal, unrecovered crash** dumps goroutine stacks to stderr via Go's
  runtime, bypassing Caddy's logging entirely. Request data sitting on the stack
  could theoretically appear. In-process config cannot stop this — it would need
  stderr redirected at the process level.
- **Panics in code outside the HTTP request path** could print via the runtime
  rather than through the `http.stdlib` namespace we exclude.

Both are unlikely and neither is dismissable. If the claim ever needs to be
absolute rather than good, that's an argument for
[OHTTP](https://www.rfc-editor.org/rfc/rfc9458.html), not for a better Caddyfile.

If you find a way to get request data onto stdout or stderr here, please open an
issue — that's a bug in the thing this repo exists to do.

---

## Trust page

`/` serves a plain page describing what this does. `/Caddyfile` serves the
running config **from disk** — not a copy pasted into HTML, which would drift
from reality the moment someone edited the config.

That said: a page served by a process, describing that process, requires trusting
the process. The stronger check is this repo — read the
[Caddyfile](Caddyfile), read the [Dockerfile](Dockerfile), check the commit
that's deployed.

---

## Future

The name is deliberately general. Today it scrubs source IPs. If the telemetry
schema ever needs field-level filtering or payload redaction, that belongs here —
in the small, public, auditable box — rather than in the service that stores the
data.

---

## License

MIT. Run your own; that's rather the point.
