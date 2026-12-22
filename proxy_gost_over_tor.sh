#!/bin/bash
# gost must never run without a password: the tunnel URL is public.
if ! [[ "${GOST_PASSWORD:-}" =~ ^[A-Za-z0-9._~-]{16,}$ ]]; then
    echo "GOST_PASSWORD must be set: 16+ characters from A-Z a-z 0-9 . _ ~ -"
    exit 1
fi
gost -L "mws://proxy:$GOST_PASSWORD@127.0.0.1:38083?enableCompression=true&keepAlive=true&idletimeout=30s&readBufferSize=64KB" -F "socks5://127.0.0.1:9060"
