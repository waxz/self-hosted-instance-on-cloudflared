#!/bin/bash
if [ -z "$JSONBINKEY" ]; then
    echo "JSONBINKEY environment variable is not set."
    exit 1
fi


# gost must never run without a password: the tunnel URL is public.
if ! [[ "${GOST_PASSWORD:-}" =~ ^[A-Za-z0-9._~-]{16,}$ ]]; then
    echo "GOST_PASSWORD must be set: 16+ characters from A-Z a-z 0-9 . _ ~ -"
    exit 1
fi

url=$(curl -s "https://jsonbin.1248369.xyz/proxy/cf/?key=$JSONBINKEY" | jq -r ".url")
if [[ -z $url ]]; then echo $? ; echo "" ; exit 0; fi

echo url: $url

ps -A -o tid,cmd  | grep -v grep | grep "gost -L=127.0.0.1:38083" | awk '{print $1}' | xargs -I {} /bin/bash -c ' kill -9  {} '

gost -L=127.0.0.1:38083 -F="mwss://proxy:$GOST_PASSWORD@$url:443?enableCompression=true&keepAlive=1"