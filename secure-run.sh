#!/usr/bin/env bash
set -euo pipefail

SCRIPT_NAME="$(basename "$0" .sh)"
LOG_DIR="${LOG_DIR:-/tmp/log/self-host}"
LOG_FILE="$LOG_DIR/${SCRIPT_NAME}.log"
VARS_ENCRYPTED="${VARS_ENCRYPTED:-/opt/config/.vars.gpg}"


usage() {
    cat <<EOF
Usage:
  $SCRIPT_NAME /path/to/script [args...]

Environment:
  VARS_ENCRYPTED=/opt/config/.vars.gpg
  REQUIRED_VARS="JSONBIN_KEY JSONBIN_URL"
  LOG_DIR=/tmp/log/self-host
EOF
}

# ---- args ----
if (( $# < 1 )); then
    usage >&2
    exit 2
fi

TARGET="$1"
shift

# ---- logging ----
mkdir -p "$LOG_DIR" 2>/dev/null || true
chmod 750 "$LOG_DIR" 2>/dev/null || true

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg" >> "$LOG_FILE"
    echo "$msg"
}

log_error() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: $*"
    echo "$msg" >> "$LOG_FILE"
    echo "$msg" >&2
}

error_handler() {
    local line_no="$1"
    local error_code="$2"
    local command="$3"
    log_error "Failed at line $line_no (exit $error_code): $command"
    exit "$error_code"
}

trap 'error_handler ${LINENO} $? "$BASH_COMMAND"' ERR

cleanup() {
    # default secrets to unset
    local defaults=(JSONBIN_KEY JSONBIN_URL)

    if [[ -n "${REQUIRED_VARS:-}" ]]; then
        # shellcheck disable=SC2206
        defaults=(${REQUIRED_VARS})
    fi

    for v in "${defaults[@]}"; do
        unset "$v" 2>/dev/null || true
    done
}
trap cleanup EXIT

# ---- start ----
log "=== Starting $SCRIPT_NAME ==="
log "Running as user: $(whoami)"
log "Working directory: $(pwd)"
log "Target: $TARGET"

# ---- checks ----
if [[ $EUID -ne 0 ]]; then
    log_error "This must be run as root"
    exit 1
fi

if [[ ! -f "$TARGET" ]]; then
    log_error "Target script not found: $TARGET"
    exit 1
fi

if [[ ! -f "$VARS_ENCRYPTED" ]]; then
    log_error "Encrypted vars file not found: $VARS_ENCRYPTED"
    exit 1
fi

if ! command -v gpg &>/dev/null; then
    log_error "gpg not installed"
    exit 1
fi

log "Decrypting env in memory..."

# Load env from decrypted file, no plaintext file on disk
set -a
# shellcheck disable=SC1090
source <(gpg --decrypt --quiet --batch -- "$VARS_ENCRYPTED")
set +a

log "Env loaded"

# ---- validate required vars ----
if [[ -n "${REQUIRED_VARS:-}" ]]; then
    # shellcheck disable=SC2206
    REQUIRED_LIST=(${REQUIRED_VARS})

    for var in "${REQUIRED_LIST[@]}"; do
        if [[ -z "${!var:-}" ]]; then
            log_error "Missing required variable: $var"
            exit 1
        fi
        # don't print value
        log "✓ Validated: $var"
    done

fi



# ---- run target ----
log "Executing target script..."
"$TARGET" "$@"

log "=== Completed successfully ==="
