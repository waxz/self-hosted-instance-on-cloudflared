#!/bin/bash
if [ -z "$JSONBINKEY" ]; then
    echo "JSONBINKEY environment variable is not set."
    exit 1
fi  

url=$(curl -s "https://jsonbin.1248369.xyz/ssh/pinggy/?key=$JSONBINKEY" | jq -r ".url")
if [[ -z $url ]]; then echo $? ; echo "" ; exit 0; fi

# The address comes from the network; never let it add ssh options.
[[ "$url" =~ ^([A-Za-z0-9][A-Za-z0-9.-]*):([0-9]{1,5})$ ]] || { echo "Unexpected address: $url"; exit 1; }
echo url: $url

# The tunnel address changes on every restart, so the host key is stored under a
# fixed name: it is recorded on first connect and must match from then on.
# After rebuilding the server: ssh-keygen -R self-hosted-vps
ssh "ubuntu@${BASH_REMATCH[1]}" -p "${BASH_REMATCH[2]}" -o HostKeyAlias=self-hosted-vps -o StrictHostKeyChecking=accept-new -i "~/.ssh/aws.pem"