#!/bin/bash
# Fixed signing for the DEV launcher bundle.
#
# Ad-hoc signing ("codesign --sign -") gives every build a new identity,
# so macOS TCC grants (screen recording, local network, ...) and Keychain
# "Always Allow" entries never survive a rebuild and the permission
# prompts come back every version. Signing with a stable local
# certificate keeps the designated requirement identical across builds,
# so the grants stick.
#
# Identity resolution, in order:
#   1. $NX2APPLE_SIGN_IDENTITY, when set (name or SHA-1 hash).
#   2. The first "Apple Development:" identity in the login keychain
#      (the certificate Xcode already uses for iOS/tvOS builds).
# No identity means a loud failure, never a silent ad-hoc fallback:
# add an Apple account in Xcode (Settings > Accounts) so it creates an
# Apple Development certificate, or set NX2APPLE_SIGN_IDENTITY.
#
# Usage: frontend/tools/sign_dev_app.sh <path-to-.app>
set -euo pipefail

APP="${1:-}"
[ -n "$APP" ] && [ -d "$APP" ] || { echo "FAIL  usage: sign_dev_app.sh <path-to-.app>" >&2; exit 1; }
[ "$(uname -s)" = "Darwin" ] || { echo "FAIL  macOS only" >&2; exit 1; }

IDENTITY="${NX2APPLE_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITIES=$(security find-identity -v -p codesigning \
    | sed -n 's/.*"\(Apple Development:.*\)"/\1/p')
  if [ -z "$IDENTITIES" ]; then
    echo "FAIL  no Apple Development signing identity in the keychain." >&2
    echo "      Add an Apple account in Xcode (Settings > Accounts), or set" >&2
    echo "      NX2APPLE_SIGN_IDENTITY to a codesigning identity name/hash." >&2
    exit 1
  fi
  IDENTITY=$(printf '%s\n' "$IDENTITIES" | head -n 1)
  COUNT=$(printf '%s\n' "$IDENTITIES" | wc -l | tr -d ' ')
  if [ "$COUNT" -gt 1 ]; then
    echo "Multiple Apple Development identities found, using the first:"
    printf '%s\n' "$IDENTITIES" | sed 's/^/  /'
    echo "Set NX2APPLE_SIGN_IDENTITY to pick another one."
  fi
fi
[ "$IDENTITY" != "-" ] || { echo "FAIL  ad-hoc identity is not fixed signing" >&2; exit 1; }

echo "Signing $APP with fixed identity: $IDENTITY"
# --timestamp=none: a dev signature needs no secure timestamp, and the
# build then also works offline.
codesign --force --deep --timestamp=none --sign "$IDENTITY" "$APP"
codesign -v --deep --strict "$APP"

# The designated requirement must be certificate-based, not a cdhash:
# a cdhash requirement changes every build and defeats fixed signing.
REQ=$(codesign -d -r- "$APP" 2>&1)
echo "$REQ"
case "$REQ" in
  *"anchor apple generic"*) ;;
  *) echo "FAIL  signature is not certificate-based: $REQ" >&2; exit 1 ;;
esac
codesign -dv "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|Identifier)=' || true
echo "Fixed signing OK: $APP"
