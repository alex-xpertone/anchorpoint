# =============================================================================
# AnchorPoint Mesh — NODE CONFIG  HAMBURG / Hamburg
# Device: MikroTik hAP ax2 (5-port) · RouterOS v7 · full-mesh WireGuard
# -----------------------------------------------------------------------------
# ⚠ VALIDATE ON A ROUTEROS CHR VM OR SPARE hAP BEFORE PRODUCTION. Verify:
#     • wifi VAP syntax (/interface wifi add master-interface=…) on your ROS build
#     • bridge-port removal from the default bridge for ether2..ether5
#     • remove defconf's leftover 192.168.88.x address/DHCP if reset WITH defaults
#     • routing-rule order + lookup-only-in-table (leak-proof) behaviour
#     • each of the 1 tunnels comes up AND return traffic flows
#       both ways (this node exiting via a remote, AND being an exit for remotes)
# -----------------------------------------------------------------------------
# Port map for this node:
#   ether1 = WAN (uplink, primary)
#   wifi2 (2.4 GHz) = WAN backup — Wi-Fi station to "HomeWiFi-HAM" (failover)
#   ether2 = EXIT via BARCELONA Barcelona (192.168.11.0/24, SSID "AnchorPoint-BCN", UDP 51820)
#   ether3, ether4, ether5 = LOCAL (192.168.10.0/24, SSID "AnchorPoint-HAM")
#   wg-clients (UDP 51823) = roaming test devices: iphone, macbook (10.0.91.0/24)
# =============================================================================

#------------------------------------------------------------------------------
# 0. IDENTITY / TIME / CLOUD / HARDENING
#------------------------------------------------------------------------------
/system identity set name="mesh-hamburg"
/system clock set time-zone-name=UTC
/user set [find name=admin] password="EXAMPLE-ADMIN-PASSWORD-PLACEHOLDER-NOT-REAL"
# Resolver for the ROUTER itself: it must resolve the peer's DDNS name (tunnel), the
# DuckDNS updater, and pool.ntp.org. use-peer-dns stays off on WAN — we use these explicitly.
/ip dns set servers=1.1.1.1,8.8.8.8
/system ntp client set enabled=yes
/system ntp client servers add address=pool.ntp.org
/ip cloud set ddns-enabled=yes
/ip cloud force-update
/ip service disable ftp,telnet
/ipv6 settings set disable-ipv6=yes
/disk settings set auto-media-sharing=no auto-smb-sharing=no

#------------------------------------------------------------------------------
# 1. INTERFACE LISTS + WAN (ether1)
#------------------------------------------------------------------------------
/interface list add name=WAN comment="mesh"
/interface list add name=LAN comment="mesh"
# Hardening: MAC-Telnet, WinBox-over-MAC and MNDP neighbor discovery run BELOW IP, so
# /ip firewall can't filter them — the allowed-interface-list is the only control. Pin them to
# LAN so they're unreachable from the ether1/WAN side (recovery still works from a LAN port).
/tool mac-server set allowed-interface-list=LAN
/tool mac-server mac-winbox set allowed-interface-list=LAN
/ip neighbor discovery-settings set discover-interface-list=LAN
/interface list member add interface=ether1 list=WAN
/ip dhcp-client add interface=ether1 disabled=no use-peer-dns=no add-default-route=yes default-route-distance=1 comment="WAN uplink (primary)"

# Detach ether2..ether5 from the default bridge so each role gets its own network.
/interface bridge port remove [find interface=ether2]
/interface bridge port remove [find interface=ether3]
/interface bridge port remove [find interface=ether4]
/interface bridge port remove [find interface=ether5]

#------------------------------------------------------------------------------
# 1b. WAN FAILOVER — Wi-Fi uplink backup on wifi2, ACTIVE/STANDBY
#     Primary WAN is the ether1 cable. The Wi-Fi backup joins "HomeWiFi-HAM"
#     as a station but is kept DISABLED while ether1 has link — a scheduler brings it UP
#     only when the ether1 cable/port drops, and takes it back DOWN when ether1 returns.
#     WHY standby (not a parallel distance-2 route): when the backup is on the SAME upstream
#     subnet as the cable (e.g. the same router's own Wi-Fi), two live DHCP WANs put TWO
#     connected routes on that subnet (ECMP) -> replies can leave the wrong interface ->
#     asymmetric return path that breaks inbound WireGuard. Standby = never any overlap.
#     Link-based (matches "pull the cable"); if ether1's link stays up but its ISP dies it
#     won't flip — intended. AnchorPoint SSIDs stay on wifi1 (separate radio).
#     ⚠ Needs RouterOS device-mode `scheduler` (same as DuckDNS). ⚠ Validate Wi-Fi station
#     syntax on your build (CHR has no radios).
#------------------------------------------------------------------------------
/interface wifi set wifi2 configuration.mode=station \
    configuration.ssid="HomeWiFi-HAM" \
    security.authentication-types=wpa2-psk,wpa3-psk \
    security.passphrase="EXAMPLE-WIFI-UPLINK-PASSWORD-NOT-REAL" disabled=yes
/interface list member add interface=wifi2 list=WAN
/ip dhcp-client add interface=wifi2 disabled=no use-peer-dns=no \
    add-default-route=yes default-route-distance=2 comment="WAN uplink (Wi-Fi backup)"
# The standby controller that toggles wifi2 is a /system scheduler, rendered LAST
# (section 11) so a device-mode block on it can't abort the tunnel/firewall/routes above.

#------------------------------------------------------------------------------
# 2. OVERLAY IDENTITY  (stable 10.0.80.x — tunnel source + watchdog target)
#------------------------------------------------------------------------------
/interface bridge add name=bridge-overlay
/ip address add address=10.0.80.1/32 interface=bridge-overlay comment="mesh overlay id"
/interface list member add interface=bridge-overlay list=LAN

#------------------------------------------------------------------------------
# 3. WIREGUARD — one interface per remote (per-exit; unique UDP port per pair)
#    All interfaces share THIS node's single private key (=> one public key).
#------------------------------------------------------------------------------
/interface wireguard add name=wg-barcelona listen-port=51820 mtu=1412 \
    private-key="EXAMPLE-PRIVATE-KEY-PLACEHOLDER-NOT-A-REAL-KEY-DO-NOT-USE" comment="tunnel hamburg<->barcelona"
/interface wireguard peers add interface=wg-barcelona public-key="EXAMPLE-PUBKEY-barcelona-NOT-A-REAL-KEY" \
    endpoint-address=anchorpoint-barcelona.duckdns.org endpoint-port=51820 \
    allowed-address=0.0.0.0/0 persistent-keepalive=25s comment="barcelona Barcelona"
/interface list member add interface=wg-barcelona list=LAN
# reach the remote's overlay IP through its tunnel (watchdog + return path).
# pref-src pins the source to THIS node's overlay IP so router-originated probes
# (the netwatch watchdog below) have a valid source — without it RouterOS cannot
# auto-select a source for a /32 via an addressless wg interface and the watchdog
# false-fails, bouncing the tunnel every interval.
/ip route add dst-address=10.0.80.2/32 gateway=wg-barcelona pref-src=10.0.80.1 comment="overlay barcelona"

#------------------------------------------------------------------------------
# 4. LOCAL NETWORK  (ether3, ether4, ether5 + Wi-Fi "AnchorPoint-HAM" -> local ISP)
#------------------------------------------------------------------------------
/interface bridge add name=bridge-local
/interface bridge port add bridge=bridge-local interface=ether3
/interface bridge port add bridge=bridge-local interface=ether4
/interface bridge port add bridge=bridge-local interface=ether5
/interface list member add interface=bridge-local list=LAN
/ip address add address=192.168.10.1/24 interface=bridge-local
/ip pool add name=pool-local ranges=192.168.10.10-192.168.10.254
/ip dhcp-server add name=dhcp-local interface=bridge-local address-pool=pool-local disabled=no
/ip dhcp-server network add address=192.168.10.0/24 gateway=192.168.10.1 dns-server=1.1.1.1,8.8.8.8
# AP radio: 5 GHz-ax at 20/40/80 MHz, skip the 10-min-CAC (weather-radar) DFS channels for
# fast, reliable unattended bring-up, and 802.11r off (single AP per site -> no roaming, so FT
# only hurts client compatibility).
/interface wifi set wifi1 configuration.mode=ap configuration.ssid="AnchorPoint-HAM" \
    channel.band=5ghz-ax channel.width=20/40/80mhz channel.skip-dfs-channels=10min-cac \
    security.authentication-types=wpa2-psk,wpa3-psk security.ft=no security.ft-over-ds=no \
    security.passphrase="EXAMPLE-WIFI-PASSPHRASE-PLACEHOLDER-NOT-REAL" disabled=no
/interface bridge port add bridge=bridge-local interface=wifi1

#------------------------------------------------------------------------------
# 5. EXIT NETWORKS  (one per remote: wired port + matching Wi-Fi VAP)
#------------------------------------------------------------------------------
# --- EXIT via BARCELONA (Barcelona) ---
/interface bridge add name=bridge-barcelona
/interface bridge port add bridge=bridge-barcelona interface=ether2
/interface list member add interface=bridge-barcelona list=LAN
/ip address add address=192.168.11.1/24 interface=bridge-barcelona
/ip pool add name=pool-barcelona ranges=192.168.11.10-192.168.11.254
/ip dhcp-server add name=dhcp-barcelona interface=bridge-barcelona address-pool=pool-barcelona disabled=no
/ip dhcp-server network add address=192.168.11.0/24 gateway=192.168.11.1 dns-server=1.1.1.1,8.8.8.8
# clients here use public DNS straight out — their src is policy-routed into the tunnel, so
# DNS resolves at the EXIT site (correct geo, no local DNS leak).
# This VAP broadcasts the REMOTE site's SSID, so it uses the REMOTE site's passphrase
# (barcelona_wifi_passphrase) — so "AnchorPoint-BCN" has the SAME password at both ends (keyed to the SSID, not the box).
/interface wifi add name=vap-barcelona master-interface=wifi1 configuration.mode=ap \
    configuration.ssid="AnchorPoint-BCN" security.authentication-types=wpa2-psk,wpa3-psk \
    security.ft=no security.ft-over-ds=no \
    security.passphrase="EXAMPLE-WIFI-PASSPHRASE-PLACEHOLDER-NOT-REAL" disabled=no
/interface bridge port add bridge=bridge-barcelona interface=vap-barcelona

#------------------------------------------------------------------------------
# 5b. ROAMING CLIENTS  (your test devices join wg-clients -> full tunnel, exit HERE)
#     Reuses THIS node's key; each device dials anchorpoint-hamburg.duckdns.org:51823.
#------------------------------------------------------------------------------
/interface wireguard add name=wg-clients listen-port=51823 mtu=1412 \
    private-key="EXAMPLE-PRIVATE-KEY-PLACEHOLDER-NOT-A-REAL-KEY-DO-NOT-USE" comment="roaming test clients"
/ip address add address=10.0.91.1/24 interface=wg-clients
/interface list member add interface=wg-clients list=LAN
/interface wireguard peers add interface=wg-clients public-key="EXAMPLE-PUBKEY-hamburg-iphone-NOT-A-REAL-KEY" \
    allowed-address=10.0.91.2/32 persistent-keepalive=25s comment="iphone"
/interface wireguard peers add interface=wg-clients public-key="EXAMPLE-PUBKEY-hamburg-macbook-NOT-A-REAL-KEY" \
    allowed-address=10.0.91.3/32 persistent-keepalive=25s comment="macbook"
# (the clients' WAN port is accepted in the input firewall, section 8)

#------------------------------------------------------------------------------
# 6. LEAK-PROOF POLICY ROUTING  (each exit subnet -> its tunnel, NO fallback)
#    + source-NAT exit traffic to THIS node's overlay IP so the remote exit node
#      can route replies straight back down the tunnel (10.0.80.x/32 route above).
#------------------------------------------------------------------------------
/routing table add name=to-barcelona fib
/ip route add dst-address=0.0.0.0/0 gateway=wg-barcelona routing-table=to-barcelona comment="exit barcelona"
/routing rule add src-address=192.168.11.0/24 action=lookup-only-in-table table=to-barcelona comment="leak-proof barcelona"
/ip firewall nat add chain=srcnat action=src-nat to-addresses=10.0.80.1 out-interface=wg-barcelona comment="exit via barcelona: source from overlay"

#------------------------------------------------------------------------------
# 7. NAT (exit-node egress) + MSS clamp + disable FastTrack
#------------------------------------------------------------------------------
# When THIS node is an exit for a remote: remote traffic arrives (src 10.0.80.x)
# and egresses our WAN masqueraded. Also covers local-network internet.
/ip firewall nat add chain=srcnat action=masquerade out-interface-list=WAN comment="mesh WAN masquerade"
/ip firewall mangle add chain=forward action=change-mss new-mss=clamp-to-pmtu passthrough=yes \
    protocol=tcp tcp-flags=syn comment="mesh MSS clamp"
# FastTrack bypasses policy routing + MSS clamp -> remove it (leak risk). `remove [find]`
# is a no-op when there's no fasttrack rule, so this is safe with or without defconf.
/ip firewall filter remove [find action=fasttrack-connection]

#------------------------------------------------------------------------------
# 8. INPUT FIREWALL — self-contained (does NOT rely on defconf being present)
#     We flush the input chain and build our own, so the box is protected whether
#     or not the factory-default firewall exists. Order matters: accepts first
#     (established, ICMP, LAN/tunnel, the WireGuard UDP ports on WAN), then drop
#     everything else from WAN. (No `place-before=0` — that errors on an empty table.)
#     Management from WAN (ether1): SSH (tcp/22) is accepted only when mesh.wan_mgmt_ssh is
#     set — fine for a box behind your own router (22 isn't forwarded, so it stays LAN-only).
#     Otherwise manage from a LAN port (ether3/4/5), its Wi-Fi, or over the tunnel/overlay
#     (WinBox-MAC always works on a LAN port).
#------------------------------------------------------------------------------
/ip firewall filter remove [find chain=input]
/ip firewall filter add chain=input action=accept connection-state=established,related,untracked comment="mesh: established/related"
/ip firewall filter add chain=input action=drop connection-state=invalid comment="mesh: drop invalid"
/ip firewall filter add chain=input action=accept protocol=icmp comment="mesh: ICMP"
/ip firewall filter add chain=input action=accept in-interface-list=LAN comment="mesh: from LAN/tunnel"
/ip firewall filter add chain=input action=accept protocol=udp dst-port=51820 in-interface-list=WAN comment="WG hamburg<->barcelona"
/ip firewall filter add chain=input action=accept protocol=udp dst-port=51823 in-interface-list=WAN comment="WG roaming clients"
/ip firewall filter add chain=input action=drop in-interface-list=WAN comment="mesh: drop other WAN input"

#------------------------------------------------------------------------------
# 9. SELF-HEALING WATCHDOG  (per tunnel: fix clock, then bounce if truly dead)
#------------------------------------------------------------------------------
/tool netwatch add host=10.0.80.2 interval=1m timeout=2s type=simple name="wg-barcelona-watchdog" \
    up-script=":log info \"mesh: tunnel to barcelona UP\"" \
    down-script=":local s [/system ntp client get status]; :if (\$s != \"synchronized\") do={ /system ntp client set enabled=no; :delay 1s; /system ntp client set enabled=yes; :delay 10s }; :if ([/ping 10.0.80.2 count=3] = 0) do={ :log error \"mesh: barcelona tunnel dead, restarting\"; /interface wireguard disable wg-barcelona; :delay 2s; /interface wireguard enable wg-barcelona }"

#------------------------------------------------------------------------------
# 10. DYNAMIC DNS (DuckDNS) — keep anchorpoint-hamburg.duckdns.org on this WAN IP
#     A scheduler re-publishes the current public IP every 5 min (and at boot) so the
#     remote site and your roaming clients can always resolve this endpoint.
#
#     ⚠ REQUIRES RouterOS device-mode: `scheduler` + `fetch` must be ON, which needs
#       PHYSICAL access to the box. BEFORE applying this config, on the router run:
#           /system/device-mode/print
#           /system/device-mode/update scheduler=yes fetch=yes
#       then power-cycle the device (or tap the reset/mode button) within the countdown
#       to confirm. If device-mode is off this section fails — but it is the LAST section,
#       so the tunnel / firewall / NAT / Wi-Fi above all still apply; only DuckDNS is
#       missing (enable device-mode, then re-run this block). See docs/ONBOARDING.md.
#
#     check-certificate=no: RouterOS ships no CA bundle by default; the update still
#       travels over TLS. Import the CA and flip this to =yes for strict validation.
#------------------------------------------------------------------------------
/system script add name=duckdns-update dont-require-permissions=yes \
    comment="DuckDNS: keep anchorpoint-hamburg.duckdns.org pointed here" \
    source="/tool fetch url=\"https://www.duckdns.org/update?domains=anchorpoint-hamburg&token=EXAMPLE-DUCKDNS-TOKEN-NOT-REAL&ip=\" mode=https check-certificate=no keep-result=no"
/system scheduler add name=duckdns-update interval=5m start-time=startup \
    on-event="/system script run duckdns-update" comment="DuckDNS refresh (5 min)"
# (no immediate run here: at provision time the WAN/DNS aren't up yet — the scheduler
#  runs it at startup and every 5 min once the link is live.)

#------------------------------------------------------------------------------
# 11. WAN FAILOVER CONTROLLER (scheduler) — the standby brain for section 1b
#     Enables wifi2 only while ether1 has NO link; disables it when the cable returns
#     (so the two WANs never both hold a route on one subnet). Acts on change only.
#     ⚠ REQUIRES device-mode `scheduler` (physical access). Rendered LAST on purpose: if
#       device-mode is off, this single `add` fails WITHOUT taking the rest of the config with
#       it — RouterOS aborts a run-after-reset script at the first error, and everything that
#       matters (overlay, WireGuard, bridges, firewall, NAT, routes, netwatch) is already above.
#       Without device-mode the Wi-Fi backup simply stays standby: no auto-failover, but the box
#       is fully functional. (netwatch is NOT device-mode-gated, so the self-heal still applies.)
#------------------------------------------------------------------------------
/system scheduler add name=wan-failover interval=10s start-time=startup \
    comment="WAN failover: wifi2 up only when ether1 link is down" \
    on-event=":if ([/interface get ether1 running]) do={ :if ([/interface wifi get [find default-name=wifi2] disabled] = false) do={ /interface wifi set [find default-name=wifi2] disabled=yes; :log info \"WAN: ether1 link up, wifi2 backup -> standby\" } } else={ :if ([/interface wifi get [find default-name=wifi2] disabled] = true) do={ /interface wifi set [find default-name=wifi2] disabled=no; :log warning \"WAN: ether1 link DOWN, wifi2 backup -> active\" } }"

# =============================================================================
# END mesh node hamburg.
# Forward these UDP ports on this site's ISP router: 51820, 51823 (roaming clients)
# DuckDNS (above) needs device-mode first:  /system/device-mode/update scheduler=yes fetch=yes  (then power-cycle to confirm)
# =============================================================================
