#!/bin/sh
# Creates a self-signed code signing identity in its own keychain so every
# build of Isle keeps the same signature and macOS remembers its permissions.
set -eu
DIR="$HOME/Library/Application Support/Isle"
KEYCHAIN="$HOME/Library/Keychains/isle-signing.keychain-db"
PASS_FILE="$DIR/signing-keychain-password"
NAME="Isle Local Signing"
mkdir -p "$DIR"
if [ -f "$KEYCHAIN" ] && security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "identity already exists"; exit 0
fi
umask 077
if [ -f "$KEYCHAIN" ] && [ ! -f "$PASS_FILE" ]; then
  echo "Keychain $KEYCHAIN exists but its password file is missing. Delete the keychain and run again." >&2
  exit 1
fi
[ -f "$PASS_FILE" ] || /usr/bin/openssl rand -hex 24 > "$PASS_FILE"
PASS=$(cat "$PASS_FILE")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout pass:"$PASS" -name "$NAME"
[ -f "$KEYCHAIN" ] || security create-keychain -p "$PASS" "$KEYCHAIN"
security unlock-keychain -p "$PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"
security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KEYCHAIN" >/dev/null
echo "created $NAME in $KEYCHAIN"
