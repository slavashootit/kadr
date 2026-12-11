#!/bin/bash
# Fails unless the built app is signed with a certificate the in-app updater accepts (the list in
# AppDelegate.swift). A release signed with anything else could not be installed by anyone.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:?usage: check-release-signature.sh <Kadr.app>}"
for HASH in $(grep -oE '"[0-9a-f]{40}"' Sources/Kadr/AppDelegate.swift | tr -d '"'); do
    if codesign --verify --deep --strict -R="identifier \"com.slava.kadr\" and certificate leaf = H\"$HASH\"" "$APP" 2>/dev/null; then
        echo "Release signature accepted by the updater: $HASH"
        exit 0
    fi
done
echo "ПОМИЛКА: $APP підписано не сертифікатом «Kadr Dev», тож оновлювач такий реліз не встановить." >&2
echo "Що зробити: збери реліз на Маку, де є «Kadr Dev», і виклади його вручну (gh release create)," >&2
echo "або додай у секрети репозиторію KADR_SIGN_P12 (base64 від .p12) і KADR_SIGN_PASSWORD." >&2
exit 1
