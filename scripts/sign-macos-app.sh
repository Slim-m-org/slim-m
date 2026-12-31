#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Signs a built .app with the Developer ID certificate, has Apple notarize it and staples the ticket.
# Without a certificate the app stays ad-hoc signed, so a fork can still build.
# An app Apple refuses fails the job. One Apple is slow about goes out signed: macOS asks Apple itself on the first start.
set -euo pipefail

app="$1"
entitlements="$2"
work="$(mktemp -d)"
keychain="$work/signing.keychain-db"
old_keychains=()

if [ -z "${CERTIFICATE_P12:-}" ]; then
  echo "::warning::no Developer ID certificate, so the Mac app stays ad-hoc signed"
  exit 0
fi

while IFS= read -r line; do
  line="${line#*\"}"
  old_keychains+=("${line%\"*}")
done < <(security list-keychains -d user)

cleanup() {
  security list-keychains -d user -s "${old_keychains[@]}" || true
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

keychain_password="$(openssl rand -hex 24)"
printf '%s' "$CERTIFICATE_P12" | base64 --decode > "$work/certificate.p12"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$work/certificate.p12" -P "$CERTIFICATE_PASSWORD" -T /usr/bin/codesign -f pkcs12 -k "$keychain"
# Without this codesign asks for permission in a window nobody sees.
security set-key-partition-list -S apple-tool:,apple: -k "$keychain_password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" "${old_keychains[@]}"

identity="$(security find-identity -v -p codesigning "$keychain" | awk '/Developer ID Application/ {print $2; exit}')"
if [ -z "$identity" ]; then
  echo "::error::the certificate holds no valid Developer ID Application identity"
  exit 1
fi

sign() {
  local attempt
  for attempt in 1 2 3; do
    codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$identity" "$@" && return 0
    # Apple's timestamp server is the only part that fails now and then.
    sleep $((attempt * 15))
  done
  return 1
}

# Inside out, since a signature covers the signatures of what the bundle holds.
main_program="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")"
while IFS= read -r -d '' file; do
  [ "$file" != "$main_program" ] || continue
  if file -b "$file" | grep 'Mach-O' >/dev/null; then sign "$file"; fi
done < <(find "$app/Contents" -type f -print0)
while IFS= read -r -d '' bundle; do
  sign "$bundle"
done < <(find "$app/Contents" -depth -type d \( -name '*.framework' -o -name '*.xpc' -o -name '*.appex' -o -name '*.app' \) -print0)
sign --entitlements "$entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

printf '%s' "$API_PRIVATE_KEY" > "$work/key.p8"
credentials=(--key "$work/key.p8" --key-id "$API_KEY_ID" --issuer "$API_ISSUER_ID")
ditto -c -k --keepParent "$app" "$work/app.zip"

id=""
for attempt in 1 2 3; do
  if xcrun notarytool submit "$work/app.zip" "${credentials[@]}" --output-format json > "$work/submitted.json"; then
    id="$(plutil -extract id raw -o - "$work/submitted.json")"
    break
  fi
  sleep $((attempt * 30))
done
if [ -z "$id" ]; then
  echo "::error::Apple did not take the app for notarization"
  exit 1
fi

xcrun notarytool wait "$id" "${credentials[@]}" --timeout "${NOTARY_PATIENCE:-20m}" || true
xcrun notarytool info "$id" "${credentials[@]}" --output-format json > "$work/info.json"
status="$(plutil -extract status raw -o - "$work/info.json")"
case "$status" in
  Accepted)
    xcrun stapler staple "$app"
    spctl --assess --type execute --verbose=2 "$app"
    ;;
  "In Progress")
    echo "::warning::Apple is still looking at the app; it goes out signed, without the ticket inside"
    ;;
  *)
    xcrun notarytool log "$id" "${credentials[@]}" || true
    echo "::error::Apple refused the app: $status"
    exit 1
    ;;
esac
