# Bleet web dashboard and gateway auto-discovery

Approved by Pablo on 2026-12-09, then delivered under "full send".

## Intent

Pablo adds and removes fleet machines often. Today `bleetd` only knows four hosts,
written by hand in its config, so the iOS app, the MCP and any future client miss
most of the fleet. He wants one desktop web page, served by the same gateway, that
shows every machine on Tailscale and ZeroTier (OdinEdge): whether it is up, whether
it is working, whether it has T3, CPU/RAM/GPU/VRAM where measurable, and the T3
pairing link/QR actions, all on one screen. Discovery must be automatic and shared
by every client, so a new machine never needs to be registered twice.

"Working" means T3 Code threads running on that machine, plus threads waiting for
his answer (approval or user input).

## Goals

- `bleetd` discovers hosts every cycle from Tailscale (LocalAPI over the mounted
  `tailscaled` socket) and ZeroTier Central (all networks the token sees). Snapshot,
  MCP and the iOS app all use that list. Configured `hosts` become optional
  per-ID overrides (SSH user, collector, `is_t3`, `enabled`), still able to define
  extra hosts.
- Metrics are attempted automatically over SSH on every discovered host that is
  network-online and plausibly has SSH (not Windows/iOS/Android). SSH host keys are
  trusted on first use (`StrictHostKeyChecking=accept-new`) into a writable
  `known_hosts` in the state directory; the administrator's verified file still
  applies; a changed key fails closed and is reported as such. Failing hosts back
  off instead of being retried every 5 seconds.
- The collector also reads T3's local state DB (`~/.t3/userdata/statev2.sqlite`)
  read-only: running runs (project, thread title, provider, model, start time,
  delegated or not) and unresolved runtime requests ("waiting for you"). Titles
  only, never message contents. If the schema is unknown, `t3.error` is set and
  the UI says "not available", never "0 threads". A present state DB marks the host
  as T3-capable.
- Hiding: a host can be hidden from every client (persisted in gateway state).
  Hidden hosts are excluded from the snapshot unless `include_hidden=1`, and are
  not collected.
- Web UI at `/`, static files served by `bleetd`, dark graphite/mint instrument
  look matching the iOS app: summary, hosts grouped by source, status, T3 badge,
  working/waiting indicators, CPU core heatmap, RAM bar, per-GPU usage and VRAM
  bars, freshness, thread list, T3 copy-link and QR modal, hide/unhide.
- Web access by Tailscale identity, no login: when there is no bearer token, the
  gateway resolves the real client IP (last `X-Forwarded-For` hop, honored only
  from configured trusted proxies) with LocalAPI `whois`, and admits configured
  users, tags or node names. The web principal gets `read`, `t3:pair`,
  `hosts:manage`, never `terminal:connect`.

## Non-goals

- Acting on T3 threads (send, stop) from the dashboard.
- A web terminal.
- iOS UI changes beyond what the larger host list already gives (new fields are
  optional and ignored by the current build).
- Windows metrics, and T3 pairing on Windows hosts from the gateway.

## Anti-goals

- Showing missing data as zero (unknown GPU, unknown threads, unmeasured hosts).
- Any credential (pairing token, bearer token) in logs, persisted state or URLs.
- Web access for anyone on the tailnet who is not allowlisted (the client's VPS
  and shared-in devices are on it), or cross-site requests riding on ambient
  identity: identity-authenticated writes require the `X-Bleet-Web` header, a
  matching `Origin` when present, and the public `Host`.

## Constraints

- Gateway runs in Docker on ZORAK behind Caddy (host network) which proxies to
  `127.0.0.1:8791`; the container sees Docker's bridge gateway as peer. Caddy
  overwrites `X-Forwarded-For` for untrusted clients.
- Existing iOS 0.1.0 build must keep decoding the snapshot.
- Unraid host has no Python; ZORAK keeps the mounted `/proc` collector.

## Approaches

1. **Discovery inside `bleetd`, web served by `bleetd` (chosen).** One list for every
   client, one auth boundary, no new service. Costs a Tailscale socket mount and a
   ZeroTier Central token on ZORAK.
2. Separate web app (e.g. on Dokploy) consuming `/v1/snapshot` with a token.
   Rejected: a second deployment and a stored bearer token for no gain, and it
   would not fix discovery for the other clients.
3. Discovery per client (as the macOS/Omarchy apps do). Rejected: the phone cannot
   run the VPN CLIs, and it duplicates inventory, which is exactly what Pablo wants
   to stop.

For metrics on new machines Pablo chose automatic: the fleet profile installs the
service key, and the gateway trusts the host key on first use over the tailnet.
For "working" he chose T3 threads read from T3's state DB, titles only, read-only.

## Left to the builder

Card layout details, polling cadence (5 s while visible), backoff schedule, exact
config field names, and the deployment runbook update.
