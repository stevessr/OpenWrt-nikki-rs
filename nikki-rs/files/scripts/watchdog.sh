#!/bin/sh

. /lib/functions.sh
. "$IPKG_INSTROOT/etc/nikki-rs/scripts/include.sh"

NETNS="$WATCHDOG_NETNS"
VETH="$WATCHDOG_VETH"
PEER="$WATCHDOG_PEER"
STATE_FILE="$WATCHDOG_STATE_PATH"

PROBE_READY=0
LAN_IF=""
GATEWAY=""
PREFIX=""
PROBE_IP=""
FAILURES=0
RESTART_COUNT=0

wlog() {
    log "Watchdog" "$1"
    command -v logger >/dev/null 2>&1 && logger -t nikki-rs-watchdog "$1"
}

is_uint() {
    case "$1" in ''|*[!0-9]*) return 1;; *) return 0;; esac
}

clamp_uint() {
    local value="$1" default="$2" min="$3" max="$4"
    is_uint "$value" || { echo "$default"; return; }
    [ "$value" -lt "$min" ] && value="$min"
    [ "$value" -gt "$max" ] && value="$max"
    echo "$value"
}

cleanup_probe() {
    if [ "$PROBE_READY" = 1 ] || ip netns list 2>/dev/null | grep -q "^$NETNS"; then
        ip netns del "$NETNS" >/dev/null 2>&1
    fi
    ip link del "$PEER" >/dev/null 2>&1
    [ -n "$PROBE_IP" ] && [ -n "$LAN_IF" ] && ip neigh del "$PROBE_IP" dev "$LAN_IF" >/dev/null 2>&1
    rm -f "/etc/netns/$NETNS/resolv.conf" 2>/dev/null
    rmdir "/etc/netns/$NETNS" 2>/dev/null
    rmdir /etc/netns 2>/dev/null
    PROBE_READY=0
}

trap 'cleanup_probe; exit 0' INT TERM HUP
trap 'cleanup_probe' EXIT

load_settings() {
    config_load nikki-rs
    config_get_bool WATCHDOG_ENABLED "watchdog" "enabled" 1
    config_get_bool SERVICE_ENABLED "config" "enabled" 0
    config_get_bool EBPF_ENABLED "ebpf" "enabled" 0
    config_get_bool CORE_ONLY "config" "core_only" 0
    config_get WATCHDOG_INTERVAL "watchdog" "interval" 30
    config_get WATCHDOG_TIMEOUT "watchdog" "timeout" 5
    config_get WATCHDOG_FAIL_THRESHOLD "watchdog" "fail_threshold" 3
    config_get WATCHDOG_MAX_RESTARTS "watchdog" "max_restarts" 3
    config_get WATCHDOG_RESTART_WINDOW "watchdog" "restart_window" 1800
    config_get WATCHDOG_PROBE_URL "watchdog" "probe_url" "http://223.5.5.5/"
    config_get WATCHDOG_PROBE_IP "watchdog" "probe_ip" ""
    WATCHDOG_INTERVAL=$(clamp_uint "$WATCHDOG_INTERVAL" 30 5 3600)
    WATCHDOG_TIMEOUT=$(clamp_uint "$WATCHDOG_TIMEOUT" 5 2 60)
    WATCHDOG_FAIL_THRESHOLD=$(clamp_uint "$WATCHDOG_FAIL_THRESHOLD" 3 1 20)
    WATCHDOG_MAX_RESTARTS=$(clamp_uint "$WATCHDOG_MAX_RESTARTS" 3 1 20)
    WATCHDOG_RESTART_WINDOW=$(clamp_uint "$WATCHDOG_RESTART_WINDOW" 1800 60 86400)
    case "$WATCHDOG_PROBE_URL" in
        http://*|https://*) ;;
        *) WATCHDOG_PROBE_URL="http://223.5.5.5/" ;;
    esac
}

resolve_lan() {
    LAN_IF=""
    local ifaces iface cidr last candidate
    ifaces=$(uci -q get nikki-rs.ebpf.lan_interface 2>/dev/null)
    for iface in $ifaces; do
        if ip link show dev "$iface" >/dev/null 2>&1; then
            LAN_IF="$iface"
            break
        fi
    done
    [ -n "$LAN_IF" ] || LAN_IF="br-lan"
    ip link show dev "$LAN_IF" >/dev/null 2>&1 || return 1
    cidr=$(ip -4 -o addr show dev "$LAN_IF" 2>/dev/null | awk '{print $4}' | head -n 1)
    [ -n "$cidr" ] || return 1
    GATEWAY="${cidr%/*}"
    PREFIX="${cidr#*/}"
    is_uint "$PREFIX" || return 1
    PROBE_IP="$WATCHDOG_PROBE_IP"
    if [ -z "$PROBE_IP" ]; then
        case "$PREFIX" in
            24)
                for last in 250 251 252 253 254; do
                    candidate=$(echo "$GATEWAY" | awk -F. -v last="$last" '{print $1"."$2"."$3"."last}')
                    if ! ping -c 1 -W 1 "$candidate" >/dev/null 2>&1; then
                        PROBE_IP="$candidate"
                        break
                    fi
                done
                ;;
        esac
    fi
    [ -n "$PROBE_IP" ] || return 1
    return 0
}

setup_probe() {
    [ "$PROBE_READY" = 1 ] && return 0
    cleanup_probe
    if ! resolve_lan; then
        wlog "Probe setup skipped: no usable IPv4 LAN interface or /24 subnet (set watchdog.probe_ip to override)."
        return 1
    fi
    if ! ip netns add "$NETNS" >/dev/null 2>&1; then
        wlog "Probe setup failed: cannot create network namespace $NETNS."
        return 1
    fi
    if ! ip link add "$VETH" type veth peer name "$PEER" >/dev/null 2>&1; then
        cleanup_probe
        wlog "Probe setup failed: cannot create veth pair."
        return 1
    fi
    if ! ip link set "$PEER" master "$LAN_IF" up >/dev/null 2>&1; then
        cleanup_probe
        wlog "Probe setup failed: cannot attach $PEER to $LAN_IF."
        return 1
    fi
    if ! ip link set "$VETH" netns "$NETNS" >/dev/null 2>&1; then
        cleanup_probe
        wlog "Probe setup failed: cannot move $VETH into $NETNS."
        return 1
    fi
    ip netns exec "$NETNS" ip link set lo up >/dev/null 2>&1
    ip netns exec "$NETNS" ip link set "$VETH" up >/dev/null 2>&1
    if ! ip netns exec "$NETNS" ip addr add "$PROBE_IP/$PREFIX" dev "$VETH" >/dev/null 2>&1; then
        cleanup_probe
        wlog "Probe setup failed: cannot assign $PROBE_IP/$PREFIX."
        return 1
    fi
    if ! ip netns exec "$NETNS" ip route add default via "$GATEWAY" >/dev/null 2>&1; then
        cleanup_probe
        wlog "Probe setup failed: cannot add default route via $GATEWAY."
        return 1
    fi
    mkdir -p "/etc/netns/$NETNS" 2>/dev/null
    printf 'nameserver %s\n' "$GATEWAY" > "/etc/netns/$NETNS/resolv.conf" 2>/dev/null
    PROBE_READY=1
    wlog "LAN probe ready: $PROBE_IP/$PREFIX via $GATEWAY on $LAN_IF."
    return 0
}

ebpf_runtime_ok() {
    local pid="$1"
    [ -n "$pid" ] || return 1
    ls -l "/proc/$pid/fd" 2>/dev/null | grep -q 'anon_inode:bpf-prog' || return 1
    if command -v tc >/dev/null 2>&1; then
        tc qdisc show dev "$LAN_IF" 2>/dev/null | grep -q 'clsact' || return 1
    fi
    return 0
}

probe_once() {
    ip netns exec "$NETNS" curl -sS --connect-timeout "$WATCHDOG_TIMEOUT" --max-time "$WATCHDOG_TIMEOUT" -o /dev/null "$WATCHDOG_PROBE_URL" >/dev/null 2>&1
}

prune_restarts() {
    local now cutoff tmp ts
    now=$(date +%s)
    cutoff=$((now - WATCHDOG_RESTART_WINDOW))
    mkdir -p "$TEMP_DIR" 2>/dev/null
    tmp="${STATE_FILE}.tmp"
    : > "$tmp" 2>/dev/null || { RESTART_COUNT=0; return; }
    if [ -f "$STATE_FILE" ]; then
        while read -r ts; do
            is_uint "$ts" || continue
            [ "$ts" -gt "$cutoff" ] && echo "$ts" >> "$tmp"
        done < "$STATE_FILE"
    fi
    mv -f "$tmp" "$STATE_FILE" 2>/dev/null
    RESTART_COUNT=$(wc -l < "$STATE_FILE" 2>/dev/null | tr -d ' ')
    is_uint "$RESTART_COUNT" || RESTART_COUNT=0
}

record_restart() {
    local now
    now=$(date +%s)
    mkdir -p "$TEMP_DIR" 2>/dev/null
    echo "$now" >> "$STATE_FILE"
    prune_restarts
}

disable_service() {
    wlog "Restart limit reached ($RESTART_COUNT/$WATCHDOG_MAX_RESTARTS in ${WATCHDOG_RESTART_WINDOW}s); disabling Nikki RS."
    uci -q set nikki-rs.config.enabled='0'
    uci -q commit nikki-rs
    cleanup_probe
    (sleep 1; /etc/init.d/nikki-rs stop >/dev/null 2>&1) &
    exit 0
}

restart_core() {
    local oldpid="$1" newpid i
    record_restart
    wlog "Restarting clash-rs (attempt $RESTART_COUNT/$WATCHDOG_MAX_RESTARTS)."
    if [ -n "$oldpid" ]; then
        kill -TERM "$oldpid" 2>/dev/null
    fi
    i=0
    newpid=""
    while [ "$i" -lt 15 ]; do
        sleep 1
        newpid=$(pidof clash-rs | awk '{print $1}')
        if [ -n "$newpid" ] && [ "$newpid" != "$oldpid" ]; then
            break
        fi
        i=$((i+1))
    done
    if [ -n "$newpid" ] && [ "$newpid" != "$oldpid" ]; then
        wlog "clash-rs restarted (PID $newpid)."
    else
        wlog "clash-rs did not respawn within 15 seconds."
    fi
}

main() {
    prepare_files
    load_settings
    if [ "$1" = "once" ]; then
        if ! setup_probe; then
            cleanup_probe
            return 2
        fi
        local pid reason
        pid=$(pidof clash-rs | awk '{print $1}')
        if [ -z "$pid" ]; then
            reason="clash-rs is not running"
            wlog "Probe check failed: $reason"
            cleanup_probe
            return 1
        fi
        if ! ebpf_runtime_ok "$pid"; then
            reason="eBPF runtime is unhealthy (missing bpf program or clsact hook)"
            wlog "Probe check failed: $reason"
            cleanup_probe
            return 1
        fi
        if probe_once; then
            wlog "Probe check passed."
            cleanup_probe
            return 0
        fi
        wlog "Probe check failed: LAN probe timed out or failed: $WATCHDOG_PROBE_URL"
        cleanup_probe
        return 1
    fi
    wlog "Started (interval=${WATCHDOG_INTERVAL}s timeout=${WATCHDOG_TIMEOUT}s fail_threshold=$WATCHDOG_FAIL_THRESHOLD max_restarts=$WATCHDOG_MAX_RESTARTS window=${WATCHDOG_RESTART_WINDOW}s)."
    sleep 15
    local reason pid
    while :; do
        load_settings
        if [ "$WATCHDOG_ENABLED" != 1 ]; then
            FAILURES=0
            cleanup_probe
            sleep "$WATCHDOG_INTERVAL"
            continue
        fi
        if [ "$SERVICE_ENABLED" != 1 ]; then
            cleanup_probe
            sleep "$WATCHDOG_INTERVAL"
            continue
        fi
        if [ "$EBPF_ENABLED" != 1 ] || [ "$CORE_ONLY" = 1 ]; then
            FAILURES=0
            cleanup_probe
            sleep "$WATCHDOG_INTERVAL"
            continue
        fi
        if ! setup_probe; then
            FAILURES=0
            sleep "$WATCHDOG_INTERVAL"
            continue
        fi
        pid=$(pidof clash-rs | awk '{print $1}')
        if [ -z "$pid" ]; then
            reason="clash-rs is not running"
            FAILURES=$((FAILURES + 1))
        elif ! ebpf_runtime_ok "$pid"; then
            reason="eBPF runtime is unhealthy (missing bpf program or clsact hook)"
            FAILURES=$((FAILURES + 1))
        elif probe_once; then
            if [ "$FAILURES" -gt 0 ]; then
                wlog "Probe recovered after $FAILURES failure(s)."
            fi
            FAILURES=0
            sleep "$WATCHDOG_INTERVAL"
            continue
        else
            reason="LAN probe timed out or failed: $WATCHDOG_PROBE_URL"
            FAILURES=$((FAILURES + 1))
        fi
        wlog "Health check failed ($FAILURES/$WATCHDOG_FAIL_THRESHOLD): $reason"
        if [ "$FAILURES" -ge "$WATCHDOG_FAIL_THRESHOLD" ]; then
            FAILURES=0
            prune_restarts
            if [ "$RESTART_COUNT" -ge "$WATCHDOG_MAX_RESTARTS" ]; then
                disable_service
            fi
            restart_core "$pid"
        fi
        sleep "$WATCHDOG_INTERVAL"
    done
}

main "$@"
