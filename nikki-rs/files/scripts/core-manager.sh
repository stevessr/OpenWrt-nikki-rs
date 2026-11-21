#!/bin/sh
# Manage an unpackaged clash-rs override without modifying /usr/bin/clash-rs.
set -eu
CORE_DIR="${NIKKI_CORE_DIR:-/etc/nikki-rs/core}"
RUN_DIR="${NIKKI_RUN_DIR:-/etc/nikki-rs/run}"
SERVICE="${NIKKI_SERVICE:-/etc/init.d/nikki-rs}"
PACKAGED="${NIKKI_PACKAGED_CORE:-/usr/bin/clash-rs}"
ACTIVE="$CORE_DIR/clash-rs"; PREVIOUS="$CORE_DIR/clash-rs.previous"
CURRENT_META="$CORE_DIR/current"; PREVIOUS_META="$CORE_DIR/previous"
LOG="$CORE_DIR/update.log"; STATE="$CORE_DIR/operation.state"
STAGE=''; LOCK="$CORE_DIR/.update.lock"
message() { printf '%s\n' "$*" >&2; if [ "${CORE_WORKER:-0}" != 1 ] && [ -d "$CORE_DIR" ]; then printf '%s\n' "$*" >> "$LOG" || :; fi; }
fail() { message "ERROR: $*"; exit 1; }
validate_tag() { case "$1" in latest) return 0;; v*) check="${1#v}";; *) fail "Release tag must be latest or start with v";; esac; case "$check" in ''|*[!A-Za-z0-9._-]*) fail "Invalid release tag";; esac; }
write_state() { tmp="$STATE.tmp.$$"; printf 'state=%s\noperation=%s\nstarted=%s\nfinished=%s\nmessage=%s\n' "$1" "$2" "${3:-}" "${4:-}" "${5:-}" > "$tmp"; mv -f "$tmp" "$STATE"; }
cleanup() { [ -z "$STAGE" ] || rm -rf "$STAGE"; if [ "${CORE_WORKER:-0}" != 1 ]; then [ ! -d "$LOCK" ] || rmdir "$LOCK" 2>/dev/null || :; fi; }
lock_core() { mkdir -p "$CORE_DIR"; if [ "${CORE_WORKER:-0}" != 1 ]; then mkdir "$LOCK" 2>/dev/null || fail "Another core operation is running"; fi; trap cleanup EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; }
is_running() { [ -x "$SERVICE" ] && "$SERVICE" status >/dev/null 2>&1; }
restart_running() { [ "$WAS_RUNNING" = 1 ] || return 0; "$SERVICE" restart >/dev/null 2>&1 || return 1; i=0; while [ "$i" -lt 6 ]; do is_running && return 0; sleep 1; i=$((i+1)); done; return 1; }
arch_target() { case "$(uname -m)" in aarch64|arm64) echo aarch64-unknown-linux-musl;; x86_64|amd64) echo x86_64-unknown-linux-musl;; armv7*|armv8l|armhf) echo armv7-unknown-linux-musleabihf;; riscv64) echo riscv64gc-unknown-linux-musl;; i?86) echo i686-unknown-linux-musl;; *) fail "Unsupported CPU architecture: $(uname -m)";; esac; }
get_variant() { value="${1:-$(uci -q get nikki-rs.core_update.variant 2>/dev/null || echo minimal)}"; case "$value" in minimal|standard) printf '%s\n' "$value";; *) fail "Invalid core variant";; esac; }
validate_repo() { printf '%s' "$1" | grep -qE '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || fail "Invalid repository (expected owner/name)"; }
get_installed_tag() { if [ -f "$CURRENT_META" ]; then sed -n 's/^tag=//p' "$CURRENT_META"; return; fi; v="$($PACKAGED -v 2>/dev/null | head -n 1 | cut -d ' ' -f 2)"; [ -n "$v" ] && printf 'v%s\n' "$v"; return 0; }
get_installed_apk_version() { [ -f "$CURRENT_META" ] || return 0; sed -n 's/^apk_version=//p' "$CURRENT_META"; return 0; }
get_distro_info() { arch=''; ver=''; if [ -f /etc/openwrt_release ]; then . /etc/openwrt_release; fi; printf '%s\n' "${DISTRIB_ARCH:-$(uname -m)} ${DISTRIB_RELEASE:-SNAPSHOT}"; }
get_repo() { value="${1:-}"; [ -n "$value" ] || value="$(uci -q get nikki-rs.core_update.repo 2>/dev/null || :)"; [ -n "$value" ] || value="stevessr/clash-rs"; printf '%s\n' "$value"; }
status() { binary="$PACKAGED"; origin=package; [ ! -x "$ACTIVE" ] || { binary="$ACTIVE"; origin=override; }; printf 'origin=%s\npath=%s\n' "$origin" "$binary"; if [ -x "$binary" ]; then "$binary" -v 2>&1 | head -n 1 || :; fi; [ ! -f "$CURRENT_META" ] || cat "$CURRENT_META"; if [ -f "$STATE" ]; then cat "$STATE"; else printf 'state=idle\n'; fi; }
log_output() { [ -f "$LOG" ] || exit 0; tail -c 16384 "$LOG"; }
restore_previous() { if [ -f "$PREVIOUS" ]; then mv -f "$PREVIOUS" "$ACTIVE"; else rm -f "$ACTIVE"; fi; if [ -f "$PREVIOUS_META" ]; then mv -f "$PREVIOUS_META" "$CURRENT_META"; else rm -f "$CURRENT_META"; fi; }
local_proxy() {
    if [ -n "${NIKKI_LOCAL_HTTP_PROXY:-}" ]; then
        printf '%s\n' "$NIKKI_LOCAL_HTTP_PROXY"
        return 0
    fi
    port="$(uci -q get nikki-rs.mixin.mixed_port 2>/dev/null || :)"
    case "$port" in ''|*[!0-9]*) return 1;; esac
    printf 'http://127.0.0.1:%s\n' "$port"
}

fetch_metadata() {
    if curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 --connect-timeout 10 --max-time 40 "$release_api" -o "$STAGE/release.json"; then
        return 0
    fi
    proxy="$(local_proxy)" || return 1
    rm -f "$STAGE/release.json"
    curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 --connect-timeout 10 --max-time 40 --proxy "$proxy" "$release_api" -o "$STAGE/release.json"
}

fetch_archive() {
    proxy="$(local_proxy)" || proxy=''
    message "Stage: archive download via configured local proxy (bounded retries/timeouts)"
    if curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 --retry-delay 1 --connect-timeout 8 --max-time 90 --proxy "$proxy" "$url" -o "$STAGE/core.tar.gz"; then return 0; fi
    rm -f "$STAGE/core.tar.gz"; message "Stage: proxy download failed; retrying archive directly"
    curl --noproxy '*' --proto '=https' --proto-redir '=https' -fLsS --retry 2 --retry-delay 1 --connect-timeout 10 --max-time 120 "$url" -o "$STAGE/core.tar.gz"
}
fetch_release_object() {
    repo="$1"; req_tag="$2"
    if [ "$req_tag" != latest ]; then
        release_api="https://api.github.com/repos/$repo/releases/tags/$req_tag"
        fetch_metadata || fail "Could not fetch release $req_tag of $repo"
        return 0
    fi
    release_api="https://api.github.com/repos/$repo/releases/latest"
    if fetch_metadata; then return 0; fi
    message "Stage: /releases/latest unavailable; resolving newest release via /releases"
    rm -f "$STAGE/release.json"
    release_api="https://api.github.com/repos/$repo/releases?per_page=1"
    fetch_metadata || fail "Could not resolve the newest release of $repo"
    newest="$(grep -o '"tag_name": *"[^"]*"' "$STAGE/release.json" | head -n 1 | sed 's/.*: *"//; s/"$//')"
    [ -n "$newest" ] || fail "Could not determine the newest release tag of $repo"
    message "Stage: newest release tag is $newest"
    release_api="https://api.github.com/repos/$repo/releases/tags/$newest"
    fetch_metadata || fail "Could not fetch release $newest of $repo"
}

do_update() {
    variant="$(get_variant "${1:-}")"; tag="${2:-latest}"; repo="$(get_repo "${3:-}")"
    validate_tag "$tag"; validate_repo "$repo"
    triple="$(arch_target)"; case "$variant:$triple" in standard:riscv64*|standard:i686*) fail "Upstream has no standard asset for $triple";; esac
    lock_core; STAGE="$(mktemp -d "$CORE_DIR/.stage.XXXXXX")" || fail "Cannot allocate staging directory"
    message "Stage: fetching release metadata"
    fetch_release_object "$repo" "$tag"
    published_tag="$(jsonfilter -i "$STAGE/release.json" -e '@.tag_name')"
    case "$published_tag" in v*) check="${published_tag#v}";; *) check="$published_tag";; esac; case "$check" in ''|*[!A-Za-z0-9._-]*) fail "Release API returned invalid tag";; esac
    if [ "$tag" != latest ] && [ "$tag" != "$published_tag" ]; then fail "Release tag does not match requested version"; fi
    asset=''; apk_version=''
    jshn_library="${NIKKI_JSHN_LIBRARY:-/usr/share/libubox/jshn.sh}"
    [ -f "$jshn_library" ] || fail "jshn.sh is required to inspect release assets"
    set +u
    . "$jshn_library"; json_load "$(cat "$STAGE/release.json")"; json_select assets; json_get_keys indexes
    asset_core="clash-rs-$variant-$triple.tar.gz"
    distro="$(get_distro_info)"; darch="${distro%% *}"; dver="${distro#* }"
    core_digest=''; fork_exact=''; fork_snap=''; fork_2512=''; fork_2410=''
    for index in $indexes; do
        json_select "$index"; json_get_var name name
        if [ "$name" = "$asset_core" ]; then json_get_var digest digest; core_digest="$digest"; fi
        case "$name" in
            "nikki-rs_$darch-$dver.tar.gz") json_get_var url browser_download_url; fork_exact="$url";;
            "nikki-rs_$darch-SNAPSHOT.tar.gz") if [ -z "$fork_snap" ]; then json_get_var url browser_download_url; fork_snap="$url"; fi;;
            "nikki-rs_$darch-25.12.tar.gz") if [ -z "$fork_2512" ]; then json_get_var url browser_download_url; fork_2512="$url"; fi;;
            "nikki-rs_$darch-24.10.tar.gz") if [ -z "$fork_2410" ]; then json_get_var url browser_download_url; fork_2410="$url"; fi;;
            "nikki-rs_aarch64_generic-SNAPSHOT.tar.gz") if [ -z "$fork_snap" ]; then json_get_var url browser_download_url; fork_snap="$url"; fi;;
        esac
        json_select ..
    done
    if [ -n "$core_digest" ]; then
        asset="$asset_core"; url="https://github.com/$repo/releases/download/$tag/$asset"
        message "Stage: downloading $asset ($tag)"; fetch_archive || fail "Core download failed via proxy and direct fallback"
        case "$core_digest" in sha256:*) expected="${core_digest#sha256:}";; *) fail "Unexpected digest format from release API";; esac
        case "$expected" in ''|*[!a-fA-F0-9]*) fail "Invalid SHA256 digest";; esac; [ "${#expected}" -eq 64 ] || fail "Invalid SHA256 digest length"
        actual="$(sha256sum "$STAGE/core.tar.gz" | cut -d ' ' -f 1)"; [ "$actual" = "$expected" ] || fail "SHA256 digest mismatch"
        message "Stage: validating and extracting archive"
        member="$(tar -tzf "$STAGE/core.tar.gz" | grep -E '(^|/)clash-rs$' | head -n 1)"; [ -n "$member" ] || fail "Archive does not contain clash-rs"
        tar -xOzf "$STAGE/core.tar.gz" "$member" > "$STAGE/clash-rs" || fail "Extraction failed"
    elif [ -n "$fork_exact$fork_snap$fork_2512$fork_2410" ]; then
        if [ -n "$fork_exact" ]; then url="$fork_exact"; elif [ -n "$fork_snap" ]; then url="$fork_snap"; elif [ -n "$fork_2512" ]; then url="$fork_2512"; else url="$fork_2410"; fi
        asset="$(printf '%s\n' "$url" | sed -n 's|.*/||p')"
        message "Stage: downloading install archive $asset ($tag)"; fetch_archive || fail "Install archive download failed"
        apk_member="$(tar -tzf "$STAGE/core.tar.gz" | grep -E '(^|/)clash-rs-[0-9][^/]*\.apk$' | head -n 1)"
        [ -n "$apk_member" ] || fail "Archive does not contain a clash-rs package"
        tar -xOzf "$STAGE/core.tar.gz" "$apk_member" > "$STAGE/core.apk" || fail "Could not extract the core package"
        apk_version="$(printf '%s\n' "$apk_member" | sed -n 's/.*clash-rs-\([0-9][^/]*\)\.apk$/\1/p')"
        command -v apk >/dev/null 2>&1 || fail "apk is required to unpack $asset"
        mkdir -p "$STAGE/root"
        apk add --allow-untrusted --initdb --root "$STAGE/root" --quiet "$STAGE/core.apk" >/dev/null 2>&1 || fail "Could not unpack the core package"
        binary="$(find "$STAGE/root" -type f -name clash-rs | head -n 1)"
        [ -n "$binary" ] || fail "Package does not contain the clash-rs binary"
        cp "$binary" "$STAGE/clash-rs" || fail "Cannot stage the core binary"
        message "Stage: unpacked clash-rs package $apk_version"
    else
        fail "Release has neither a clash-rs tarball nor a nikki-rs install archive"
    fi
    chmod 755 "$STAGE/clash-rs"; "$STAGE/clash-rs" -v >/dev/null 2>&1 || fail "Downloaded core is not executable on this router"
    if [ -f "$RUN_DIR/config.yaml" ]; then timeout 35 "$STAGE/clash-rs" -d "$RUN_DIR" -t > "$STAGE/test.log" 2>&1 || { cat "$STAGE/test.log" >&2; fail "Downloaded core rejected current configuration or timed out"; }; fi
    WAS_RUNNING=0; if is_running; then WAS_RUNNING=1; fi; rm -f "$PREVIOUS" "$PREVIOUS_META"
    if [ -f "$ACTIVE" ]; then cp -p "$ACTIVE" "$PREVIOUS" || fail "Cannot back up previous override"; fi; if [ -f "$CURRENT_META" ]; then cp -p "$CURRENT_META" "$PREVIOUS_META" || fail "Cannot back up previous metadata"; fi
    mv -f "$STAGE/clash-rs" "$ACTIVE" || { restore_previous; fail "Could not install new core"; };
    printf 'variant=%s\ntag=%s\n' "$variant" "$tag" > "$CURRENT_META"
    if [ -n "$apk_version" ]; then printf 'apk_version=%s\n' "$apk_version" >> "$CURRENT_META"; fi
    if ! restart_running; then message "New core failed to start: restoring previous core"; restore_previous; restart_running || message "WARNING: automatic service recovery failed"; fail "Core update rolled back"; fi
    message "Core updated to $tag ($variant) from $repo${apk_version:+ / package $apk_version}"
}
check_version() {
    variant="$(get_variant "${1:-}")"; repo="$(get_repo "${2:-}")"; validate_repo "$repo"
    triple="$(arch_target)"; case "$variant:$triple" in standard:riscv64*|standard:i686*) fail "Upstream has no standard asset for $triple";; esac
    STAGE="$(mktemp -d "$CORE_DIR/.check.XXXXXX")" || fail "Cannot allocate staging directory"
    trap 'rm -rf "$STAGE"' EXIT
    installed="$(get_installed_tag)"; installed="${installed:-unknown}"
    message "Stage: checking latest release of $repo"
    fetch_release_object "$repo" latest
    tag="$(jsonfilter -i "$STAGE/release.json" -e '@.tag_name')"
    case "$tag" in v*) validate_tag "$tag";; *) validate_tag "v$tag";; esac
    jshn_library="${NIKKI_JSHN_LIBRARY:-/usr/share/libubox/jshn.sh}"
    [ -f "$jshn_library" ] || fail "jshn.sh is required to inspect release assets"
    set +u
    . "$jshn_library"; json_load "$(cat "$STAGE/release.json")"; json_select assets; json_get_keys indexes
    asset_core="clash-rs-$variant-$triple.tar.gz"
    distro="$(get_distro_info)"; darch="${distro%% *}"; dver="${distro#* }"
    core_found=0; fork_exact=''; fork_snap=''; fork_2512=''; fork_2410=''
    for index in $indexes; do
        json_select "$index"; json_get_var name name
        if [ "$name" = "$asset_core" ]; then core_found=1; fi
        case "$name" in
            "nikki-rs_$darch-$dver.tar.gz") json_get_var url browser_download_url; fork_exact="$url";;
            "nikki-rs_$darch-SNAPSHOT.tar.gz") if [ -z "$fork_snap" ]; then json_get_var url browser_download_url; fork_snap="$url"; fi;;
            "nikki-rs_$darch-25.12.tar.gz") if [ -z "$fork_2512" ]; then json_get_var url browser_download_url; fork_2512="$url"; fi;;
            "nikki-rs_$darch-24.10.tar.gz") if [ -z "$fork_2410" ]; then json_get_var url browser_download_url; fork_2410="$url"; fi;;
            "nikki-rs_aarch64_generic-SNAPSHOT.tar.gz") if [ -z "$fork_snap" ]; then json_get_var url browser_download_url; fork_snap="$url"; fi;;
        esac
        json_select ..
    done
    if [ "$core_found" = 1 ]; then
        if [ "$installed" = "$tag" ]; then avail=0; else avail=1; fi
        printf 'repo=%s\nvariant=%s\ninstalled_tag=%s\nlatest_tag=%s\nupdate_available=%s\nasset_available=%s\nfork_mode=0\n' "$repo" "$variant" "$installed" "$tag" "$avail"
        if [ "$avail" = 1 ]; then message "Update available: $installed -> $tag"; else message "Already up to date ($tag)"; fi
    elif [ -n "$fork_exact$fork_snap$fork_2512$fork_2410" ]; then
        if [ -n "$fork_exact" ]; then url="$fork_exact"; elif [ -n "$fork_snap" ]; then url="$fork_snap"; elif [ -n "$fork_2512" ]; then url="$fork_2512"; else url="$fork_2410"; fi
        asset="$(printf '%s\n' "$url" | sed -n 's|.*/||p')"
        message "Stage: checking core version inside $asset"; fetch_archive || fail "Could not download $asset"
        idx="$(tar -tzf "$STAGE/core.tar.gz" | grep -E '(^|/)index\.json$' | head -n 1)"
        [ -n "$idx" ] || fail "Archive has no index.json"
        tar -xOzf "$STAGE/core.tar.gz" "$idx" > "$STAGE/index.json" || fail "Could not read index.json"
        latest_apk="$(sed -n 's/.*"clash-rs" *: *"\([^"]*\)".*/\1/p' "$STAGE/index.json" | head -n 1)"
        [ -n "$latest_apk" ] || fail "index.json does not list clash-rs"
        installed_apk="$(get_installed_apk_version)"
        if [ -z "$installed_apk" ]; then installed_apk="$(printf '%s\n' "$installed" | sed 's/^v//')"; fi
        latest_base="$(printf '%s\n' "$latest_apk" | sed 's/_/-/; s/-r[0-9][0-9]*$//')"
        installed_base="$(printf '%s\n' "$installed_apk" | sed 's/_/-/; s/-r[0-9][0-9]*$//')"
        if [ "$installed_base" = "$latest_base" ]; then avail=0; else avail=1; fi
        printf 'repo=%s\nvariant=%s\ninstalled_tag=%s\ninstalled_apk_version=%s\nlatest_tag=%s\nlatest_apk_version=%s\nupdate_available=%s\nasset_available=%s\nfork_mode=1\n' "$repo" "$variant" "$installed" "$installed_apk" "$tag" "$latest_apk" "$avail"
        if [ "$avail" = 1 ]; then message "Update available: $installed_base -> $latest_base"; else message "Already up to date ($latest_base)"; fi
    else
        fail "Release has neither a clash-rs tarball nor a nikki-rs install archive"
    fi
}
do_rollback() {
    lock_core; [ -f "$ACTIVE" ] || fail "No override installed"; WAS_RUNNING=0; if is_running; then WAS_RUNNING=1; fi; STAGE="$(mktemp -d "$CORE_DIR/.stage.XXXXXX")" || fail "Cannot allocate staging directory"
    cp -p "$ACTIVE" "$STAGE/current"; [ ! -f "$CURRENT_META" ] || cp -p "$CURRENT_META" "$STAGE/current.meta"; restore_previous
    if ! restart_running; then mv -f "$STAGE/current" "$ACTIVE"; [ ! -f "$STAGE/current.meta" ] || mv -f "$STAGE/current.meta" "$CURRENT_META"; restart_running || message "WARNING: service could not be recovered"; fail "Rollback failed: restored newer core"; fi
    message "Rolled back to previous core (or packaged binary)"
}
start_operation() {
    op="$1"; shift; mkdir -p "$CORE_DIR"; mkdir "$LOCK" 2>/dev/null || fail "Another core operation is running"
    now="$(date +%s)"; tmp="$STATE.tmp.$$"; printf 'state=running\noperation=%s\nstarted=%s\nfinished=\nmessage=\n' "$op" "$now" > "$tmp"; mv -f "$tmp" "$STATE"
    ( sh "$0" __worker "$op" "${1:-}" "${2:-}" "${3:-}" </dev/null >> "$LOG" 2>&1 ) >/dev/null 2>&1 &
    printf 'operation=%s\nstate=running\n' "$op"
}
worker() {
    op="$2"; started="$(sed -n 's/^started=//p' "$STATE" 2>/dev/null || echo 0)"
    if [ "$op" = update ]; then sh "$0" __execute update "$3" "$4" "$5" || result=$?; else sh "$0" __execute rollback || result=$?; fi
    result="${result:-0}"; now="$(date +%s)"; if [ "$result" -eq 0 ]; then write_state success "$op" "$started" "$now" "completed"; else write_state failed "$op" "$started" "$now" "operation failed"; fi
    [ ! -d "$LOCK" ] || rmdir "$LOCK" 2>/dev/null || :; exit "$result"
}
execute_worker() { CORE_WORKER=1; export CORE_WORKER; trap 'exit 130' INT; trap 'exit 143' TERM; if [ "$2" = update ]; then do_update "$3" "$4" "$5"; else do_rollback; fi; }
case "${1:-}" in
 status) status;; log) log_output;; update) do_update "${2:-}" "${3:-}";; rollback) do_rollback;; start-update) variant="$(get_variant "${2:-}")"; tag="${3:-latest}"; repo="$(get_repo "${4:-}")"; validate_tag "$tag"; validate_repo "$repo"; start_operation update "$variant" "$tag" "$repo";; check-version) check_version "${2:-}" "${3:-}";; start-rollback) start_operation rollback;; __worker) worker "$@";; __execute) execute_worker "$@";; *) message "Usage: $0 {status|log|update [minimal|standard] [latest|TAG]|rollback|start-update VARIANT TAG [REPO]|check-version [VARIANT] [REPO]|start-rollback}"; exit 2;; esac
