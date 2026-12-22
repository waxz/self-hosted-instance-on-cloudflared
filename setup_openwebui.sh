#!/usr/bin/env bash
set -euo pipefail

# --- Environment Setup ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/bash_utils.sh"
source "$SCRIPT_DIR/rclone_store.sh"
VARFILE="/opt/config/.vars"

# Extract all environment variables
while IFS='=' read -r k v; do
    [ -z "$k" ] && continue
    export "$k=$v"
done < <(extract_all_env)

# Validate critical variables
for var in JSONBINKEY JSONBINURL JSONBINOPENWEBUIPATH OPENWEBUIRCLONEPATH; do
    if [ -z "${!var:-}" ]; then
        echo "❌ Error: $var is not set in $VARFILE."
        exit 1
    fi
 done

# ------------------ Configuration ------------------
PORT=38071
CONFIGPATH="/tmp/openwebui"
OPENWEBUI_LOG="/tmp/openwebui.log"
OPENWEBUI_PID_FILE="/tmp/openwebui.pid"
CLOUDFLARED_LOG="/tmp/cloudflared-tunnel-$PORT.log"
WAIT_TIMEOUT=60


# ---------------------------------------------------   
# --- 0. Root Check ---
if [ "$EUID" -ne 0 ]; then
    echo "❌ Please run this script with sudo or as root"
    exit 1
fi

# --- 1. Dependency Checks ---
echo "=== 1. Checking installations ==="
for cmd in python3 cloudflared rclone; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "❌ $cmd not found. Please install it first."
        exit 1
    fi
    echo "✅ $cmd is installed."
done

# --- 2. Port Cleanup ---
echo "=== 2. Clearing port $PORT ==="
free_port "$PORT"
echo "✅ Port $PORT is free."

# --- 3. Start cloudflared tunnel ---
echo "=== 3. Starting cloudflared tunnel ==="
/bin/setup_cftunnel.sh "$PORT"

# --- 4. Wait for Public URL ---
echo "=== 4. Waiting up to $WAIT_TIMEOUT seconds for cloudflared public URL..."
ELAPSED=0
PUBLIC_URL=""
create_cf_tunnel  $PORT PUBLIC_URL
if [ -z "$PUBLIC_URL" ]; then
    echo "❌ Failed to detect public URL. Check log: $CLOUDFLARED_LOG"
    exit 1
fi




echo "✅ Detected public URL: $PUBLIC_URL"

# --- 5. Restore Open-webui data from rclone remote ---
echo "=== 5. Restoring Open-webui data from rclone remote ==="
mkdir -p "$CONFIGPATH/data" /tmp/.rclone_cache

rclone_require
rclone_prepare_remote_dir "$OPENWEBUIRCLONEPATH"
rclone_restore_from_remote "$OPENWEBUIRCLONEPATH" "$CONFIGPATH/data"

if ! command -v inotifywait >/dev/null 2>&1; then
    echo "❌ 'inotify-tools' is missing. Please run: apt-get install -y inotify-tools"
    exit 1
fi

trap 'echo "🛑 Script stopping! Final sync..."; sync_to_cloud; exit' SIGINT SIGTERM EXIT

(
    echo "👀 Listening for completed file writes..."
    while true; do
        inotifywait -r -e close_write,moved_to,delete "$CONFIGPATH/data" --exclude ".*\.log" -qq
        while true; do
            if inotifywait -r -e close_write,moved_to,delete "$CONFIGPATH/data" --exclude ".*\.log" -qq -t 5; then
                echo "⏳ Detected ongoing activity, resetting timer..."
                continue
            else
                break
            fi
        done
        echo "⬆️ Syncing data to remote store..."
        rclone_sync_remote "$CONFIGPATH/data" "$OPENWEBUIRCLONEPATH"
        echo "✅ Sync complete at $(date)"
    done
) &
BG_PID=$!
trap "kill $BG_PID 2>/dev/null; echo '🛑 Script stopping! Final sync...'; rclone_sync_remote \"$CONFIGPATH/data\" \"$OPENWEBUIRCLONEPATH\"; echo \"✅ Sync complete at \$(date)\"; exit" SIGINT SIGTERM EXIT

echo "✅ Live Sync Active: Triggered 5s after file activity stops."

# Wait for remote restore
sleep 3
echo "✅ Remote data restore complete"

# --- 6. Start Open-webui service ---
echo "=== 6. Starting Open-webui service ==="
[ -f "$VENV_PATH/bin/activate" ] && source "$VENV_PATH/bin/activate" || true

kill_program "open-webui serve --port" 2>/dev/null || true

# Signs login tokens, so it must be private. Set OPENWEBUI_SECRET_KEY in .vars,
# or a random one is generated once and kept on this machine.
SECRET_FILE="/opt/config/.openwebui_secret"
if [ -z "${OPENWEBUI_SECRET_KEY:-}" ]; then
    [ -s "$SECRET_FILE" ] || (umask 077; head -c 32 /dev/urandom | base64 >"$SECRET_FILE")
    OPENWEBUI_SECRET_KEY=$(cat "$SECRET_FILE")
fi

WEBUI_SECRET_KEY="$OPENWEBUI_SECRET_KEY" DATA_DIR="$CONFIGPATH/data" nohup open-webui serve --port "$PORT" --host 127.0.0.1 >"$OPENWEBUI_LOG" 2>&1 &
echo $! > "$OPENWEBUI_PID_FILE"

# Wait for service to start
sleep 5
echo "✅ Open-webui started (PID: $(cat "$OPENWEBUI_PID_FILE"))"

# --- 7. Final Output & JSON Update ---
echo
echo "=== Setup complete ==="
echo "Local:         127.0.0.1:$PORT"
echo "Public URL:    $PUBLIC_URL"
echo "Logs:          $CLOUDFLARED_LOG | $OPENWEBUI_LOG"
echo
echo "Updating JSONBIN..."

curl -sf "$JSONBINURL/$JSONBINOPENWEBUIPATH/?key=$JSONBINKEY&q=url" -d "$PUBLIC_URL" && \
    echo "✅ JSONBIN updated" || echo "⚠️  JSONBIN update failed"

echo
echo "✅ All services running"
