#!/usr/bin/env bash
# Proxy server (Xray or V2Ray) behind a Cloudflare quick tunnel.
#
#   PROTOCOL  = vless (default) | vmess | trojan
#   TRANSPORT = ws (default) | httpupgrade (Xray only)
#
# Set them in the environment or in .vars; the environment wins.
set -euo pipefail

# cron only provides /usr/bin:/bin, but Xray and V2Ray install to /usr/local/bin.
export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/bash_utils.sh"

# ------------------ Configuration ------------------
VARFILE="${VARFILE:-/opt/config/.vars}"
PORT="${PORT:-10000}"
PROXY_PATH="${PROXY_PATH:-/ray}"
CONFIG_PATH="/usr/local/etc/proxy/config.json"
RUN_DIR="/run/proxy" # root only: PID, log and subscription files
PID_FILE="$RUN_DIR/proxy.pid"
LOG_FILE="$RUN_DIR/proxy.log"
SUB_PATH="$RUN_DIR/sub.txt"
OUTBOUND_FILE="/opt/config/.outbound_mode" # written by setup_v2ray_outbound.sh
UPLOADED="$RUN_DIR/uploaded"               # exists once the subscription is stored
# ---------------------------------------------------

die() { echo "❌ $*" >&2; exit 1; }

load_vars() {
    local env_protocol="${PROTOCOL:-}" env_transport="${TRANSPORT:-}" k v
    while IFS='=' read -r k v; do
        [ -z "$k" ] && continue
        export "$k=$v"
    done < <(extract_all_env)

    PROTOCOL="${env_protocol:-${PROTOCOL:-vless}}"
    TRANSPORT="${env_transport:-${TRANSPORT:-ws}}"

    for k in JSONBINKEY JSONBINURL JSONBINV2RAYPATH; do
        [ -n "${!k:-}" ] || die "$k is not set in $VARFILE."
    done
    case "$PROTOCOL" in vless | vmess | trojan) ;; *) die "Unsupported PROTOCOL: $PROTOCOL" ;; esac
    case "$TRANSPORT" in ws | httpupgrade) ;; *) die "Unsupported TRANSPORT: $TRANSPORT" ;; esac
}

install_core() {
    local c
    for c in curl jq ss fuser; do
        command -v "$c" >/dev/null 2>&1 && continue
        apt-get update && apt-get install -y curl jq iproute2 psmisc
        break
    done

    if command -v xray >/dev/null 2>&1; then
        CORE=xray
    elif command -v v2ray >/dev/null 2>&1; then
        CORE=v2ray
    else
        echo "=== Installing Xray-core ==="
        local installer
        installer=$(mktemp)
        curl -fsSL -o "$installer" https://github.com/XTLS/Xray-install/raw/main/install-release.sh
        bash "$installer" install
        rm -f "$installer"
        CORE=xray
    fi

    if [ "$TRANSPORT" = httpupgrade ] && [ "$CORE" != xray ]; then
        die "TRANSPORT=httpupgrade needs Xray."
    fi
}

outbound_mode() {
    local mode
    mode=$(cat "$OUTBOUND_FILE" 2>/dev/null || true)
    echo "${mode:-direct}"
}

# Prints the server config. $1 = secret (UUID, or password for trojan).
build_config() {
    jq -n \
        --arg protocol "$PROTOCOL" --arg transport "$TRANSPORT" --arg secret "$1" \
        --arg path "$PROXY_PATH" --arg mode "$(outbound_mode)" --argjson port "$PORT" '
    {
      log: { access: "none", loglevel: "warning" },
      inbounds: [ {
        listen: "127.0.0.1", port: $port, protocol: $protocol,
        settings: (
          if $protocol == "vless" then { clients: [ { id: $secret } ], decryption: "none" }
          elif $protocol == "vmess" then { clients: [ { id: $secret, alterId: 0 } ] }
          else { clients: [ { password: $secret } ] } end),
        streamSettings: { network: $transport, ($transport + "Settings"): { path: $path } }
      } ],
      outbounds: [
        (if $mode == "tor"
         then { tag: "out", protocol: "socks", settings: { servers: [ { address: "127.0.0.1", port: 9060 } ] } }
         else { tag: "out", protocol: "freedom", settings: {} } end),
        { tag: "block", protocol: "blackhole" }
      ],
      routing: {
        # Resolving names locally in tor mode would leak DNS.
        domainStrategy: (if $mode == "tor" then "AsIs" else "IPOnDemand" end),
        rules: [
          { type: "field", outboundTag: "block", domain: [ "full:localhost", "full:metadata.google.internal" ] },
          # Clients must not reach this host, its LAN or cloud metadata (169.254.169.254).
          { type: "field", outboundTag: "block", ip: [
              "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
              "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4",
              "::/128", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8" ] }
        ]
      }
    }'
}

# Prints the client share link. $1 = secret, $2 = public host, $3 = node name.
build_link() {
    local secret="$1" host="$2" name="$3" path
    path=$(jq -rn --arg p "$PROXY_PATH" '$p | @uri')

    if [ "$PROTOCOL" = vmess ]; then
        printf 'vmess://%s\n' "$(jq -cn --arg id "$secret" --arg host "$host" --arg name "$name" \
            --arg net "$TRANSPORT" --arg path "$PROXY_PATH" \
            '{v:"2", ps:$name, add:$host, port:"443", id:$id, aid:"0", scy:"auto", net:$net,
              type:"none", host:$host, path:$path, tls:"tls", sni:$host}' | base64 -w0)"
        return
    fi

    local extra=""
    [ "$PROTOCOL" = vless ] && extra="encryption=none&"
    printf '%s://%s@%s:443?%ssecurity=tls&sni=%s&type=%s&host=%s&path=%s#%s\n' \
        "$PROTOCOL" "$secret" "$host" "$extra" "$host" "$TRANSPORT" "$host" "$path" "$name"
}

write_config() {
    local tmp
    mkdir -p "$(dirname "$CONFIG_PATH")"
    tmp=$(mktemp "$CONFIG_PATH.XXXXXX")
    build_config "$1" >"$tmp"
    # Readable by the unprivileged proxy user only.
    chown "root:$(id -gn nobody)" "$tmp"
    chmod 640 "$tmp"
    mv "$tmp" "$CONFIG_PATH"
}

start_core() {
    stop_daemon "$CORE" "$PID_FILE"
    start_daemon "$CORE" "$PID_FILE" "$LOG_FILE" \
        "setpriv --reuid=nobody --regid=$(id -gn nobody) --clear-groups $(command -v "$CORE") run -c $CONFIG_PATH"
}

wait_for_port() {
    local i
    for i in $(seq 1 50); do
        ss -ltn | grep -q "127.0.0.1:$PORT " && return 0
        sleep 0.2
    done
    return 1
}

upload_subscription() {
    # The key goes in a header read from a file descriptor, so it stays out of
    # URLs, access logs, `ps` output and our own logs.
    curl -fsS --retry 5 --retry-delay 3 --retry-all-errors --max-time 30 \
        -H @<(printf 'Authorization: Bearer %s\n' "$JSONBINKEY") \
        --data-binary @"$SUB_PATH" \
        "$JSONBINURL/$JSONBINV2RAYPATH/?q=sub" || return 1
    echo
}

is_healthy() {
    [ -s "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null &&
        ss -ltn | grep -q "127.0.0.1:$PORT " &&
        pgrep -f "cloudflared tunnel --url http://127.0.0.1:$PORT " >/dev/null
}

# --if-down (used by cron): do nothing unless something needs repair.
main() {
    [ "$EUID" -eq 0 ] || die "Please run this script with sudo or as root"
    umask 077
    mkdir -p "$RUN_DIR"
    # One run at a time. -o keeps the daemons from inheriting the lock.
    if [ -z "${PROXY_LOCKED:-}" ]; then
        PROXY_LOCKED=1 exec flock -n -o "$RUN_DIR/lock" bash "${BASH_SOURCE[0]}" "$@"
    fi
    load_vars
    if [ "${1:-}" = --if-down ] && is_healthy; then
        [ -f "$UPLOADED" ] && return 0
        upload_subscription && touch "$UPLOADED"
        return
    fi
    command -v cloudflared >/dev/null 2>&1 || die "cloudflared not found. Please install it first."
    install_core
    rm -f "$UPLOADED"

    echo "=== Clearing port $PORT ==="
    service v2ray stop >/dev/null 2>&1 || true
    service xray stop >/dev/null 2>&1 || true
    stop_daemon "$CORE" "$PID_FILE"
    free_port "$PORT" "(xray|v2ray) run"

    local secret
    secret=$(cat /proc/sys/kernel/random/uuid)

    echo "=== Starting $CORE ($PROTOCOL + $TRANSPORT, outbound: $(outbound_mode)) ==="
    umask 022
    write_config "$secret"
    umask 077
    start_core || { tail -n 20 "$LOG_FILE"; die "$CORE failed to start."; }
    wait_for_port || { tail -n 20 "$LOG_FILE"; die "$CORE is not listening on 127.0.0.1:$PORT."; }

    echo "=== Starting cloudflared ==="
    local url=""
    create_cf_tunnel "$PORT" url
    [ -n "$url" ] || die "No public URL. Check /tmp/cloudflared-tunnel-$PORT.log"

    local host link
    host="${url#*://}"
    host="${host%%/*}"
    link=$(build_link "$secret" "$host" "cf-$PROTOCOL-$TRANSPORT")
    printf '%s\n' "$link" | base64 -w0 >"$SUB_PATH"

    echo
    echo "=== Complete: $PROTOCOL + $TRANSPORT ==="
    echo "$link"
    echo
    echo "=== Uploading subscription ==="
    upload_subscription || die "Upload to JSONBIN failed; the link above still works."
    touch "$UPLOADED"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
