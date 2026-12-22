#!/usr/bin/env bash
# VMess shortcut. All logic lives in setup_v2ray_vless.sh.
PROTOCOL="${PROTOCOL:-vmess}" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/setup_v2ray_vless.sh" "$@"
