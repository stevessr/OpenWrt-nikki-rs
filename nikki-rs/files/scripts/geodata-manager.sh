#!/bin/sh
# Resolve the fully composed profile, prepare only its GeoData dependencies,
# and publish managed paths atomically. Never overwrite user/subscription files.
set -eu
umask 077

HOME_DIR="${NIKKI_HOME_DIR:-/etc/nikki-rs}"
RUN_DIR="${NIKKI_RUN_DIR:-$HOME_DIR/run}"
DATA_DIR="${NIKKI_GEODATA_DIR:-$HOME_DIR/geodata}"
TMP_DIR="${NIKKI_TMP_DIR:-/var/run/nikki-rs}"
# OpenWrt exposes /var as a symlink to /tmp. Resolve the runtime root before the
# symlink component check so the platform's own alias is not treated as an
# attack; a symlinked final component is still refused.
[ ! -L "$TMP_DIR" ] || { printf '[GeoData] Unsafe work directory\n' >&2; exit 1; }
TMP_DIR=$(readlink -f "$TMP_DIR" 2>/dev/null) || { printf '[GeoData] Unsafe work directory\n' >&2; exit 1; }
APP_LOG="${NIKKI_APP_LOG:-/var/log/nikki-rs/app.log}"
UCODE="${NIKKI_UCODE:-ucode}"
UCODE_DIR="${NIKKI_UCODE_DIR:-$HOME_DIR/ucode}"
CURL="${NIKKI_CURL:-curl}"
MODE="${NIKKI_GEODATA_MODE:-$(uci -q get nikki-rs.mixin.geodata_mode 2>/dev/null || true)}"
INTERVAL="${NIKKI_GEODATA_CHECK_INTERVAL:-$(uci -q get nikki-rs.mixin.geodata_check_interval 2>/dev/null || true)}"
MODE="${MODE:-auto}"
INTERVAL="${INTERVAL:-86400}"
MAX_BYTES="${NIKKI_GEODATA_MAX_BYTES:-134217728}"
TIMEOUT="${NIKKI_GEODATA_TIMEOUT:-60}"
WORK=''
ATOMIC=''
LOCK_HELD=0
TOKEN=''
LOCK="$TMP_DIR/geodata.lock"

say() {
    printf '[GeoData] %s\n' "$*" >&2
    if [ -d "$(dirname "$APP_LOG")" ]; then
        printf '[%s] [GeoData] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$APP_LOG" || :
    fi
}
cleanup() {
    result=$?
    trap - EXIT INT TERM
    [ -z "$ATOMIC" ] || rm -f -- "$ATOMIC"
    [ -z "$WORK" ] || rm -rf -- "$WORK"
    if [ "$LOCK_HELD" = 1 ] && [ -f "$LOCK/token" ] && [ ! -L "$LOCK/token" ]; then
        owner=$(cat "$LOCK/token" 2>/dev/null || true)
        if [ "$owner" = "$TOKEN" ]; then
            rm -f -- "$LOCK/pid" "$LOCK/token"
            rmdir -- "$LOCK" 2>/dev/null || :
        fi
    fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# All writable cache/tmp/config parent components must be real directories.
safe_dir() (
    set -f
    dir=$1
    case "$dir" in /*) ;; *) return 1 ;; esac
    case "$dir/" in */../*|*/./*|*'//'*) return 1 ;; esac
    current=''
    oldifs=$IFS
    IFS=/
    set -- $dir
    IFS=$oldifs
    for component do
        [ -n "$component" ] || continue
        current="$current/$component"
        [ ! -L "$current" ] || return 1
        if [ ! -d "$current" ]; then mkdir -m 700 -- "$current" || return 1; fi
    done
)
hash() { sha256sum "$1" | cut -d ' ' -f 1; }
field() { KEY=$2 yq -p=json -o=yaml -r '.[strenv(KEY)] // ""' "$1"; }
file_ok() (
    [ -f "$1" ] && [ ! -L "$1" ] || exit 1
    size=$(wc -c < "$1")
    [ "$size" -gt 0 ] && [ "$size" -le "$MAX_BYTES" ]
)
validate() (
    file_ok "$2" || exit 1
    if command -v timeout >/dev/null 2>&1; then
        timeout 90 "$UCODE" -S "$UCODE_DIR/geodata-validate.uc" "$1" "$2" || exit $?
    else
        "$UCODE" -S "$UCODE_DIR/geodata-validate.uc" "$1" "$2" || exit $?
    fi
    # Do not stamp a proof for a different validator during a package update.
    [ "$(hash "$UCODE_DIR/geodata-validate.uc")" = "$VALIDATOR_SHA" ]
)
atomic_copy() {
    src=$1
    dst=$2
    [ ! -L "$dst" ] && [ ! -d "$dst" ] || return 1
    ATOMIC=$(mktemp "$dst.part.XXXXXX") || return 1
    cp -- "$src" "$ATOMIC" && chmod 600 -- "$ATOMIC" && mv -f -- "$ATOMIC" "$dst" || {
        rm -f -- "$ATOMIC"; ATOMIC=''; return 1;
    }
    ATOMIC=''
}

fetch() (
    # Also bound disk writes when an older curl cannot size-check chunked bodies.
    # POSIX ulimit -f counts 512-byte blocks.
    ulimit -f "$((MAX_BYTES / 512 + 1))" || exit 1
    url=$1
    proxy=$2
    etag=$3
    out=$4
    headers=$5
    rm -f -- "$out"
    set -- -q -sS -L -f --globoff --proto '=http,https' --proto-redir '=http,https' \
        --connect-timeout 8 --max-time "$TIMEOUT" --retry 1 --retry-delay 1 \
        --max-filesize "$MAX_BYTES" -A 'nikki-rs' -D "$headers" -o "$out" -w '%{json}'
    if [ -n "$proxy" ]; then
        set -- "$@" --proxy "$proxy" --noproxy ''
    else
        # Do not accidentally inherit HTTP_PROXY/ALL_PROXY from the invoking client.
        set -- "$@" --proxy '' --noproxy '*'
    fi
    [ -z "$etag" ] || set -- "$@" -H "If-None-Match: $etag"
    # Curl errors can contain URL credentials; keep them in the private work dir.
    "$CURL" "$@" --url "$url" > "$WORK/transfer.json" 2> "$WORK/curl.err"
)
header() {
    awk -v key="$2" '/^HTTP\// { value="" }
    tolower($0) ~ "^" tolower(key) ":" {
        sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); value=$0
    } END { print value }' "$1"
}
unpack() (
    trap - EXIT INT TERM
    input=$1
    output=$2
    kind=$3
    # Bound expanded archive size on both dash (512-byte) and ash/bash units.
    # POSIX ulimit -f counts 512-byte blocks.
    ulimit -f "$((MAX_BYTES / 512 + 1))" || exit 1
    # Minimal OpenWrt builds need not include od. fs is an explicit dependency.
    magic=$("$UCODE" -e 'import { open } from "fs"; const f = open(ARGV[0], "r");
        if (f == null) exit(1); const b = f.read(2); f.close();
        if (length(b) != 2) exit(1); printf("%02x%02x", ord(b, 0), ord(b, 1));' "$input") || exit 1
    compressed=0
    [ "$magic" != 1f8b ] || compressed=1
    if [ "$compressed" = 1 ]; then
        list_ok=0
        tar -tzf "$input" > "$WORK/archive.list" 2>/dev/null && list_ok=1
    else
        list_ok=0
        tar -tf "$input" > "$WORK/archive.list" 2>/dev/null && list_ok=1
    fi
    if [ "$list_ok" = 1 ] && [ -s "$WORK/archive.list" ]; then
        # No extraction to the filesystem. Select exactly one database member.
        case "$kind" in geosite) suffix='\.dat$' ;; *) suffix='\.mmdb$' ;; esac
        awk -v pattern="$suffix" '$0 ~ pattern && $0 !~ /^\// && $0 !~ /(^|\/)\.\.(\/|$)/ {print}' \
            "$WORK/archive.list" > "$WORK/members"
        [ "$(wc -l < "$WORK/members")" -eq 1 ] || exit 1
        IFS= read -r member < "$WORK/members"
        case "$member" in -*) exit 1 ;; esac
        if [ "$compressed" = 1 ]; then
            tar -xOzf "$input" "$member" > "$output"
        else
            tar -xOf "$input" "$member" > "$output"
        fi
    elif [ "$compressed" = 1 ]; then
        gzip -dc "$input" > "$output"
    else
        cp -- "$input" "$output"
    fi
)

# Each resource executes in a subshell: helper globals cannot clobber the next one.
prepare_resource() (
    trap '[ -z "$ATOMIC" ] || rm -f -- "$ATOMIC"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    index=$1
    id=$(INDEX=$index yq -p=json -o=yaml -r '.resources[env(INDEX)].id' "$WORK/plan.json")
    kind=$(INDEX=$index yq -p=json -o=yaml -r '.resources[env(INDEX)].kind' "$WORK/plan.json")
    path=$(INDEX=$index yq -p=json -o=yaml -r '.resources[env(INDEX)].path' "$WORK/plan.json")
    url=$(INDEX=$index yq -p=json -o=yaml -r '.resources[env(INDEX)].url' "$WORK/plan.json")
    request_force=$(INDEX=$index yq -p=json -o=yaml -r '.resources[env(INDEX)].force' "$WORK/plan.json")
    case "$path" in /*) local_path=$path ;; *) local_path="$RUN_DIR/$path" ;; esac
    case "/$path/" in */../*) say "$id: refusing path traversal"; exit 1 ;; esac
    case "$path" in http://*|https://*) say "$id: expected a local database path"; exit 1 ;; esac
    [ ! -L "$local_path" ] || { say "$id: refusing a symlink database"; exit 1; }

    # A previously published managed path is paired with its private source record.
    # This makes explicit updates work without restoring URLs into runtime YAML.
    if [ -z "$url" ] && [ "$MODE" = auto ]; then
        case "$local_path" in
            "$DATA_DIR/$id/"*.db)
                if [ -f "$local_path.json" ] && [ ! -L "$local_path.json" ]; then
                    url=$(field "$local_path.json" url)
                fi ;;
        esac
    fi
    if [ "$MODE" = local ] || [ -z "$url" ]; then
        validate "$kind" "$local_path" > "$WORK/type.$index" 2>/dev/null || {
            say "$id: configured local database is missing or invalid"; exit 1;
        }
        chosen=$local_path
    else
        case "$url" in http://*|https://*) ;; *) say "$id: unsupported URL scheme"; exit 1 ;; esac
        key=$(printf '%s\n%s' "$id" "$url" | sha256sum | cut -d ' ' -f 1)
        directory="$DATA_DIR/$id"
        safe_dir "$directory" || { say "$id: unsafe cache directory"; exit 1; }
        cache="$directory/$key.db"
        state="$cache.json"
        [ ! -L "$state" ] && [ ! -L "$cache" ] || { say "$id: unsafe cache file"; exit 1; }
        valid=0
        old_url=''; old_etag=''; old_sha=''; old_effective=''; old_kind=''; old_validator=''; checked=0
        if [ -f "$state" ]; then
            old_url=$(field "$state" url) || old_url=''
            old_etag=$(field "$state" etag) || old_etag=''
            old_sha=$(field "$state" sha256) || old_sha=''
            old_effective=$(field "$state" url_effective) || old_effective=''
            old_kind=$(field "$state" kind) || old_kind=''
            old_validator=$(field "$state" validator_sha256) || old_validator=''
            checked=$(field "$state" checked) || checked=0
        fi
        # A private proof binds the complete bytes, kind and validator code.
        # Re-hash on every use; avoid re-decoding large protobuf files on every boot.
        if [ "$old_validator" = "$VALIDATOR_SHA" ] && [ "$old_kind" = "$kind" ] && \
            file_ok "$cache" && [ "$(hash "$cache")" = "$old_sha" ]; then
            valid=1
        elif validate "$kind" "$cache" > "$WORK/type.$index" 2>/dev/null; then
            valid=1
        fi
        case "$checked" in ''|*[!0-9]*) checked=0 ;; esac
        now=$(date +%s)
        age=$((now - checked))
        forced=$FORCE
        if [ "$request_force" = true ]; then forced=1; fi
        same=0
        if [ "$valid" = 1 ] && [ "$old_url" = "$url" ] && [ "$old_kind" = "$kind" ] && [ "$(hash "$cache")" = "$old_sha" ]; then same=1; fi
        if [ "$same" = 1 ] && [ "$old_validator" != "$VALIDATOR_SHA" ]; then
            VALIDATOR_HASH=$VALIDATOR_SHA yq -p=json -o=json \
                '.validator_sha256 = strenv(VALIDATOR_HASH)' "$state" > "$WORK/state.json"
            atomic_copy "$WORK/state.json" "$state" || exit 1
        fi
        if [ "$same" = 1 ] && [ "$forced" = 0 ] && [ "$age" -ge 0 ] && [ "$age" -lt "$INTERVAL" ]; then
            say "$id: validated cache is current"
        else
            etag=''
            if [ "$same" = 1 ] && [ "$forced" = 0 ] && [ -n "$old_effective" ]; then etag=$old_etag; fi
            say "$id: checking configured source"
            success=0
            for route in direct proxy; do
                proxy=''
                if [ "$route" = proxy ]; then
                    port=$(yq -r '."mixed-port" // 0' "$WORK/config.json")
                    case "$port" in ''|*[!0-9]*|0) continue ;; esac
                    [ "$port" -le 65535 ] || continue
                    proxy="http://127.0.0.1:$port"
                fi
                code='000'
                for attempt in 1 2; do
                    [ "$attempt" != 2 ] || etag=''
                    fetch "$url" "$proxy" "$etag" "$WORK/download" "$WORK/headers" || break
                    code=$(field "$WORK/transfer.json" http_code)
                    effective=$(field "$WORK/transfer.json" url_effective)
                    if [ "$code" = 304 ]; then
                        if [ "$same" = 1 ] && [ -n "$etag" ] && [ "$forced" = 0 ] && \
                            [ "$effective" = "$old_effective" ] && \
                            file_ok "$cache" && [ "$(hash "$cache")" = "$old_sha" ]; then
                            success=1
                            break
                        fi
                        # A changed redirect target or local hash cannot share a validator.
                        etag=''
                        continue
                    fi
                    case "$code" in 2[0-9][0-9]) ;; *) break ;; esac
                    if unpack "$WORK/download" "$WORK/candidate" "$kind" && \
                        validate "$kind" "$WORK/candidate" > "$WORK/type.$index" 2>/dev/null; then
                        atomic_copy "$WORK/candidate" "$cache" || exit 1
                        valid=1
                        success=1
                    fi
                    break
                done
                [ "$success" = 0 ] || break
            done
            if [ "$success" = 1 ]; then
                new_etag=$(header "$WORK/headers" ETag)
                if [ "$code" = 304 ] && [ -z "$new_etag" ]; then new_etag=$old_etag; fi
                STATE_URL=$url STATE_EFFECTIVE=$effective STATE_ETAG=$new_etag STATE_SHA=$(hash "$cache") STATE_TIME=$now STATE_KIND=$kind STATE_VALIDATOR=$VALIDATOR_SHA \
                    yq -n -o=json '{"url": strenv(STATE_URL), "url_effective": strenv(STATE_EFFECTIVE), "etag": strenv(STATE_ETAG),
                    "sha256": strenv(STATE_SHA), "checked": env(STATE_TIME), "kind": strenv(STATE_KIND), "validator_sha256": strenv(STATE_VALIDATOR)}' > "$WORK/state.json"
                atomic_copy "$WORK/state.json" "$state" || exit 1
                say "$id: database ready (HTTP $code)"
            elif [ "$same" = 1 ] && file_ok "$cache" && [ "$(hash "$cache")" = "$old_sha" ]; then
                say "$id: update failed; keeping the validated cache for this source"
            else
                say "$id: source unavailable or invalid; no matching validated cache"
                exit 1
            fi
        fi
        chosen=$cache
    fi
    # This is only a staged runtime copy. Original profiles, subscriptions and
    # overrides are never changed. Delete URL to avoid the core's force=true
    # downloader overwriting a database we have already validated atomically.
    DB_FIELD=$id DB_PATH=$chosen yq -i '.[strenv(DB_FIELD)] = strenv(DB_PATH) |
        del(.[strenv(DB_FIELD) + "-download-url"])' "$WORK/staged.yaml"
)

ACTION="${1:-ensure}"
PROFILE="${2:-$RUN_DIR/config.yaml}"
FORCE=0
case "$ACTION" in ensure|plan) ;; update) FORCE=1 ;; *) say 'Usage: geodata-manager.sh ensure|update|plan [PROFILE]'; exit 2 ;; esac
case "$MODE" in auto|local) ;; core) say 'Core-managed GeoData mode; no file changes'; exit 0 ;; *) say 'Invalid GeoData mode'; exit 2 ;; esac
for number in "$INTERVAL" "$MAX_BYTES" "$TIMEOUT"; do
    case "$number" in ''|*[!0-9]*) say 'Invalid numeric GeoData option'; exit 2 ;; esac
    [ "$number" -gt 0 ] && [ "$number" -le 2147483647 ] || exit 2
done
if [ "$ACTION" != plan ]; then
    case "$PROFILE" in "$RUN_DIR/config.yaml"|/tmp/nikki-rs-core-test.*/config.yaml) ;;
        *) say 'Refusing to overwrite a source profile; use a runtime or preflight copy'; exit 1 ;;
    esac
fi
[ -f "$PROFILE" ] && [ ! -L "$PROFILE" ] || { say 'Effective configuration is missing or unsafe'; exit 1; }
command -v "$UCODE" >/dev/null && command -v yq >/dev/null && command -v "$CURL" >/dev/null || exit 1
safe_dir "$TMP_DIR" || { say 'Unsafe work directory'; exit 1; }
WORK=$(mktemp -d "$TMP_DIR/geodata.XXXXXX")
original_sha=$(hash "$PROFILE")
yq -e 'tag == "!!map"' "$PROFILE" >/dev/null || { say 'Invalid effective YAML'; exit 1; }
yq -p=yaml -o=json "$PROFILE" > "$WORK/config.json"
"$UCODE" -S "$UCODE_DIR/geodata-plan.uc" "$WORK/config.json" > "$WORK/plan.json"
count=$(yq -p=json -o=yaml -r '.resources | length' "$WORK/plan.json")
if [ "$ACTION" = plan ]; then
    # Diagnostic output deliberately omits URLs, tokens and profile content.
    yq -p=json -o=json '.resources | map({"id": .id, "path": .path, "inferred": .inferred})' "$WORK/plan.json"
    exit 0
fi
[ "$count" -gt 0 ] || { say 'No GeoData dependency; no downloads needed'; exit 0; }
[ -f "$UCODE_DIR/geodata-validate.uc" ] && [ ! -L "$UCODE_DIR/geodata-validate.uc" ] || exit 1
VALIDATOR_SHA=$(hash "$UCODE_DIR/geodata-validate.uc")
if ! mkdir -m 700 "$LOCK" 2>/dev/null; then
    # Never steal a just-created lock with an as-yet unwritten pid file.
    say 'Another GeoData operation holds the lock'; exit 75
fi
LOCK_HELD=1
TOKEN=$(basename "$WORK")
printf '%s\n' "$TOKEN" > "$LOCK/token"
printf '%s\n' "$$" > "$LOCK/pid"
safe_dir "$(dirname "$PROFILE")" || { say 'Unsafe configuration directory'; exit 1; }
cp -- "$PROFILE" "$WORK/staged.yaml"
index=0
while [ "$index" -lt "$count" ]; do
    prepare_resource "$index" || exit 1
    index=$((index + 1))
done
[ "$(hash "$PROFILE")" = "$original_sha" ] || { say 'Configuration changed during GeoData preparation'; exit 1; }
atomic_copy "$WORK/staged.yaml" "$PROFILE"
say 'All required databases are ready; runtime configuration published'
