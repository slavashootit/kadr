#!/bin/bash
# Puts the release certificate into a throwaway keychain on the CI Mac.
# Needs SIGN_P12 (base64), SIGN_PASSWORD and a folder for the keychain.
set -euo pipefail

DIR="${1:?usage: import-signing.sh <folder>}"
KEYCHAIN="$DIR/kadr-signing.keychain-db"
KEYCHAIN_PASSWORD="$(openssl rand -hex 16)"

trap 'rm -f "$DIR/kadr-signing.p12"' EXIT
printf '%s' "$SIGN_P12" | base64 --decode > "$DIR/kadr-signing.p12"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$DIR/kadr-signing.p12" -k "$KEYCHAIN" -P "$SIGN_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" > /dev/null
# codesign only finds identities in keychains on the search list.
security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
