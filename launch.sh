#!/usr/bin/env bash
# Unified launcher: pick components by name or from a menu, then install, start
# and enable them at boot. See `./launch.sh --help`.
set -euo pipefail

export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SRC_DIR/bash_utils.sh"

BIN_DIR="${BIN_DIR:-/bin}" # the setup scripts expect each other here
CONFIG_DIR="${CONFIG_DIR:-/opt/config}"
CRON_FILE="${CRON_FILE:-/etc/cron.d/cron_proxy_jobs}"
LOG_DIR="${LOG_DIR:-/var/log/self-host}"
GOST_BASHRC="${GOST_BASHRC:-/home/ubuntu/.bashrc}" # read by the gost scripts
ENABLED_FILE="$CONFIG_DIR/.enabled"

# name | script | run mode (fg, bg = never returns, none) | description
# Listed in start order: tor comes before proxy so the proxy never starts direct.
COMPONENTS="
tor|setup_tor.sh|fg|Route the proxy's traffic through Tor
proxy|setup_v2ray_vless.sh|fg|VLESS / VMess / Trojan behind a Cloudflare tunnel
ttyd|setup_ttyd.sh|fg|Web terminal
openlist|setup_openlist.sh|bg|OpenList file server with WebDAV
openwebui|setup_openwebui.sh|fg|Open WebUI (install open-webui first)
vaultwarden|setup_vaultwarden.sh|bg|Vaultwarden password manager (needs Docker)
1panel|setup_1panel.sh|fg|1Panel server panel
gost-cf|proxy_gost_cf.sh|bg|gost proxy, SSH and terminal over Cloudflare
gost-pinggy|proxy_gost_pinggy.sh|bg|gost proxy and SSH over Pinggy
autoreboot|vps_auto_reboot.sh|none|Reboot when the network is down (checked every 3 min)
"

die() { echo "❌ $*" >&2; exit 1; }
names() { echo "$COMPONENTS" | awk -F'|' 'NF { print $1 }'; }
field() { echo "$COMPONENTS" | awk -F'|' -v n="$1" -v f="$2" '$1 == n { print $f }'; }
has() { [[ " ${SELECTED[*]-} " == *" $1 "* ]]; }

usage() {
    cat <<USAGE
Usage: sudo ./launch.sh [options] [component...]
With no component, a menu is shown.

  --all               every component
  --protocol=NAME     proxy protocol: vless | vmess | trojan (saved to .vars)
  --transport=NAME    proxy transport: ws | httpupgrade (saved to .vars)
  --no-start          install and enable at boot, but do not start now
  --no-boot           install and start now, but do not enable at boot
  --disable           remove the named components from boot (does not stop them)
  --dry-run           check settings and show the plan without changing anything
  --list              list components and which are enabled
  -h, --help

Components:
$(list)
USAGE
}

list() {
    local n mark
    for n in $(names); do
        mark=" "
        grep -qx "$n" "$ENABLED_FILE" 2>/dev/null && mark="*"
        printf '  %s %-12s %s\n' "$mark" "$n" "$(field "$n" 4)"
    done
    echo "  (* = enabled at boot)"
}

menu() {
    local all n i=1 answer pick
    mapfile -t all < <(names)
    echo "Select components:"
    for n in "${all[@]}"; do
        printf '  %2d) %-12s %s\n' "$i" "$n" "$(field "$n" 4)"
        i=$((i + 1))
    done
    read -rp "Numbers or names, separated by spaces ('all', or empty to quit): " answer
    for pick in ${answer//,/ }; do
        if [ "$pick" = all ]; then
            SELECTED+=("${all[@]}")
        elif [[ "$pick" =~ ^[0-9]+$ ]]; then
            ((pick >= 1 && pick <= ${#all[@]})) || die "No component number $pick"
            SELECTED+=("${all[pick - 1]}")
        else
            SELECTED+=("$pick")
        fi
    done
    [ ${#SELECTED[@]} -gt 0 ] || exit 0

    if has proxy; then
        read -rp "Proxy protocol [vless/vmess/trojan, empty keeps current]: " PROTOCOL_ARG
        read -rp "Proxy transport [ws/httpupgrade, empty keeps current]: " TRANSPORT_ARG
    fi
}

required_vars() {
    case "$1" in
        proxy) echo JSONBINKEY JSONBINURL JSONBINV2RAYPATH ;;
        ttyd) echo JSONBINKEY JSONBINURL JSONBINAWSTTYDPATH ;;
        openlist) echo JSONBINKEY JSONBINURL JSONBINOPENLISTPATH OPENLISTRCLONEPATH FILEN_EMAIL FILEN_PASSWORD ;;
        openwebui) echo JSONBINKEY JSONBINURL JSONBINAWSTTYDPATH JSONBINOPENWEBUIPATH OPENWEBUIRCLONEPATH ;;
        vaultwarden) echo JSONBINKEY JSONBINURL JSONBINV2RAYPATH JSONBINAWSTTYDPATH JSONBINVAULTWARDENPATH JSONBINVAULTWARDENDATAPATH ;;
        1panel) echo JSONBINKEY JSONBINURL JSONBINAWSTTYDPATH JSONBINAWS_PANEL_PATH ;;
    esac
}

# Fail before anything is installed, and report every problem at once.
check_settings() {
    local n v k val problems=0 vars=""
    [ -f "$VARFILE" ] && vars=$(extract_all_env)
    for n in "${SELECTED[@]}"; do
        for k in $(required_vars "$n"); do
            val=$(echo "$vars" | sed -n "s/^$k=//p" | tail -n1)
            [ -n "$val" ] || { echo "❌ $n: set $k in .vars"; problems=1; }
        done
        case "$n" in
            gost-*)
                v="JSONBINKEY GOST_PASSWORD"
                [ "$n" = gost-pinggy ] && v="$v PINGGY_TOKEN PINGGY_SSH_TOKEN"
                for k in $v; do
                    grep -q "^export $k=." "$GOST_BASHRC" 2>/dev/null ||
                        { echo "❌ $n: add 'export $k=...' to $GOST_BASHRC"; problems=1; }
                done
                ;;
            openwebui) command -v open-webui >/dev/null || [ -n "$(echo "$vars" | sed -n 's/^VENV_PATH=//p')" ] ||
                { echo "❌ openwebui: install open-webui first, or set VENV_PATH in .vars"; problems=1; } ;;
            vaultwarden) command -v docker >/dev/null || { echo "❌ vaultwarden: install Docker first"; problems=1; } ;;
        esac
    done
    case "$PROTOCOL_ARG" in "" | vless | vmess | trojan) ;; *) echo "❌ Unknown protocol: $PROTOCOL_ARG"; problems=1 ;; esac
    case "$TRANSPORT_ARG" in "" | ws | httpupgrade) ;; *) echo "❌ Unknown transport: $TRANSPORT_ARG"; problems=1 ;; esac
    return $problems
}

# Binaries the selected components need but their own scripts do not install.
binaries_for() {
    case "$1" in
        proxy | 1panel | vaultwarden) echo cloudflared ;;
        ttyd) echo cloudflared ttyd ;;
        openlist) echo cloudflared openlist filen rclone ;;
        openwebui) echo cloudflared rclone ;;
        gost-cf) echo cloudflared gost websocat ttyd ;;
        gost-pinggy) echo gost ;;
    esac
}

packages_for() {
    echo curl jq iproute2 psmisc cron
    case "$1" in
        openlist) echo inotify-tools moreutils apache2-utils unzip ;;
        openwebui) echo inotify-tools python3 ;;
        vaultwarden) echo inotify-tools ;;
        tor) echo netcat-openbsd gpg wget ;;
    esac
}

download() { # url destination
    local tmp
    tmp=$(mktemp)
    curl -fSL --retry 3 -o "$tmp" "$1" || { rm -f "$tmp"; return 1; }
    install -m 755 "$tmp" "$2"
    rm -f "$tmp"
}

install_binary() {
    command -v "$1" >/dev/null 2>&1 && return 0
    echo "=== Installing $1 ==="
    local gh=https://github.com tmp
    case "$1" in
        cloudflared) download "$gh/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64" "$BIN_DIR/cloudflared" ;;
        ttyd) download "$gh/tsl0922/ttyd/releases/latest/download/ttyd.x86_64" "$BIN_DIR/ttyd" ;;
        websocat) download "$gh/vi/websocat/releases/latest/download/websocat.x86_64-unknown-linux-musl" "$BIN_DIR/websocat" ;;
        rclone) curl -fsSL https://rclone.org/install.sh | bash ;;
        filen) curl -fsSL https://filen.io/cli.sh | bash && install -m 755 "$HOME/.filen-cli/bin/filen" "$BIN_DIR/filen" ;;
        openlist | gost)
            tmp=$(mktemp -d)
            if [ "$1" = openlist ]; then
                gh_install OpenListTeam/OpenList openlist-linux-amd64.tar.gz "$tmp/a.tgz"
            else
                gh_install go-gost/gost linux_amd64.tar.gz "$tmp/a.tgz"
            fi
            tar -xzf "$tmp/a.tgz" -C "$tmp" && install -m 755 "$tmp/$1" "$BIN_DIR/$1"
            rm -rf "$tmp"
            ;;
    esac
}

install_dependencies() {
    local n pkgs bins b missing=()
    pkgs=$(for n in "${SELECTED[@]}"; do packages_for "$n"; done | tr ' ' '\n' | sort -u)
    for b in $pkgs; do
        dpkg -s "$b" >/dev/null 2>&1 || missing+=("$b")
    done
    if [ ${#missing[@]} -gt 0 ]; then
        echo "=== Installing packages: ${missing[*]} ==="
        apt-get update && apt-get install -y "${missing[@]}"
    fi
    bins=$(for n in "${SELECTED[@]}"; do binaries_for "$n"; done | tr ' ' '\n' | sort -u)
    [ -z "$bins" ] || [ "$(uname -m)" = x86_64 ] || die "Automatic downloads support x86_64 only."
    for b in $bins; do
        install_binary "$b" || die "Could not install $b"
    done
}

set_var() { # name value
    local tmp
    tmp=$(mktemp)
    grep -vE "^(export +)?$1=" "$VARFILE" >"$tmp" || true
    [ -z "$(tail -c1 "$tmp")" ] || echo >>"$tmp"
    echo "export $1=$2" >>"$tmp"
    cat "$tmp" >"$VARFILE" # keeps the file's owner and permissions
    rm -f "$tmp"
}

install_files() {
    mkdir -p "$BIN_DIR" "$CONFIG_DIR"
    install -m 755 "$SRC_DIR"/*.sh "$BIN_DIR/"
    install -m 644 "$SRC_DIR"/*.yml "$CONFIG_DIR/"
    [ -z "$PROTOCOL_ARG" ] || set_var PROTOCOL "$PROTOCOL_ARG"
    [ -z "$TRANSPORT_ARG" ] || set_var TRANSPORT "$TRANSPORT_ARG"
    [ "$VARFILE" = "$CONFIG_DIR/.vars" ] || install -m 600 "$VARFILE" "$CONFIG_DIR/.vars"
}

# Components already enabled, including jobs from an older hand-installed cron file.
enabled_now() {
    local n
    if [ -f "$ENABLED_FILE" ]; then
        cat "$ENABLED_FILE"
    elif [ -f "$CRON_FILE" ]; then
        for n in $(names); do
            grep -qE "^[^#].*/$(field "$n" 2)( |$)" "$CRON_FILE" && echo "$n"
        done
    fi
    return 0
}

write_schedule() { # enabled component names
    local n script tmp
    mkdir -p "$CONFIG_DIR" "$(dirname "$CRON_FILE")"
    printf '%s\n' "$@" | sed '/^$/d' >"$ENABLED_FILE"
    tmp=$(mktemp)
    {
        echo "# Generated by launch.sh. Change it with launch.sh, not by hand."
        echo "SHELL=/bin/bash"
        for n in $(names); do
            grep -qx "$n" "$ENABLED_FILE" || continue
            script="$BIN_DIR/$(field "$n" 2)"
            case "$n" in
                tor) ;; # Tor is a system service; the proxy remembers to use it.
                autoreboot) echo "*/3 * * * * root $script" ;;
                proxy)
                    echo "@reboot root $script"
                    echo "*/5 * * * * root $script --if-down >/dev/null"
                    ;;
                *) echo "@reboot root $script" ;;
            esac
        done
    } >"$tmp"
    install -m 644 "$tmp" "$CRON_FILE"
    rm -f "$tmp"
    systemctl restart cron >/dev/null 2>&1 || service cron restart >/dev/null 2>&1 ||
        echo "⚠️  Could not restart cron; boot jobs need a running cron service."
}

start_component() {
    local n="$1" script mode log
    script="$BIN_DIR/$(field "$n" 2)"
    mode=$(field "$n" 3)
    [ "$mode" != none ] || return 0
    echo
    echo "=============== $n ==============="
    if [ "$mode" = bg ]; then
        mkdir -p "$LOG_DIR" && chmod 700 "$LOG_DIR"
        log="$LOG_DIR/$n.log"
        pkill -f "bash $script\$" 2>/dev/null || true # a previous run's loop
        nohup setsid bash "$script" >"$log" 2>&1 </dev/null &
        sleep "${BG_WAIT:-5}"
        kill -0 $! 2>/dev/null || { tail -n 10 "$log"; return 1; }
        echo "Running in the background. Log: $log"
    else
        bash "$script"
    fi
}

main() {
    local start=1 boot=1 disable=0 dry=0 arg n ordered=() failed=()
    SELECTED=()
    PROTOCOL_ARG=""
    TRANSPORT_ARG=""

    for arg in "$@"; do
        case "$arg" in
            -h | --help) usage; return 0 ;;
            --list) list; return 0 ;;
            --all) mapfile -t SELECTED < <(names) ;;
            --protocol=*) PROTOCOL_ARG="${arg#*=}" ;;
            --transport=*) TRANSPORT_ARG="${arg#*=}" ;;
            --no-start) start=0 ;;
            --no-boot) boot=0 ;;
            --disable) disable=1 ;;
            --dry-run) dry=1 ;;
            -*) die "Unknown option: $arg (see --help)" ;;
            *) SELECTED+=("$arg") ;;
        esac
    done
    if [ ${#SELECTED[@]} -eq 0 ]; then
        [ -t 0 ] || die "Name at least one component (see --help)."
        menu
    fi
    for n in "${SELECTED[@]}"; do
        [ -n "$(field "$n" 1)" ] || die "Unknown component: $n (see --list)"
    done
    [ "$dry" = 1 ] || [ "$EUID" -eq 0 ] || die "Please run with sudo or as root"

    if [ "$disable" = 1 ]; then
        local keep=()
        for n in $(enabled_now); do has "$n" || keep+=("$n"); done
        echo "Disabling at boot: ${SELECTED[*]}"
        [ "$dry" = 1 ] && return 0
        write_schedule "${keep[@]-}"
        if has tor; then
            echo direct >"$CONFIG_DIR/.outbound_mode"
            echo "The proxy will connect directly from its next start."
        fi
        echo "Running processes were not stopped."
        return 0
    fi

    # Tor only makes sense with the proxy.
    if has tor && ! has proxy; then SELECTED+=(proxy); fi
    for n in $(names); do has "$n" && ordered+=("$n"); done
    SELECTED=("${ordered[@]}")

    VARFILE="$SRC_DIR/.vars"
    [ -f "$VARFILE" ] || VARFILE="$CONFIG_DIR/.vars"
    check_settings || die "Fix the settings above, then run again. Nothing was changed."

    echo "Components: ${SELECTED[*]}"
    echo "Settings:   $VARFILE"
    echo "Start now:  $([ $start = 1 ] && echo yes || echo no), enable at boot: $([ $boot = 1 ] && echo yes || echo no)"
    [ "$dry" = 1 ] && return 0
    [ -f "$VARFILE" ] || install -D -m 600 /dev/null "$VARFILE"

    install_dependencies
    install_files
    # Recorded before anything starts, so a failed Tor setup blocks traffic
    # instead of silently sending it directly.
    has tor && echo tor >"$CONFIG_DIR/.outbound_mode"

    if [ "$boot" = 1 ]; then
        # shellcheck disable=SC2046
        write_schedule $( (enabled_now; printf '%s\n' "${SELECTED[@]}") | sort -u)
    fi

    if [ "$start" = 1 ]; then
        for n in "${SELECTED[@]}"; do
            start_component "$n" || failed+=("$n")
        done
    fi

    echo
    [ ${#failed[@]} -eq 0 ] || die "Failed to start: ${failed[*]}"
    echo "✅ Done."
}

main "$@"
