![GitHub License](https://img.shields.io/github/license/CHKayanami/OpenWrt-nikki-rs?style=for-the-badge&logo=github) ![GitHub Tag](https://img.shields.io/github/v/release/CHKayanami/OpenWrt-nikki-rs?style=for-the-badge&logo=github) ![GitHub Downloads](https://img.shields.io/github/downloads/CHKayanami/OpenWrt-nikki-rs/total?style=for-the-badge&logo=github) ![GitHub Stars](https://img.shields.io/github/stars/CHKayanami/OpenWrt-nikki-rs?style=for-the-badge&logo=github) [![Telegram](https://img.shields.io/badge/Telegram-gray?style=for-the-badge&logo=telegram)](https://t.me/OpNikkiRS)

English | [中文](README.zh.md)

# Nikki RS

**Nikki RS** is a fork of [OpenWrt-nikki](https://github.com/nikkinikki-org/OpenWrt-nikki) for OpenWrt. It integrates [clash-rs](https://chkayanami.github.io/clash-rs-alpha-docs/), a high-performance proxy core written in Rust, providing a lightweight and high-performance transparent proxy solution for OpenWrt.

---

## Features & Highlights

- **Out of the Box**: Built-in default firewall rules (FakeIP + bypass mainland China) and routing rules to meet most common scenarios. Also supports easy configuration for custom nodes—just configure your proxy node details to get started.
- **Ultra Lightweight (`clash-rs`)**: Powered by a fork of [clash-rs](https://chkayanami.github.io/clash-rs-alpha-docs/) written in Rust, significantly reducing memory and CPU overhead. Compared to the original version, it fixes several bugs, adds new features, and improves stability.
- **Configuration Compatibility**: Most configurations are compatible with mihomo. Unsupported options will not cause errors—they simply will not take effect. For details, refer to [clash-rs configuration](https://chkayanami.github.io/clash-rs-alpha-docs/configuration/overview).
- **Transparent Proxy**: Native support for Redirect, TPROXY, and TUN modes, covering both IPv4 and IPv6 traffic routing.
- **eBPF Proxy**: Transparent proxy powered by eBPF, supporting kernel-space Direct Fast-Path decision making.
- **Rich Protocol Support**: Excellent support for protocols including SS, AnyTLS, Hysteria2 (hy2), and VLESS-Vision-Reality. Modules such as SSH, WireGuard, Tailscale, Shadowquic, and Tor are removed in the default kernel. You can quickly switch between `minimal` and `standard` cores using the one-click script:
  ```bash
  wget -O - https://github.com/CHKayanami/OpenWrt-nikki-rs/raw/refs/heads/main/switch_core.sh | ash
  ```
- **Streamlined Configuration**: Adapted to the core features of `clash-rs` by removing unsupported redundant configuration items, making the interface cleaner and easier to use.

---

## Prerequisites

- **OpenWrt** >= 24.10
- **Linux Kernel** >= 5.13
- **firewall4** (nftables based)

---

## Quick Start

### Option A: Install from Feed (Recommended)

1. **Add Feed**:
   ```bash
   wget -O - https://github.com/CHKayanami/OpenWrt-nikki-rs/raw/refs/heads/main/feed.sh | ash
   ```

2. **Install Packages**:
   - **opkg**:
     ```bash
     opkg update
     opkg install nikki-rs luci-app-nikki-rs luci-i18n-nikki-rs-zh-cn
     ```
   - **apk**:
     ```bash
     apk update
     apk add nikki-rs luci-app-nikki-rs luci-i18n-nikki-rs-zh-cn
     ```

### Option B: One-Click Installation from Release

```bash
wget -O - https://github.com/CHKayanami/OpenWrt-nikki-rs/raw/refs/heads/main/install.sh | ash
```

### Basic Setup

1. Open OpenWrt LuCI Web Interface.
2. Navigate to **Services** -> **Nikki RS**.
3. Import subscription link or configuration profile, and enable the transparent proxy service.

The LuCI **Editor** validates YAML before saving. Syntax errors include parser line and column details; **History / Restore** retains the 10 most recent revisions. **Compare effective configuration** composes the candidate profile with the current UCI, `mixin.yaml` and override modules without starting or changing the service, normalizes the YAML, and shows a line-by-line diff of the effective result.

## GeoSite-based DNS defaults

Fresh installations now enable the GeoSite/MMDB override fields and split DNS:

- `geosite:private,cn` uses `223.5.5.5` over UDP.
- `geosite:proxy` uses Cloudflare and Google DNS-over-HTTPS.
- Proxy-node bootstrap uses the configured AliDNS DoH servers to avoid DNS recursion.

The existing GeoSite/MMDB URLs are used; this change adds no scheduled data updater. Package upgrades preserve `/etc/config/nikki-rs`, so existing installs keep their current values.

For a DNS server on a non-standard port, use `udp://127.0.0.1:3053`. Plain `127.0.0.1:3053` is parsed as an IPv6 address by clash-rs and is rejected during the profile test.

The package does not rewrite dnsmasq settings because Nikki RS is disabled by default. To route LAN DNS through Nikki, back up `/etc/config/dhcp`, ensure Nikki DNS is running on port `1053`, then set:

```sh
uci set dhcp.@dnsmasq[0].noresolv='1'
uci -q delete dhcp.@dnsmasq[0].server
uci add_list dhcp.@dnsmasq[0].server='127.0.0.1#1053'
uci commit dhcp
/etc/init.d/dnsmasq restart
```

This replaces all configured dnsmasq upstream servers and makes LAN DNS depend on Nikki RS. Restore the backup before disabling Nikki RS or changing its DNS listener.


---

## Uninstall & Reset

```bash
wget -O - https://github.com/CHKayanami/OpenWrt-nikki-rs/raw/refs/heads/main/uninstall.sh | ash
```

---

## Compilation

To compile `nikki-rs` in your OpenWrt source code or SDK:

```bash
# Add feed source
echo "src-git nikki-rs https://github.com/CHKayanami/OpenWrt-nikki-rs.git;main" >> "feeds.conf.default"

# Update and install feeds
./scripts/feeds update -a
./scripts/feeds install -a

# Compile package
make package/luci-app-nikki-rs/compile
```

The compiled ipk / apk packages are located in `bin/packages/<arch>/nikki-rs`.

---

## Dependencies

- `ca-bundle`
- `curl`
- `yq`
- `firewall4`
- `ip-full`
- `kmod-inet-diag`
- `kmod-nft-socket`
- `kmod-nft-tproxy`
- `kmod-tun`
- `kmod-dummy`

---

## Credits

Sincere thanks to the contributions from upstream projects and open source developers:

- **[nikki](https://github.com/nikkinikki-org/OpenWrt-nikki)** ([@nikkinikki-org](https://github.com/nikkinikki-org)): For designing and maintaining the OpenWrt LuCI interface and transparent proxy infrastructure.
- **[clash-rs](https://github.com/Watfaq/clash-rs)**: For developing the exceptional, lightweight, and high-performance Clash proxy core written in Rust.



## LuCI additions

New pages follow the existing LuCI form and table conventions rather than
duplicating Mixin Config:

- **Additional Settings** contains only bind address, routing mark, three profile
  cache options and TCP buffer size. Existing ports, DNS/DNS2, TUN, sniffer, Geo,
  routing rules and rule providers remain in **Mixin Config**.
- **Mixin Config → Proxy Node Config** imports proxy nodes from another
  Clash/mihomo profile or subscription already on the router, an uploaded YAML
  file, or pasted YAML/link lists. The dialog previews every node, renames
  duplicates and appends the selected nodes as editable proxy nodes.
- **Mixin Config → Rule Config → Node Addresses Direct** prepends IP-CIDR,
  IP-CIDR6 and DOMAIN-SUFFIX DIRECT rules for every proxy server in the
  effective profile, so traffic to the nodes themselves bypasses the proxy.
  Rules already present are not duplicated; disable the toggle to keep the
  profile unchanged.
- **Local Collections** uses native GridSection tables and edit dialogs for local
  proxy groups, listeners and generic proxy providers. Extension properties are
  retained and editable under **Additional fields (JSON)**.
- **Advanced Config** keeps revision-safe YAML editing, preview, core preflight,
  change review and safe apply. Old Ordered Rules bookmarks open its Rules module.
  Previously saved YAML overrides are preserved, not silently migrated or cleared;
  inspect them if they override Mixin Config.

Run `python tests/browser/verify_luci.py --luci /path/to/luci` with Playwright and
Chromium for real LuCI/Bootstrap rendering with mocked RPC data. This does not
deploy to or restart a router.

## eBPF network watchdog

When eBPF is enabled and the watchdog is on, Nikki RS creates a dedicated network namespace with a veth attached to the LAN and periodically probes a configured URL (default `http://223.5.5.5/`) as a LAN client to verify the eBPF data path:

- After the configured number of consecutive failures (default 3, every 30 seconds), clash-rs is terminated and procd respawns it so eBPF hooks are reattached.
- If automatic restarts reach `max_restarts` (default 3) within `restart_window` (default 1800 seconds), the next failure sets `nikki-rs.config.enabled=0` and stops the service instead of restarting indefinitely; re-enable it explicitly.
- Options live in `nikki-rs.watchdog` and are editable under **eBPF Config → eBPF Watchdog** in LuCI. `probe_ip` is optional and defaults to an unused address on a /24 LAN.
- The watchdog runs only when eBPF is enabled and `core_only=0`; set `probe_ip` explicitly on non-/24 LANs.

## MMDB / GeoSite lifecycle

**Mixin Config → GEO Data Config → GeoData Lifecycle** offers automatic (default), local-only and core-managed modes. Automatic mode resolves the final composed profile, including Core Only, and prepares country MMDB, ASN MMDB and GeoSite only when configured or needed by GEO rules/DNS filters. An MRS rule-set reference is not a GeoSite database dependency. Overwrite flags control composition, not resource management.

Remote caches under `/etc/nikki-rs/geodata/` are keyed by database type and source URL (business parameters retained; the reserved `force=true` flag and HTTP fragment are excluded) and preserved across sysupgrade. Runtime paths reference validated cache files; source profiles, subscriptions, overrides and user files are never overwritten. Custom paths without URLs are local-only; inferred dependencies/default filenames have built-in URLs. Local-only mode never downloads; core-managed mode leaves files/configuration to clash-rs.

The parser follows the [MaxMind DB specification](https://maxmind.github.io/MaxMind-DB/), including a headerless search tree, zero separator and bounded metadata pointers. Private cache proofs bind the data SHA-256, kind and validator source SHA-256; every use re-hashes the data, and changed code/content requires revalidation without repeatedly decoding large unchanged databases.

Startup and explicit core preflight prepare resources. Ordinary saves, previews and `geodata-manager.sh plan` stay offline. The default 86400-second interval is checked during those operations, not by a new timer. Plain MMDB, gzip and single-database tar/tar.gz are supported with bounded downloads/expansion, MMDB metadata/type/structural checks and GeoSite protobuf validation, followed by atomic publication. ETags and fallback are scoped to a validated cache of the same source; corrupt caches or a failed new source do not silently reuse another database.

Run `/etc/init.d/nikki-rs update_geodata` for an explicit refresh of current resources (no service restart), then reload/restart the core to ensure its in-memory database is updated. `geodata-manager.sh plan` prints resource kinds/paths without private URLs. Active locks return busy rather than success; after SIGKILL, verify the recorded PID is dead before manually removing a stale lock. User files and offline caches are not automatically deleted.
