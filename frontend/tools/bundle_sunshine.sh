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
#
# The downloaded dmg and license are kept in a persistent cache
# (~/Library/Caches/NX2Apple/sunshine, override with $NX2APPLE_SUNSHINE_CACHE), not in the
# temporary work folder: local packaging used to re-download the whole dmg on every build because
# the work folder is deleted afterwards. A cached dmg whose sha256 still matches the pin is reused
# as-is; when the pin moves to a new version (or the cached file is damaged) the new dmg is
# downloaded, verified, and only then overwrites the cached one, so a failed download never
# destroys the copy that was there.
set -euo pipefail

SUNSHINE_VERSION=v2026.914.233613
SUNSHINE_SHA256=795f03a389c5726f9a7b15f501dc1ddf204b442cae565859ac83aae027a9e07c
SUNSHINE_URL=https://github.com/LizardByte/Sunshine/releases/download/$SUNSHINE_VERSION/Sunshine-macOS-arm64.dmg
SUNSHINE_LICENSE_URL=https://raw.githubusercontent.com/LizardByte/Sunshine/$SUNSHINE_VERSION/LICENSE
SUNSHINE_ASSET=Sunshine-macOS-arm64.dmg
SUNSHINE_REPO=LizardByte/Sunshine
# OpenJoystickDriver virtual gamepads need the Sunshine fork that drives
# OJD (dave-atx/sunshine-macos-gamepads, GPL-3.0, `ojd virtual feed`).
# Its release dmg is signed/notarized by the fork, so it is bundled
# as-is like the official build, never re-signed. Pin it explicitly:
#   NX2APPLE_SUNSHINE_FORK=ojd NX2APPLE_SUNSHINE_VERSION=<tag> \
#   NX2APPLE_SUNSHINE_SHA256=<sha256 of Sunshine-gamepads-arm64.dmg> \
#   bash frontend/tools/bundle_sunshine.sh <Resources>
# Without the pin the official build is bundled and OJD config keys stay
# disabled until the fork is packaged.
if [ "${NX2APPLE_SUNSHINE_FORK:-}" = "ojd" ]; then
    : "${NX2APPLE_SUNSHINE_VERSION:?set NX2APPLE_SUNSHINE_VERSION to the fork release tag}"
    : "${NX2APPLE_SUNSHINE_SHA256:?set NX2APPLE_SUNSHINE_SHA256 to the fork dmg sha256}"
    SUNSHINE_VERSION=$NX2APPLE_SUNSHINE_VERSION
    SUNSHINE_SHA256=$NX2APPLE_SUNSHINE_SHA256
    SUNSHINE_ASSET=Sunshine-gamepads-arm64.dmg
    SUNSHINE_REPO=dave-atx/sunshine-macos-gamepads
    SUNSHINE_URL=https://github.com/$SUNSHINE_REPO/releases/download/$SUNSHINE_VERSION/$SUNSHINE_ASSET
    SUNSHINE_LICENSE_URL=https://raw.githubusercontent.com/$SUNSHINE_REPO/$SUNSHINE_VERSION/LICENSE
fi

RES=${1:?usage: bundle_sunshine.sh <Resources folder> [work folder]}
WORK=${2:-$(mktemp -d -t bundle-sunshine)}
CACHE=${NX2APPLE_SUNSHINE_CACHE:-$HOME/Library/Caches/NX2Apple/sunshine}
mkdir -p "$RES" "$WORK" "$CACHE"
RES=$(cd "$RES" && pwd); WORK=$(cd "$WORK" && pwd); CACHE=$(cd "$CACHE" && pwd)

# Two packagings at once (local build + runner) share this cache: without a
# lock one can rm the license/stamp or mv a new dmg over the file the other
# is attaching. mkdir is the atomic lock; a stale one (killed build) times
# out with a message instead of hanging forever.
LOCK="$CACHE/.lock"
tries=0
until mkdir "$LOCK" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 120 ] || { echo "[RED] Sunshine cache lock $LOCK held over 120s; remove it if no packaging is running" >&2; exit 1; }
    sleep 1
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

DMG="$CACHE/$SUNSHINE_ASSET"
LICENSE="$CACHE/Sunshine-LICENSE.txt"
STAMP="$CACHE/Sunshine.version"

sha_of() { shasum -a 256 "$1" | cut -c1-64; }

if [ -f "$DMG" ] && [ "$(sha_of "$DMG")" = "$SUNSHINE_SHA256" ]; then
    echo "Sunshine $SUNSHINE_VERSION dmg: reusing cached $DMG"
else
    if [ -f "$DMG" ]; then
        echo "Sunshine dmg cache is not $SUNSHINE_VERSION (pinned sha256 differs), downloading the new one over it"
    else
        echo "Sunshine $SUNSHINE_VERSION dmg: downloading to cache $DMG"
    fi
    PART="$DMG.part.$$"
    rm -f "$PART"
    if command -v gh >/dev/null 2>&1; then
        gh release download "$SUNSHINE_VERSION" -R "$SUNSHINE_REPO" -p "$SUNSHINE_ASSET" -O "$PART" --clobber >&2 \
            || curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$PART" "$SUNSHINE_URL" \
            || { rm -f "$PART"; exit 1; }
    else
        curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$PART" "$SUNSHINE_URL" \
            || { rm -f "$PART"; exit 1; }
    fi
    got=$(sha_of "$PART")
    [ "$got" = "$SUNSHINE_SHA256" ] \
        || { echo "[RED] Sunshine dmg: sha256 $got, pinned $SUNSHINE_SHA256" >&2; rm -f "$PART"; exit 1; }
    mv -f "$PART" "$DMG"
    # The license belongs to the version: a new dmg invalidates the cached one.
    rm -f "$LICENSE" "$STAMP"
fi

MNT="$WORK/mnt"
rm -rf "$MNT"; mkdir -p "$MNT"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MNT" >/dev/null
trap 'hdiutil detach "$MNT" >/dev/null 2>&1 || true; rmdir "$LOCK" 2>/dev/null || true' EXIT
[ -d "$MNT/Sunshine.app" ] || { echo "[RED] no Sunshine.app in the dmg" >&2; ls "$MNT" >&2; exit 1; }
rm -rf "$RES/Sunshine.app"
ditto "$MNT/Sunshine.app" "$RES/Sunshine.app"
hdiutil detach "$MNT" >/dev/null
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

if [ -f "$LICENSE" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$SUNSHINE_VERSION" ] \
    && grep -q 'GNU GENERAL PUBLIC LICENSE' "$LICENSE"; then
    echo "Sunshine $SUNSHINE_VERSION license: reusing cached $LICENSE"
else
    PART="$LICENSE.part.$$"
    rm -f "$PART"
    curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o "$PART" "$SUNSHINE_LICENSE_URL" \
        || { rm -f "$PART"; exit 1; }
    grep -q 'GNU GENERAL PUBLIC LICENSE' "$PART" \
        || { echo "[RED] Sunshine license download is not the GPL text" >&2; rm -f "$PART"; exit 1; }
    mv -f "$PART" "$LICENSE"
    printf '%s\n' "$SUNSHINE_VERSION" > "$STAMP"
fi
cp "$LICENSE" "$RES/Sunshine-LICENSE.txt"

codesign -v "$RES/Sunshine.app" || { echo "[RED] bundled Sunshine.app signature does not verify" >&2; exit 1; }
echo "Sunshine $SUNSHINE_VERSION bundled into $RES/Sunshine.app"
du -sh "$RES/Sunshine.app"
