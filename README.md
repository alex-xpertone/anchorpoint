# AnchorPoint

> **A WireGuard link between two of your locations, where each site is both a local
> gateway and an internet exit for the other.** Plug into a port (or join a Wi-Fi
> SSID) at site A and browse as if you were at site B. Config-driven: you edit one
> small YAML file and the tool generates the complete, reproducible RouterOS config
> for both sides — secrets encrypted, never committed.

Built for MikroTik RouterOS v7 (hAP ax2 and similar). Validated on RouterOS CHR
7.20.8 (handshake, both-way exit, leak-proof fail-closed).

Each site has a short **identifier** (a city, a code — any short label), used for its
interface names, routing table, device identity and secret keys.

![AnchorPoint — two-site architecture: local (wired + Wi-Fi) vs tunneled exit, the WireGuard tunnel, leak-proof fail-closed, and the netwatch self-heal](docs/architecture.svg)

---

## How it works

```
your small config          generate secrets                 render
inventory/my-link.yaml ─►  secrets/my-link.sops.yaml   ─►  deployments/<site>/bootstrap.sensitive.rsc
(the two sites, port,       (per-site WG keypair + admin       (the RouterOS config for BOTH sides;
 SSIDs, endpoints)           + wifi pw — random, ENCRYPTED)     all addressing derived)
        gen-mesh-secrets.py   (writes public keys back)   render-mesh.py
```

- **You hand-write** only the small inventory: each site's `id`/name, its endpoint (a
  DuckDNS name or your own `ddns` — see [DNS / endpoint](#dns-and-endpoint-two-modes)), a
  Wi-Fi `ssid_suffix`; and for the link, the `wg_port` and `wifi_ssid_prefix`.
- **Generated for you** (never typed, never committed): the two WireGuard keypairs, the
  admin password and the Wi-Fi passphrase — random, stored only in the SOPS-encrypted bundle.
- Public keys are derived and written back into the inventory (non-secret). Each site's
  endpoint is either a DuckDNS name the router self-updates **or** your own DDNS/static IP —
  the two [DNS modes](#dns-and-endpoint-two-modes) below.

## Port map per site (hAP ax2, 5 ports)

| Port | Role |
|------|------|
| `ether1` | WAN / uplink (your local ISP) — optional [Wi-Fi backup](#wi-fi-wan-failover-optional) on `wifi2` |
| `ether2` | **Exit** via the other site |
| `ether3` / `ether4` / `ether5` | **Local** network (normal local internet) |
| Wi-Fi | `wifi1` (5 GHz): own SSID = local · the other site's SSID = exit via that site |

So the port you plug into — or the SSID you join — decides which country you browse from.

## Addressing (two sites: A = index 1, B = index 2 — all derived)

| Thing | Site A | Site B |
|-------|--------|--------|
| Overlay id (tunnel source + watchdog target) | `10.0.80.1/32` | `10.0.80.2/32` |
| Local LAN (SSID `<prefix>-<suffix>`) | `192.168.10.0/24` | `192.168.20.0/24` |
| Exit subnet (traffic out via the other site) | `192.168.11.0/24` | `192.168.21.0/24` |
| Tunnel | `UDP <wg_port>` — both ends | ← same |
| Roaming clients (`wg-clients`, `UDP <wg_client_port>`) | `10.0.91.0/24` (iPhone `.2`, MacBook `.3`) | `10.0.92.0/24` |

**Leak-proof:** the exit subnet is policy-routed into the tunnel with
`action=lookup-only-in-table` — if the tunnel drops, exit traffic is **dropped, not
leaked** to the local ISP. FastTrack is disabled (it bypasses policy routing + MSS clamp).

---

## Prerequisites

```bash
brew install sops age d2                 # the CLIs (macOS; or your package manager)
source scripts/env.sh                    # venv + deps + age key + env vars (idempotent)
```

**`scripts/env.sh` is sourced, not run.** On first use it creates the Python venv and
installs the deps (`jinja2 pyyaml cryptography ruamel.yaml`), generates your age keypair
at `~/.age/keys.txt` if you don't have one, then activates the venv and exports
`SOPS_AGE_KEY_FILE` + `AGE_RECIPIENT`. Source it again in each new shell — it only does
the one-time work once. (Works in zsh and bash. Back up `~/.age/keys.txt` — it's the only
thing that can decrypt your secrets.)

## Quickstart

```bash
# 1. Describe your two sites (copy the example; set each site's duckdns_subdomain +
#    ssid_suffix, and the link's wg_port + your duckdns_token). my-link.yaml is gitignored.
cp inventory/example.yaml inventory/my-link.yaml

# 2. Generate keys + passwords (encrypted bundle; public keys written back)
scripts/gen-mesh-secrets.py --inventory inventory/my-link.yaml

# 3. Render the config for both sides
scripts/render-mesh.py --inventory inventory/my-link.yaml --out deployments

# 4. (optional) diagram
scripts/render-diagrams.sh deployments/architecture.d2
```

Each site gets `deployments/<site>/bootstrap.sensitive.rsc` (encrypted),
`bootstrap.rsc` (redacted, safe to read), and `cheatsheet.md` (a printable install card).
Decrypt a site's config to a scratch file **outside the repo**, paste it into that
router over a console/WinBox terminal (or upload it and reset with `run-after-reset` to
replace the config in one shot — see [ONBOARDING](docs/ONBOARDING.md)), then remove the
scratch file (`rm -P`).

Each site also gets `deployments/<site>/clients/<device>.sensitive.conf` — a ready
WireGuard config per **test device** (iPhone, MacBook) to import on your phone/laptop
(see [Test clients](#test-clients-iphone--macbook)).

Full runbook — DDNS/CGNAT collection, port-forwarding, flashing, verification,
day-2 ops — in **[docs/ONBOARDING.md](docs/ONBOARDING.md)**.

## Config knobs (inventory)

| Field | Where | Meaning |
|-------|-------|---------|
| `id`, `color`, `location`, `country` | per site | identity / labels (`color` = the site's short identifier) |
| `duckdns_subdomain` | per site | **(DNS mode A)** DuckDNS name; endpoint `<sub>.duckdns.org` derived. Router self-updates it — **needs device-mode** (physical access) |
| `ddns` | per site | **(DNS mode B)** your own DDNS name / static IP — set this *instead* of `duckdns_subdomain`; no updater, no device-mode |
| `ssid_suffix` | per site | Wi-Fi SSID = `wifi_ssid_prefix` + `-` + suffix |
| `wan_wifi_backup` | per site | *(optional)* `{ssid, password}` of your local router's Wi-Fi → a **WAN failover** uplink (see below). `password` is **(secret)** — `gen` encrypts it into the bundle |
| `wifi_ssid_prefix` | link | base SSID name |
| `wifi_ap_iface` / `wifi_wan_iface` | link | radios for the AnchorPoint SSIDs / the Wi-Fi WAN backup (default `wifi1`=5 GHz, `wifi2`=2.4 GHz on hAP ax2; **swap on ax3**) |
| `dns_servers` | link | resolver for the router (DuckDNS, tunnel peer names, NTP) **and** handed to clients — default `1.1.1.1,8.8.8.8`; exit clients' DNS then follows the tunnel |
| `wg_port` | link | the WireGuard UDP port (both ends) |
| `wg_mtu` | link | WireGuard interface MTU (default **1412** — safe on PPPoE/DSL *and* Ethernet/fiber). Raise to 1420 only if both WANs are 1500-byte Ethernet/fiber |
| `wg_mss` | link | TCP MSS clamp for tunneled traffic (default `clamp-to-pmtu`, derived from `wg_mtu`). Set a fixed number (e.g. 1280) only for pathological paths |
| `duckdns_token` | link | **(mode A, secret)** your DuckDNS account token; `gen-mesh-secrets.py` encrypts it into the bundle and clears it here. Omit if all nodes use mode B |
| `wg_client_port` | link | UDP port each site serves its roaming test clients on (default 51823) |
| `clients` | link | roaming test devices per site, e.g. `[iphone, macbook]` — each gets its own config |

(A site may instead carry a full `ssid` for back-compat; `ssid_suffix` wins when present.)

> **Baked-in (no knob):** the AP radio is set to 5 GHz-ax at 20/40/80 MHz with the 10-min-CAC
> (weather-radar) DFS channels skipped and 802.11r off; MAC-Telnet, WinBox-over-MAC and MNDP
> neighbor discovery are pinned to LAN interfaces (they run below IP, so `/ip firewall` can't
> filter them — the interface-list is the only control).

> The `mesh:` block and the `mesh-*` script/template names are just the internal
> tooling names — this builds a **two-site link**.

## Test clients (iPhone + MacBook)

Each site also serves a couple of **roaming WireGuard clients** on a dedicated
`wg-clients` interface (`UDP <wg_client_port>`), so you can dial into a site from your own
devices and verify it end-to-end. Each client is **full-tunnel**: once connected you browse
from that site (its own WAN is your exit).

- Which devices per site is `mesh.clients` (default `[iphone, macbook]`); `gen-mesh-secrets.py`
  makes a keypair for each and `render-mesh.py` writes a ready config to
  `deployments/<site>/clients/<device>.sensitive.conf` (SOPS-encrypted).
- Import one into the WireGuard app (install the QR tool once: `brew install qrencode`):
  ```bash
  # iPhone — decrypt straight into a QR in the terminal (nothing hits disk), then
  # scan it in the WireGuard app:  ＋ → Create from QR code
  sops -d --input-type binary --output-type binary \
    deployments/node_hamburg/clients/iphone.sensitive.conf | qrencode -t ansiutf8

  # MacBook — decrypt to a scratch file, import it (WireGuard → Import tunnel(s)
  # from file), then remove it (macOS has no `shred`; rm -P overwrites):
  sops -d --input-type binary --output-type binary \
    deployments/node_hamburg/clients/macbook.sensitive.conf > "$TMPDIR/mb.conf"
  rm -P "$TMPDIR/mb.conf"
  ```
- Connect, then open `ifconfig.me` — it should show **that site's** WAN IP. Each site's ISP
  router must forward `UDP <wg_client_port>` to the box (alongside the tunnel port).

## DNS and endpoint (two modes)

Each site needs a public endpoint its peer dials. Pick **one mode per node**.

### Mode A — DuckDNS (self-updating)
Most home/office WANs have a **changing public IP**, so the router keeps a free
[DuckDNS](https://www.duckdns.org) name pointed at its current IP.

- **You set** a `duckdns_subdomain` **per site** (the name you registered at duckdns.org,
  without `.duckdns.org`) and **one** `duckdns_token` for the link (your DuckDNS account
  token — covers all your subdomains). The endpoint `ddns` is **derived** as
  `<duckdns_subdomain>.duckdns.org` — don't set it by hand.
- The token is a **secret**: `gen-mesh-secrets.py` moves it into the SOPS-encrypted bundle and
  blanks it in the inventory. (Change it later with
  `sops set secrets/my-link.sops.yaml '["duckdns_token"]' '"<token>"'`.)
- The config installs a `/system script` + `/system scheduler` that re-publishes the IP
  **every 5 min** (and at boot), outbound — **no port-forward** needed for it.

> ⚠ **DuckDNS needs RouterOS device-mode** (`scheduler` + `fetch`), which is off by default on
> RouterOS 7.17+ and can only be changed with **physical access** to the box. On each router,
> *before* applying the config:
> ```
> /system/device-mode/print
> /system/device-mode/update scheduler=yes fetch=yes
> ```
> then **power-cycle** (or tap the reset/mode button) within the countdown to confirm — a soft
> reboot or SSH won't do it. It's one-time per box and survives config resets. The DuckDNS
> block renders **last**, so if you forget, everything else still applies and only DuckDNS is
> missing. (TLS: the update uses `check-certificate=no` — RouterOS has no CA bundle by default;
> still over TLS. Import the CA + flip to `=yes` for strict checking.)

### Mode B — your own DDNS / static IP
Already have a DDNS name (your domain, your router's built-in DDNS, Cloudflare, …) or a static
IP? Set it directly and skip DuckDNS — **no on-router updater, no `/tool fetch`, no scheduler,
so no device-mode needed:**

```yaml
    # per node — instead of duckdns_subdomain:
    ddns: vpn.mydomain.com        # your own DDNS name, or a static public IP
```
Drop `duckdns_subdomain` (and `mesh.duckdns_token` if *no* node uses DuckDNS). You keep that
name pointed at the site with your existing DDNS; AnchorPoint just dials it.

## Wi-Fi WAN failover (optional)

Each site's internet uplink is the **wired `ether1`** (to your ISP box). You can add a
**Wi-Fi backup uplink** so a site stays online — and the site-to-site tunnel stays up — if
that cable/port fails:

```yaml
    wan_wifi_backup:           # per node
      ssid: MyHomeRouter       # your local router's Wi-Fi (join it as a station)
      password: <its Wi-Fi password>   # secret -> gen encrypts it into the bundle
```

- The hAP ax2 has **two radios**: the AnchorPoint SSIDs stay on **`wifi1` (5 GHz)**; the backup
  joins your router on **`wifi2` (2.4 GHz)** in station mode. Separate radios, so your local/exit
  Wi-Fi and the roaming clients are unaffected. (On an **ax3** the radios are swapped — set
  `wifi_ap_iface`/`wifi_wan_iface`; verify with `/interface wifi print`.)
- **Failover is active/standby, link-based.** The backup stays **disabled** while `ether1` has
  link; a small `wan-failover` scheduler brings it **up only when the `ether1` cable/port drops**,
  and back down when it returns — so the two WANs never both hold a route. (A parallel distance-2
  route would put **two connected routes on one subnet** when the backup shares the cable's upstream
  → ECMP → asymmetric return path that silently breaks **inbound WireGuard**; standby avoids that.)
  The tunnel roams to the new path and DuckDNS re-publishes within 5 min. Needs device-mode
  `scheduler` (same as DuckDNS).
- **No port-forward** for the backup — it's an outbound station + DHCP client. Works whether the
  backup is a **separate** uplink (real redundancy) or the **same router's** Wi-Fi (covers a cut
  cable / dead port only — if that upstream dies, both WANs die, so prefer an independent uplink).
- The upstream Wi-Fi password is **(secret)** — `gen-mesh-secrets.py` lifts it from the inventory
  into the encrypted bundle and blanks it, exactly like the DuckDNS token. Omit the whole
  `wan_wifi_backup` block for a wired-only site.

> ⚠ The Wi-Fi **station** syntax (like all the Wi-Fi config) needs validating on your RouterOS
> build — CHR has no radios, so it can't be tested there.

## Device-mode (RouterOS 7.17+)

Two optional features run an **on-router scheduler**, which RouterOS 7.17+ ships **disabled**
behind *device-mode*: the **DuckDNS** updater (DNS mode A — needs `scheduler` + `fetch`) and the
**Wi-Fi WAN failover** controller (needs `scheduler`). Turning device-mode on requires **physical
access** to the box — it **cannot be done over SSH**. On each router that uses either feature:

```
/system/device-mode/print                            # show the current flags
/system/device-mode/update scheduler=yes fetch=yes   # request the change
```

Then **power-cycle** the box (or tap the **reset/mode button**) within the countdown it prints — a
soft reboot or an SSH session does **not** confirm it. It is **one-time per box** and **survives
config resets**, so do it once, before you flash.

- **DNS mode B (your own DDNS) and no Wi-Fi backup?** You don't need device-mode at all — skip it.
- **No physical access** (a remote site)? Still fine: both device-mode features render **last** in
  the config, so `/system reset-configuration run-after-reset=<file> skip-backup=yes` installs the
  whole tunnel / firewall / NAT / routes and only the updater / failover scheduler is skipped — it
  fails on that one line instead of aborting the script. Enable device-mode later, then re-add just
  that block. (Without it, DuckDNS won't publish and the Wi-Fi backup stays standby — the box is
  otherwise fully functional.)

## What's in git (and what's never)

| Kind | In git? |
|------|---------|
| Scripts, templates, example inventory, example secrets file | ✅ |
| Your real inventory `inventory/my-link.yaml` (endpoints, public keys, pre-gen token) | ❌ gitignored |
| Your real secrets bundle `secrets/*.sops.yaml` | ❌ gitignored |
| Generated `deployments/` (rendered configs, even encrypted) | ❌ gitignored |
| age private key `~/.age/keys.txt`, `.venv/` | ❌ gitignored / outside repo |

Secrets are unique per operator — you generate your own; nothing sensitive is shared via this repo.

## Validation

Validated on RouterOS CHR 7.20.8: WireGuard handshake both ways, per-tunnel `netwatch`
watchdog up, both-way internet exit (traffic egresses at the other site's WAN),
local-LAN via own WAN, and fail-closed (tunnel down → exit dropped, no leak). Re-test
Wi-Fi VAPs + physical bridge-port moves on your exact hardware/build before production.
