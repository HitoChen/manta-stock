#!/bin/bash
# One-time, opt-in setup. No changes to certificate trust or keychain search lists.
set -euo pipefail
umask 077
name="MantaStock Local Code Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
if /usr/bin/security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "The MantaStock signing certificate already exists. Check its private key in Keychain Access." >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -f "$tmp/config" "$tmp/key.pem" "$tmp/cert.pem" "$tmp/identity.pem"; rmdir "$tmp"' EXIT
cat > "$tmp/config" <<'CONFIG'
[req]
distinguished_name = subject
prompt = no
x509_extensions = signing
[subject]
CN = MantaStock Local Code Signing
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONFIG
/usr/bin/openssl req -config "$tmp/config" -new -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
    -out "$tmp/cert.pem" -keyout "$tmp/key.pem"
cat "$tmp/cert.pem" "$tmp/key.pem" > "$tmp/identity.pem"
/usr/bin/security import "$tmp/identity.pem" -k "$keychain" -f pemseq -x -T /usr/bin/codesign
/usr/bin/security find-identity -p codesigning "$keychain" | grep -F "\"$name\""
