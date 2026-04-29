#!/usr/bin/env bash
set -euo pipefail

# --- Dependency Import & Environment Setup ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/bash_utils.sh"
source "$SCRIPT_DIR/rclone_store.sh"
VARFILE="/opt/config/.vars"

# Extract all environment variables from the helper function
while IFS='=' read -r k v; do
    [ -z "$k" ] && continue
    export "$k=$v"
done < <(extract_all_env)

# Validate essential environment variables
for var in JSONBINKEY JSONBINURL OPENLISTRCLONEPATH FILEN_EMAIL FILEN_PASSWORD; do
    echo "Checking $var..."
    if [ -z "${!var}" ]; then
        echo "❌ Error: $var is not set in $VARFILE."
        exit 1
    fi
 done

# ------------------ Configuration ------------------
PORT=5244
FILEN_PORT=5255
RCLONE_R2_1_PORT=5260
RCLONE_R2_2_PORT=5261

CLOUDFLARED_LOG="/tmp/cloudflared-tunnel-$PORT.log"
OPENLIST_LOG="/tmp/openlist-$PORT.log"
FILEN_LOG="/tmp/filen-$FILEN_PORT.log"
RCLONE_R2_1_LOG="/tmp/rclone-$RCLONE_R2_1_PORT.log"
RCLONE_R2_2_LOG="/tmp/rclone-$RCLONE_R2_2_PORT.log"

WAIT_TIMEOUT=60

CONFIGPATH="/tmp/openlist_data"
mkdir -p "$CONFIGPATH"

echo "=== 1. Restoring OpenList data from rclone remote ==="
rclone_require
rclone_prepare_remote_dir "$OPENLISTRCLONEPATH"
rclone_restore_from_remote "$OPENLISTRCLONEPATH" "$CONFIGPATH/data"

if [ ! -d "$CONFIGPATH/data" ] || [ -z "$(ls -A "$CONFIGPATH/data" 2>/dev/null)" ]; then
    echo "Remote store is empty, initializing new openlist config"
    mkdir -p "$CONFIGPATH/data"
    cd "$CONFIGPATH" && openlist admin set "$JSONBINKEY"
fi

echo "=== 2. Setting up OpenList Configuration ==="

kill_program "openlist server"
# openlist admin set "$JSONBINKEY" --data /tmp/openlist_data/data

cat "$CONFIGPATH/data/config.json" | jq '.log.name="/tmp/.openlist/log.log"' | sponge "$CONFIGPATH/data/config.json"
if [ -d "$CONFIGPATH/data/log" ]; then
    echo "removing log directory"
    rm -rf "$CONFIGPATH/data/log"
fi

rclone_sync_remote "$CONFIGPATH/data" "$OPENLISTRCLONEPATH"

nohup setsid bash -c "cd $CONFIGPATH && openlist server" >"$OPENLIST_LOG" 2>&1 &
sleep 3

echo "=== 3. Starting Filen WebDAV Server ==="
kill_program "filen webdav"
kill_program "rclone serve webdav"
nohup setsid bash -c "filen webdav --email $FILEN_EMAIL --password $FILEN_PASSWORD --w-user $JSONBINKEY --w-password $JSONBINKEY --w-port $FILEN_PORT" > "$FILEN_LOG" 2>&1 &

htpasswd -cb /opt/config/htpasswd admin $JSONBINKEY
nohup setsid bash -c "rclone serve webdav  --htpasswd /opt/config/htpasswd  --addr 127.0.0.1:$RCLONE_R2_1_PORT  r2-1:" > "$RCLONE_R2_1_LOG" 2>&1 &
nohup setsid bash -c "rclone serve webdav  --htpasswd /opt/config/htpasswd  --addr 127.0.0.1:$RCLONE_R2_2_PORT  r2-2:" > "$RCLONE_R2_2_LOG" 2>&1 &

sleep 3
# --- 5. Start Cloudflared Tunnel ---
echo "=== 4. Starting cloudflared tunnel for OpenList and Filen ==="
PUBLIC_URL=""

create_cf_tunnel  $PORT PUBLIC_URL
if [ -z "$PUBLIC_URL" ]; then
    echo "❌ Failed to detect public URL. Check log: $CLOUDFLARED_LOG"
    exit 1
fi

echo "✅ Detected public URL: $PUBLIC_URL"

# --- 8. Final Output & Rclone URL update ---
echo
echo "=== Setup complete ==="
echo "Expose Local:    127.0.0.1:$PORT"
echo "Public URL:    $PUBLIC_URL"
echo "Log File:      $CLOUDFLARED_LOG"
echo "Updating JSONBIN..."
echo "$JSONBINURL/$JSONBINOPENLISTPATH/?key=$JSONBINKEY&q=url" "-->" "$PUBLIC_URL"
echo "$JSONBINURL/$JSONBINOPENLISTPATH/?key=$JSONBINKEY&r=1"

curl -s "$JSONBINURL/$JSONBINOPENLISTPATH/?key=$JSONBINKEY&q=url" -d "$PUBLIC_URL"
echo ""
while true; do
    inotifywait -e modify,create,delete -r "$CONFIGPATH/data" && \
    rclone_sync_remote "$CONFIGPATH/data" "$OPENLISTRCLONEPATH" && \
    echo "✅ Openlist data updated to remote store." && sleep 10
done
