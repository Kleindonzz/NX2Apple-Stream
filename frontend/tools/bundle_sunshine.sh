#!/bin/bash
# Bundles Sunshine (the LAN streaming host for the NXStream client) into the launcher bundle:
#
#   <Resources>/Sunshine.app          the official macOS arm64 build, signature kept as shipped
#   <Resources>/Sunshine-LICENSE.txt  its GPL-3.0 license
#
# Usage: bundle_sunshine.sh <Resources folder> [work folder]
#
# The launcher starts this copy first (SunshineHost candidates), manages its web credentials itself
# and pairs clients from Settings, so streaming works with nothing else installed. The dmg is pinned
# by version and sha256 like every other bundled download. Sunshine.app is NOT re-signed: its own
# signature is what macOS ties the screen-recording and local-network permissions to, and the outer
# app's codesign --deep does not reach code in Resources, so the official signature survives.
# Raising the pin: change the version and sha256 below, run this, then check_bundle.sh.
set -euo pipefail

SUNSHINE_VERSION=v2026.914.233613
SUNSHINE_SHA256=795f03a389c5726f9a7b15f501dc1ddf204b442cae565859ac83aae027a9e07c
SUNSHINE_URL=https://github.com/LizardByte/Sunshine/releases/download/$SUNSHINE_VERSION/Sunshine-macOS-arm64.dmg
SUNSHINE_LICENSE_URL=https://raw.githubusercontent.com/LizardByte/Sunshine/$SUNSHINE_VERSION/LICENSE

RES=${1:?usage: bundle_sunshine.sh <Resources folder> [work folder]}
WORK=${2:-$(mktemp -d -t bundle-sunshine)}
mkdir -p "$RES" "$WORK"
RES=$(cd "$RES" && pwd); WORK=$(cd "$WORK" && pwd)

DMG="$WORK/Sunshine-macOS-arm64.dmg"
if [ ! -f "$DMG" ]; then
    rm -f "$DMG.part"
    if command -v gh >/dev/null 2>&1; then
        gh release download "$SUNSHINE_VERSION" -R LizardByte/Sunshine -p Sunshine-macOS-arm64.dmg -O "$DMG.part" --clobber >&2 \
            || curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$DMG.part" "$SUNSHINE_URL" \
            || { rm -f "$DMG.part"; exit 1; }
    else
        curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$DMG.part" "$SUNSHINE_URL" \
            || { rm -f "$DMG.part"; exit 1; }
    fi
    mv "$DMG.part" "$DMG"
fi
got=$(shasum -a 256 "$DMG" | cut -c1-64)
[ "$got" = "$SUNSHINE_SHA256" ] || { echo "[RED] Sunshine dmg: sha256 $got, pinned $SUNSHINE_SHA256" >&2; rm -f "$DMG"; exit 1; }

MNT="$WORK/mnt"
rm -rf "$MNT"; mkdir -p "$MNT"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MNT" >/dev/null
trap 'hdiutil detach "$MNT" >/dev/null 2>&1 || true' EXIT
[ -d "$MNT/Sunshine.app" ] || { echo "[RED] no Sunshine.app in the dmg" >&2; ls "$MNT" >&2; exit 1; }
rm -rf "$RES/Sunshine.app"
ditto "$MNT/Sunshine.app" "$RES/Sunshine.app"
hdiutil detach "$MNT" >/dev/null
trap - EXIT

curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$RES/Sunshine-LICENSE.txt" "$SUNSHINE_LICENSE_URL"
grep -q 'GNU GENERAL PUBLIC LICENSE' "$RES/Sunshine-LICENSE.txt" \
    || { echo "[RED] Sunshine license download is not the GPL text" >&2; exit 1; }

codesign -v "$RES/Sunshine.app" || { echo "[RED] bundled Sunshine.app signature does not verify" >&2; exit 1; }
echo "Sunshine $SUNSHINE_VERSION bundled into $RES/Sunshine.app"
du -sh "$RES/Sunshine.app"
