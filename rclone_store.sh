
#!/usr/bin/env bash
set -euo pipefail

# Reusable rclone helper functions for data restore, sync, and simple file writes.
# Source this file from scripts that use rclone-backed storage.

rclone_require() {
    if ! command -v rclone >/dev/null 2>&1; then
        echo "❌ rclone is not installed. Please install rclone first."
        exit 1
    fi
}

rclone_prepare_remote_dir() {
    local remote_dir="$1"
    if [ -z "${remote_dir:-}" ]; then
        echo "❌ rclone remote directory is not set."
        exit 1
    fi

    if ! rclone lsd "$remote_dir" >/dev/null 2>&1; then
        echo "🔧 Remote directory '$remote_dir' does not exist or is inaccessible. Creating it..."
        rclone mkdir "$remote_dir" >/dev/null 2>&1 || true
    fi
}

rclone_restore_from_remote() {
    local remote_dir="$1"
    local local_dir="$2"

    mkdir -p "$local_dir"
    echo "⬇️ Restoring data from remote '$remote_dir' to '$local_dir'..."
    rclone copy "$remote_dir" "$local_dir" \
        --transfers 4 \
        --create-empty-src-dirs \
        --update
    echo "✅ Restore complete."
}

rclone_sync_remote() {
    local local_dir="$1"
    local remote_dir="$2"

    echo "⬆️ Syncing '$local_dir' to remote '$remote_dir'..."
    rclone sync "$local_dir" "$remote_dir" \
        --transfers 4 \
        --create-empty-src-dirs \
        --exclude "*.log" \
        --exclude "*.tmp" \
        --exclude "*.pid"
    echo "✅ Sync complete."
}

rclone_write_text_file() {
    local remote_file="$1"
    local text="$2"
    local tmpfile

    tmpfile=$(mktemp)
    printf '%s\n' "$text" > "$tmpfile"
    rclone copyto "$tmpfile" "$remote_file"
    rm -f "$tmpfile"
}
