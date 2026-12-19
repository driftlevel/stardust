# Stardust

[![CI](https://github.com/driftlevel/stardust/actions/workflows/ci.yml/badge.svg)](https://github.com/driftlevel/stardust/actions/workflows/ci.yml)
A better DHCP server written in Zig.

All the features you want, none of the hassle. Designed for anything from home networks to enterprise deployments.

Highlights:

- Single static binary, zero runtime dependencies
- Active-active redundancy
- Encrypted lease and configuration sync
- Easy configuration
- Easy dynamic DNS updates (RFC 2136)
- Simple UEFI HTTP boot and PXE boot
- MAC class policy overrides
- Interactive SSH admin TUI
- Prometheus metrics

## Quick start

```bash
# 1. Copy and edit the example config
cp config.yaml /etc/stardust/config.yaml
$EDITOR /etc/stardust/config.yaml   # set subnet, router, dns_servers at minimum

# 2. Run (needs CAP_NET_BIND_SERVICE and CAP_NET_RAW, or root)
sudo stardust -c /etc/stardust/config.yaml
```

Minimal config:

```yaml
state_dir: "/var/lib/stardust"

pools:
  - subnet:      "192.168.1.0/24"
    router:      "192.168.1.1"
    dns_servers:
      - "1.1.1.1"
    lease_time:  3600
```

Stardust listens on `0.0.0.0:67` by default. `state_dir` must be writable;
leases are persisted there as `leases.json` and survive restarts.

Reload config without restarting:

```bash
kill -HUP $(pidof stardust)
```

## Screenshots
### Leases and Reservations
![Leases](screenshots/leases.png) 
![Edit Reservation](screenshots/editreservation.png) 
### Pools 
![Pools](screenshots/pools.png)
![Edit Pool](screenshots/editpool.png)
### Stats
![Stats](screenshots/stats.png)
### MAC Classes
![MAC Class](screenshots/newmacclass.png)
### Settings
![Settings](screenshots/settings.png)

## Features

### Core DHCP

- Full DISCOVER / OFFER / REQUEST / ACK / NAK flow (RFC 2131)
- DHCPRELEASE, DHCPDECLINE, and DHCPINFORM handling
- Relay agent support — routes responses via `giaddr` (RFC 2131 S4.1)
- Multiple pools — serve several subnets from one daemon; relay agent
  `giaddr` selects the correct pool automatically
- Configurable lease range (`pool_start` / `pool_end`); defaults to the full
  usable subnet
- First class configuration options automatically resolve names in the configuration to IPs sent to clients
- Redundant or superseded DHCP options are combined into single configuration fields, overridable
- Lease state persisted to JSON and restored at startup (expired leases skipped)
- SIGHUP config reload — updates all settings without dropping the socket

### DHCP options
These options are handled as first-class configuration items in `config.yaml` and the TUI:

| Option | Description |
|--------|-------------|
| 1 | Subnet mask |
| 2 | Time offset (seconds east of UTC) |
| 3 | Router (default gateway) |
| 4 | Time servers (mirrors NTP servers; override with `time_servers` in pool config) |
| 6 | DNS servers |
| 7 | Log servers |
| 12 | Hostname (from reservation config or client request) |
| 15 | Domain name |
| 26 | Interface MTU |
| 28 | Broadcast address (auto-derived from subnet) |
| 33 | Static routes |
| 42 | NTP servers |
| 44 | NetBIOS/WINS name servers |
| 51 | Lease time |
| 53 | Message type |
| 54 | Server identifier |
| 55 | Parameter Request List filtering — only requested options are sent |
| 58 | Renewal (T1) time — half of lease time |
| 59 | Rebinding (T2) time — 87.5% of lease time |
| 60 | Vendor class identifier (UEFI HTTP boot echo) |
| 61 | Client identifier — used for lease tracking across MAC changes |
| 66 | TFTP server name (PXE boot) |
| 67 | Boot filename (PXE / UEFI HTTP boot URL) |
| 82 | Relay agent information — parsed and logged at VERBOSE level |
| 119 | Domain search list (RFC 3397) |
| 121 | Classless static routes (RFC 3442) |
| 150 | Cisco TFTP server address |

Arbitrary additional options can be injected via `dhcp_options` using the option number and raw value directly.

### DHCP option overrides

Options are layered in order based on the configuration, with higher levels taking priority:

1. **Pool defaults** — Pool settings
2. **Pool overrides** — `dhcp_options` map on the pool
3. **MAC class rules** — MAC Class settings - match clients by MAC prefix (vendor OUI); applied in specificity order (shortest prefix first, most specific wins)
4. **MAC class rules** — MAC Class `dhcp_options` map - same order
5. **Per-reservation** — `dhcp_options` map on individual reservations

```yaml
pools:
  - subnet: "192.168.1.0/24"
    mac_classes:
      - name: "IP Phones"
        match: "64:16:7f"          # Polycom OUI
        tftp_servers:
          - "tftp.phones.local"
        dhcp_options:
          150: "10.0.0.5"
    reservations:
      - mac: "64:16:7f:aa:bb:cc"
        ip: "192.168.1.50"
        dhcp_options:              # overrides the MAC class
          66: "tftp.lobby.local"
```

MAC class patterns support prefix matching (`"64:16:7f"` matches any MAC
starting with that OUI) and trailing wildcards (`"64:16:7f:*"`). Matching
is case-insensitive and validated at octet boundaries.

### Static reservations

Pin a MAC address (or DHCP client identifier, option 61) to a fixed IP and
optional hostname. Reservations survive lease expiry and DHCPRELEASE.

```yaml
pools:
  - subnet: "192.168.1.0/24"
    # ...
    reservations:
      - mac: "aa:bb:cc:dd:ee:ff"
        ip:  "192.168.1.50"
        hostname: "printer"
      - client_id: "01aabbccddeeff"   # option 61 hex string
        ip: "192.168.1.51"
```

### UEFI HTTP boot

When a client sends option 60 = `"HTTPClient"` (UEFI Specification S24.4),
the server echoes option 60 and provides the configured HTTP URL as option 67.
Non-HTTP clients receive standard TFTP options (66/67) instead.

```yaml
pools:
  - subnet: "192.168.1.0/24"
    http_boot_url: "http://boot.stardust.lan/uefi/bootx64.efi"
    tftp_servers:                  # fallback for non-UEFI clients
      - "192.168.1.1"
    boot_filename: "pxelinux.0"
```

### Pre-offer conflict detection

Before offering an address, Stardust probes for existing occupants:

- **ARP probe** (RFC 5227 style, SPA=0.0.0.0) for clients on the local segment
- **ICMP echo** for clients behind a relay agent

The probing client's own MAC address and its existing lease IP are excluded
from conflict detection, so renewals are not falsely blocked. Addresses that
genuinely conflict are quarantined for `max(lease_time / 10, 300)` seconds,
the same cooldown used for DHCPDECLINE.

### DHCPDECLINE protection

Quarantine clients that spam the server with DHCPDECLINE messages, either from being broken or malicious.

- Per-MAC cooldown after 3 declines within 60 seconds
- Global rate limit: 20 declines per 5-minute window (blocks MAC-rotation attacks)

### DHCPFORCERENEW (RFC 3203 / RFC 6704)

When pool config changes, reservations are modified, or leases are
force-released via the TUI, the server sends DHCPFORCERENEW to affected
clients, prompting them to re-negotiate and pick up updated settings.

Each DHCPACK includes a cryptographic nonce (option 145); FORCERENEW
messages carry an HMAC-MD5 authentication option (option 90) per
RFC 6704, allowing clients to verify the message came from their server.

### DHCP Leasequery (RFC 4388 / RFC 6148)

Relay agents and network devices can query lease state:

- **By IP** (ciaddr), **by MAC** (chaddr), **by client ID** (option 61),
  or **by relay agent** (option 82 + giaddr)
- Responses: DHCPLEASEACTIVE (with remaining time, last transaction time,
  subnet mask, router), DHCPLEASEUNASSIGNED, or DHCPLEASEUNKNOWN

### Dynamic DNS updates (RFC 2136)

Stardust can update any BIND-compatible DNS server with A and PTR records when
leases are granted or released. Each update sends two separate DNS UPDATE
messages — one for the forward zone (A record) and one for the reverse zone
(PTR record) — as required by RFC 2136 S3.1.

Authentication uses TSIG (HMAC-SHA256 or HMAC-MD5) with a standard BIND key
file. Leave `key_file` empty for anonymous (unauthenticated) updates.

DNS update is configured per-pool:

```yaml
pools:
  - subnet: "192.168.1.0/24"
    # ...
    dns_update:
      enable:   true
      server:   "127.0.0.1"
      port:     53                           # optional, default 53
      zone:     "home.lan"
      key_name: "dhcp-update"
      key_file: "/etc/bind/dhcp-update.key"  # leave empty for anonymous updates
```

The reverse zone (`x.y.z.in-addr.arpa`) is derived automatically from the
pool's subnet prefix length using classful octet boundaries.

### Private MAC and generic hostname policies

Phones and laptops increasingly use a randomized, per-network MAC address
(the locally administered bit is set: the second hex digit is `2`, `6`, `A` or
`E`). Many also send a manufacturer-default hostname like `iPhone` or
`MacBook-Air`. Per-pool settings control how these are handled:

| Field | Values | Effect |
|-------|--------|--------|
| `private_mac` | `allow` (default), `deny`, `redirect` | `deny` ignores private-MAC clients; `redirect` allocates them from the pool named in `private_mac_redirect` |
| `private_mac_redirect` | `"<subnet>/<prefix>"` | Target pool for `redirect`, e.g. `"10.0.99.0/24"` |
| `private_mac_dns` | `allow` (default), `block`, `append-mac` | DNS records for private-MAC clients |
| `generic_hostname_dns` | `allow` (default), `block`, `append-mac` | DNS records for generic manufacturer hostnames |

`append-mac` adds the last three MAC octets (`iPhone-a1b2c3`), so several
devices with the same default name don't overwrite each other's records.

```yaml
pools:
  - subnet: "192.168.1.0/24"
    # ...
    private_mac: redirect
    private_mac_redirect: "10.0.99.0/24"   # e.g. a guest/quarantine pool
    generic_hostname_dns: append-mac

  - subnet: "10.0.99.0/24"
    # ...
```

The redirect pool's subnet must be reachable on the same network segment, for
example as a secondary address or VLAN on the serving interface.

### SSH admin TUI

An interactive full-screen terminal interface accessible over SSH. Provides
real-time visibility and management without touching config files.

```bash
ssh -p 2267 admin@dhcp-server
```

**Tabs:**

| Tab | Description |
|-----|-------------|
| 1 Leases | Live lease table with sort, filter, yank (copy to clipboard) and reservation create/edit |
| 2 Stats | Per-pool capacity bars, DHCP message counters, uptime |
| 3 Pools | View/edit/add/remove pool configurations with diff preview |
| 4 Settings | Global config (log level, metrics, allocation mode); editable fields with deferred save |

**Capabilities:**
- Full mouse support — click tabs, sort columns, select rows, scroll
- Keyboard navigation — j/k, arrows, Tab/Shift-Tab, Home/End
- Pool editing — scrollable form with all fields; static routes and DHCP options edited via sub-modals; diff/confirm screen shows sync impact
- Reservation management — add/edit/delete with inline DHCP option editing and option lookup
- Force-release — evict any lease (dynamic or reserved) from the TUI
- Config write-back — changes saved atomically and reloaded via SIGHUP
- `read_only` mode — blocks all writes; hides sensitive key paths
- Help screen — press `?` for all keyboard shortcuts

```yaml
admin_ssh:
  enable: true
  port: 2267
  host_key: "/etc/stardust/ssh_host_key"
  authorized_keys: "/etc/stardust/authorized_keys"
```

**Host key:** if `host_key` is missing or unreadable, Stardust generates an
Ed25519 key at `<state_dir>/ssh_host_key` on first start (mode 0600) and logs its
SHA256 fingerprint. That's the normal case under the packaged systemd unit:
`DynamicUser=yes` can't read a root-only key in `/etc/stardust`, but it owns
`/var/lib/stardust`. To use your own key instead, make it readable by the
service, or generate one yourself: `ssh-keygen -t ed25519 -f /etc/stardust/ssh_host_key -N ""`

**authorized_keys** contains only public keys; keep it world-readable (0644) so
the dynamic service user can read it.

### Lease synchronisation (active-active redundancy)

Two or more Stardust instances serving the same pools can share lease state
and configuration over UDP. Each datagram is encrypted with AES-256-GCM
(key derived from a shared TSIG secret via HKDF-SHA-256). Peers authenticate
on group name and shared secret, then compare per-pool SHA-256 hashes to
determine which pools can sync. Pools with mismatched configuration are
disabled via majority voting (ties broken by lowest IP) until configs align.

Lease conflict resolution is last-write-wins on the `last_modified` timestamp.
Anti-entropy: peers exchange lease-set and config hashes periodically, pushing
updates only when they differ.

With `config_writable` and `config_sync` enabled, reservation and pool config
changes made in the TUI propagate automatically to all capable peers.

```yaml
sync:
  enable:     true
  group_name: "dhcp-ha"
  key_file:   "/etc/stardust/sync.key"   # BIND TSIG key file

  # Option A — link-local multicast (same L2 segment)
  multicast: "239.255.0.67"

  # Option B — unicast (peers across routers)
  # peers:
  #   - "10.0.0.2"
  #   - "10.0.0.3"
```

Enable `pool_allocation_random: true` on all group members to reduce the chance of two servers assigning the same address during a network partition.

**DNS behavior in a sync group:**
DNS updates are sent only by the server that issued the DHCPACK. If that server goes offline, the server with the lowest IP takes over DNS until it returns.

**Pool config changes with sync:**
Changing pool settings that affect the pool hash (subnet, range, lease time, reservations, static routes) requires updating config on all sync peers. If configuration sync is enabled, it will update automatically when saved in the TUI, otherwise the peers will stop serving the pool, and must be manually updated before they can rejoin the pool.

### Prometheus metrics

```yaml
metrics:
  collect: true        # in-process counters (default true; used by SSH stats tab)
  http_enable: true    # expose GET /metrics endpoint
  http_port: 9167
  http_bind: "127.0.0.1"
```

### Logging

Structured log lines on stderr, journald-compatible when `JOURNAL_STREAM` is set:

```
2025-04-01T12:00:00Z [INFO] DHCPACK 192.168.1.42 to aa:bb:cc:dd:ee:ff host=printer lease=3600s
```

| Level | Description |
|-------|-------------|
| `err` | Errors only |
| `warn` | Errors and warnings |
| `info` | Normal operation: lease grants, server startup, peer auth (default) |
| `verbose` | Per-event summaries: every OFFER, ACK, NAK, RELEASE, DNS, sync |
| `debug` | Full packet-level detail |

## Configuration reference

See the annotated [`config.yaml`](config.yaml) for all options. Notable top-level fields:

| Field | Default | Description |
| `listen_address` | `"0.0.0.0"` | Address to bind UDP port 67. Leave at `0.0.0.0` to serve directly attached clients — Linux does not deliver broadcast DISCOVERs to a socket bound to a unicast address |
| `listen_address` | `"0.0.0.0"` | Address to bind UDP port 67 |
| `state_dir` | -- | Directory for `leases.json` (required) |
| `log_level` | `"info"` | `err` / `warn` / `info` / `verbose` / `debug` |
| `pool_allocation_random` | `false` | Random vs sequential IP allocation |
| `config_writable` | `false` | Allow config writes (TUI saves, sync pushes) |

**Multi-interface hosts** (e.g. a Proxmox node with an uplink plus `vmbr0`/`vmbr1` bridges): with `listen_address: "0.0.0.0"`, Stardust identifies the interface each request arrived on and answers from that interface's address, out of that interface, using the pool whose subnet contains that address. Each served interface needs an IPv4 address inside its pool's subnet. Requests from directly attached clients on interfaces that match no pool (such as the uplink) are ignored, so the server never hands out addresses on networks it does not own.

Each entry in `pools:` is one subnet. Required pool fields: 
- `subnet` (CIDR)
- `router`
- `lease_time`

Optional: 
- `pool_start`, `pool_end`
- `dns_servers`, `domain_name`, `domain_search`
- `ntp_servers`, `time_servers`, `time_offset`
- `log_servers`
- `wins_servers`
- `mtu`
- `tftp_servers`, `boot_filename`, `http_boot_url`
- `static_routes`
- `dhcp_options`
- `reservations`
- `mac_classes`
- `dns_update`

## Relay agent (stardust-relay)

`stardust-relay` is a small standalone DHCP relay (no SSH/TUI dependencies) for
forwarding client broadcasts from other subnets to a Stardust server — or any
RFC 2131 server. Run it on the router or a host attached to each client subnet.

- Downstream interfaces are auto-detected (everything except the interface that
  routes to the upstream server), or listed explicitly
- One socket per interface (`SO_BINDTODEVICE`) with the correct `giaddr`
- Option 82 (RFC 3046) insertion with `replace` / `append` / `drop` / `keep` policy
- `SIGHUP` reloads upstream servers, Option 82 settings, `max_hops` and log level

It ships as separate packages so the relay host needs nothing else:

| Format | Asset |
|--------|-------|
| Debian / Ubuntu / Proxmox | `stardust-relay_<version>_<arch>.deb` |
| RHEL / Fedora | `stardust-relay-<version>-1.<arch>.rpm` |
| Anything else | `stardust-relay-<arch>-linux.tar.gz` (binary, `relay.yaml`, systemd unit, OpenRC script, AppArmor profile) |

Packages install `/usr/local/bin/stardust-relay`, `/etc/stardust/relay.yaml`
(preserved on upgrade), the `stardust-relay` systemd unit and AppArmor profile.
The service is not started automatically:

```bash
$EDITOR /etc/stardust/relay.yaml          # set upstream_servers at minimum
sudo systemctl enable --now stardust-relay
sudo systemctl reload stardust-relay      # after config edits
```

Minimal config — see the annotated [`relay.yaml`](relay.yaml):

```yaml
upstream_servers:
  - "10.0.0.10"
```

On OpenRC systems, from the tarball:

```bash
sudo install -m 755 stardust-relay /usr/local/bin/
sudo install -m 644 relay.yaml /etc/stardust/
sudo install -m 755 stardust-relay.openrc /etc/init.d/stardust-relay
sudo rc-update add stardust-relay default
sudo rc-service stardust-relay start
```

On the server side, define a pool for each relayed subnet; Stardust picks the
pool whose subnet contains the relay's `giaddr`.

## Compilation

Requires **Zig 0.15.2** and **libssh** (for the SSH admin TUI).

```bash
git clone https://github.com/driftlevel/stardust
cd stardust
zig build                        # release build
zig build -Doptimize=ReleaseSafe # optimised, safety checks kept
zig build -Doptimize=Debug       # debug build (GPA memory safety)
zig build test                   # run all unit tests
zig build dev                    # debug executable (stardust-dev)
```

Cross-compilation (fully static musl binaries via Nix):

```bash
# Install Nix, then:
BUNDLE=$(nix build .#libssh-aarch64-musl --no-link --print-out-paths)
zig build -Doptimize=ReleaseSafe -Dtarget=aarch64-linux-musl -Dlibssh_dir=$BUNDLE
```

Pre-built binaries for x86\_64, aarch64, and riscv64 are available on the
[Releases](../../releases) page.

## Container image

Multi-arch images (x86\_64, aarch64, riscv64) are published to the GitHub
Container Registry on every release:

```bash
docker pull ghcr.io/driftlevel/stardust:latest
```

The image is built on `scratch` — it contains only the statically-linked
binary. Mount your config file and a volume for lease state:

```bash
docker run -d --name stardust \
  --network host \
  --cap-add NET_BIND_SERVICE \
  --cap-add NET_RAW \
  --restart unless-stopped \
  -v /etc/stardust/config.yaml:/etc/stardust/config.yaml:ro \
  -v stardust-state:/var/lib/stardust \
  ghcr.io/driftlevel/stardust:latest
```

`--network host` is required — DHCP uses 255.255.255.255 broadcasts that
cannot cross Docker's default bridge NAT.

The relay agent has its own image:

```bash
docker run -d --name stardust-relay \
  --network host \
  --cap-add NET_BIND_SERVICE \
  --cap-add NET_RAW \
  --restart unless-stopped \
  -v /etc/stardust/relay.yaml:/etc/stardust/relay.yaml:ro \
  ghcr.io/driftlevel/stardust-relay:latest
```

## systemd unit

Included in `.deb` / `.rpm` packages and release tarballs as `stardust.service`:

```bash
sudo install -m 644 packaging/stardust.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now stardust
```

The unit uses `DynamicUser=yes` with `ConfigurationDirectory=stardust`,
`StateDirectory=stardust`, and `RuntimeDirectory=stardust` for filesystem
isolation.

**TUI write-back:** The SSH admin TUI saves pool and reservation changes
back to `config.yaml`. For this to work with `DynamicUser=yes`, the
configuration directory must be writable:

```ini
# In the [Service] section:
ConfigurationDirectoryMode=0775
```

Then make the config file group-writable by a shared group (e.g.
`stardust-secrets`) so the dynamic user can write to it:

```bash
sudo groupadd stardust-secrets
sudo chgrp stardust-secrets /etc/stardust/config.yaml
sudo chmod g+w /etc/stardust/config.yaml
```

## OpenRC init script

For Alpine Linux, Gentoo, and other OpenRC-based systems. Included in
release tarballs as `stardust.openrc`:

```bash
sudo install -m 755 packaging/stardust.openrc /etc/init.d/stardust
sudo rc-update add stardust default
sudo rc-service stardust start
```

## Security profiles

### AppArmor (Debian, Ubuntu, SUSE)

```bash
sudo cp packaging/apparmor/usr.local.bin.stardust /etc/apparmor.d/
sudo apparmor_parser -r /etc/apparmor.d/usr.local.bin.stardust
```

The profile confines stardust to:
- Read `/etc/stardust/` (config, keys); write `config.yaml` + `.tmp` only
- Read-write `/var/lib/stardust/` (leases)
- Network: UDP (DHCP, sync), TCP (SSH admin, metrics), raw ARP/ICMP (conflict probing)
- Capabilities: `net_bind_service`, `net_raw`
- DNS resolution via system resolver
- Denies access to `/home`, `/root`, `/tmp`, `/srv`

The relay has its own profile, `packaging/apparmor/usr.local.bin.stardust-relay`
(read-only `relay.yaml`, UDP, `/sys/class/net`). The `.deb`/`.rpm` packages load
both profiles on install.

### SELinux (RHEL, Fedora, CentOS, Rocky)

```bash
cd packaging/selinux
checkmodule -M -m -o stardust.mod stardust.te
semodule_package -o stardust.pp -m stardust.mod -f stardust.fc
sudo semodule -i stardust.pp
sudo restorecon -Rv /usr/local/bin/stardust /etc/stardust /var/lib/stardust
```

Types:
- `stardust_exec_t` — binary (`/usr/local/bin/stardust`)
- `stardust_conf_t` — config directory (`/etc/stardust/`)
- `stardust_key_t` — SSH and TSIG keys (read-only subset)
- `stardust_state_t` — state directory (`/var/lib/stardust/`)
