#!/usr/bin/env bash
# setup-encrypted-vars.sh - ONE-TIME SETUP

set -euo pipefail


CONFIG_DIR="${CONFIG_DIR:-.}"

VARS_PLAIN="${VARS_PLAIN:-$CONFIG_DIR/.vars}"

echo "CONFIG_DIR:$CONFIG_DIR"
echo "VARS_PLAIN:$VARS_PLAIN"
VARS_ENCRYPTED="$CONFIG_DIR/.vars.gpg"
VARS_EXAMPLE="$CONFIG_DIR/.vars.example"

echo "=== Encrypted Vars Setup ==="

# Create config directory
mkdir -p "$CONFIG_DIR"
chmod 750 "$CONFIG_DIR"

# Create example template
cat > "$VARS_EXAMPLE" << 'EOF'
# .vars.example - Template for environment variables
JSONBINKEY="your-jsonbin-api-key-here"
JSONBINURL="https://api.jsonbin.io/v3/b"
JSONBINV2RAYPATH="your-bin-id-here"
V2RAY_UUID="550e8400-e29b-41d4-a716-446655440000"
CF_TUNNEL_TOKEN="your-cloudflare-token"
EOF

echo "✓ Created $VARS_EXAMPLE"

# If .vars doesn't exist, create from example
if [[ ! -f "$VARS_PLAIN" ]]; then
    cp "$VARS_EXAMPLE" "$VARS_PLAIN"
    chmod 600 "$VARS_PLAIN"
    echo "⚠️  Created $VARS_PLAIN - EDIT IT WITH YOUR REAL VALUES"
    echo "Then run this script again to encrypt it."
    exit 0
fi

# Validate .vars has content
if ! grep -qE '^\s*[A-Z_]+=' "$VARS_PLAIN"; then
    echo "❌ $VARS_PLAIN appears empty or invalid"
    exit 1
fi

echo "Found existing $VARS_PLAIN"
echo ""
echo "Choose encryption method:"
echo "  1) Passphrase (you'll enter password each time)"
echo "  2) GPG Key (passwordless, uses your GPG key)"
echo ""
read -rp "Choice [1/2]: " choice

case $choice in
    1)
        # Symmetric encryption with passphrase
        echo "You'll be prompted to enter a passphrase (REMEMBER IT!)"
        gpg --symmetric \
            --cipher-algo AES256 \
            --output "$VARS_ENCRYPTED" \
            "$VARS_PLAIN"
        ;;
    2)
        # Public key encryption (requires GPG key)
        if ! gpg --list-keys root@localhost &>/dev/null; then
            echo "No GPG key found. Generating one..."
            gpg --batch --gen-key <<EOF
Key-Type: RSA
Key-Length: 4096
Name-Real: Root VPS
Name-Email: root@localhost
Expire-Date: 0
%no-protection
%commit
EOF
        fi
        
        GPG_KEY=$(gpg --list-keys --keyid-format LONG root@localhost | grep pub | awk '{print $2}' | cut -d'/' -f2)
        
        gpg --encrypt \
            --recipient "$GPG_KEY" \
            --output "$VARS_ENCRYPTED" \
            "$VARS_PLAIN"
        ;;
    *)
        echo "Invalid choice"
        exit 1
        ;;
esac

if [[ -f "$VARS_ENCRYPTED" ]]; then
    echo "✅ Encrypted: $VARS_ENCRYPTED"
    
    # SECURELY DELETE THE PLAINTEXT FILE
    echo "🔥 Securely deleting plaintext file..."
    echo ""
    read -rp "Choice [y/n]: " choice
    case $choice in
      'y')
        echo "Remove $VARS_PLAIN"
        shred -vfz -n 10 "$VARS_PLAIN"
        rm -i "$VARS_PLAIN"
        ;;
      'n')
        echo "Keep $VARS_PLAIN"
        ;;
       *)
        echo "Invalid choice" 
        exit 1
        ;;
     esac
    
    # Set permissions
    chmod 600 "$VARS_ENCRYPTED"
    chown root:root "$VARS_ENCRYPTED"
    
    echo "✅ Setup complete!"
    echo ""
    echo "IMPORTANT:"
    echo "  - ✅ Encrypted file: $VARS_ENCRYPTED"
    case $choice in
      'y')
        echo "  - ✅ Plaintext file: DELETED (never stored on disk)"
        ;;
      'n')
        echo "  - ❌ Plaintext file: KEEP"
        ;;
       *)
        echo "Invalid choice" 
        exit 1
        ;;
     esac
    
    
    echo "  - ✅ Backup your passphrase/GPG key!"
    echo "  - ✅ Decrypt by : gpg --decrypt --quiet --batch $VARS_ENCRYPTED "
else
    echo "❌ Encryption failed"
    exit 1
fi
