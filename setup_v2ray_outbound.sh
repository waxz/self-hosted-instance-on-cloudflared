#!/usr/bin/env bash
# Switch the proxy's outbound between "direct" and "tor". The choice persists across reboots.
set -euo pipefail

MODE="${1:-direct}"
case "$MODE" in direct | tor) ;; *) echo "Usage: $0 [direct|tor]" >&2; exit 2 ;; esac
[ "$EUID" -eq 0 ] || { echo "❌ Please run this script with sudo or as root" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/setup_v2ray_vless.sh"

if [ "$MODE" = tor ] && ! ss -ltn | grep -q ":9060 "; then
    die "Tor is not listening on port 9060. Run setup_tor.sh first."
fi
[ -f "$CONFIG_PATH" ] || die "$CONFIG_PATH not found. Run setup_v2ray_vless.sh first."

mkdir -p "$(dirname "$OUTBOUND_FILE")" "$RUN_DIR"
echo "$MODE" >"$OUTBOUND_FILE"

# Rebuild from the running config so the client secret does not change.
PROTOCOL=$(jq -r '.inbounds[0].protocol' "$CONFIG_PATH")
TRANSPORT=$(jq -r '.inbounds[0].streamSettings.network' "$CONFIG_PATH")
PORT=$(jq -r '.inbounds[0].port' "$CONFIG_PATH")
PROXY_PATH=$(jq -r '.inbounds[0].streamSettings | .[.network + "Settings"].path' "$CONFIG_PATH")
secret=$(jq -r '.inbounds[0].settings.clients[0] | .id // .password' "$CONFIG_PATH")

install_core
write_config "$secret"
start_core || { tail -n 20 "$LOG_FILE"; die "$CORE failed to start."; }

echo "✅ Outbound mode: $MODE. Check your IP at https://www.showmyip.com/"
