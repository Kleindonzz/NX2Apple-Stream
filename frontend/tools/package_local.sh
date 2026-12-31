#!/bin/bash
# Local terminal packaging: builds the complete NX2Apple DEV.app and
# NX2Apple-DEV-macOS-arm64.zip on this Mac, the same bundle the
# "Build the NX2Apple app (macOS)" workflow assembles on the self-hosted
# runner (non-tag path). Nothing is uploaded or published.
#
# Usage (from the repository root, one command):
#   frontend/tools/package_local.sh
#
# Output:
#   frontend/NX2Apple DEV.app
#   frontend/NX2Apple-DEV-macOS-arm64.zip
#
# The bundle carries everything the workflow bundle carries: the launcher
# executable, the compiled AppIcon, the bundled build tools and Python
# (cached under ~/Library/Caches/NX2Apple, rebuilt when their inputs
# change), nxkit, the bundled Sunshine.app (via tools/nxbuild.py fetch;
# its dmg and license are cached under ~/Library/Caches/NX2Apple/sunshine
# and only re-downloaded when the pinned Sunshine version changes),
# the engine tree, the frontend-ios shell package and the l10n files.
# The app is signed with a fixed local identity (tools/sign_dev_app.sh:
# $NX2APPLE_SIGN_IDENTITY, else the first Apple Development certificate),
# so TCC/Keychain grants survive rebuilds instead of resetting with
# every ad-hoc signature.
set -euo pipefail

cd "$(dirname "$0")/../.."
ROOT=$(pwd)

[ "$(uname -s)" = "Darwin" ] || { echo "FAIL  macOS only" >&2; exit 1; }
command -v xcrun >/dev/null 2>&1 || { echo "FAIL  Xcode command line tools not found" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL  python3 not found" >&2; exit 1; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
echo "Xcode: $DEVELOPER_DIR"

WORK=$(mktemp -d -t nx2apple-package)
trap 'rm -rf "$WORK"' EXIT

chmod +x frontend/tools/*.sh

# Version from the source, same as a non-tag workflow build.
V=$(sed -n 's/.*static let appVersion = "\(.*\)".*/\1/p' frontend/Sources/NXModel/AppUpdateStore.swift)
[ -n "$V" ] || { echo "FAIL  no appVersion in AppUpdateStore.swift" >&2; exit 1; }
echo "Version: $V"

# AppIcon.icon -> Assets.car + AppIcon.icns (the workflow's icon job).
echo "== Compile AppIcon =="
mkdir -p "$WORK/app-icon"
xcrun actool frontend/AppIcon.icon --compile "$WORK/app-icon" --platform macosx \
  --minimum-deployment-target 13.0 --app-icon AppIcon \
  --output-partial-info-plist "$WORK/app-icon/partial.plist"
ls -la "$WORK/app-icon/Assets.car" "$WORK/app-icon/AppIcon.icns"

# Engine tree (tools/engine.py tree), same as the workflow.
echo "== Engine tree =="
python3 tools/engine.py sync
python3 tools/engine.py tree --out "$WORK/engine-tree" --zip "$WORK/engine-out/NX2Apple-engine.zip"
du -sh "$WORK/engine-tree" "$WORK/engine-out/NX2Apple-engine.zip"

# Launcher executable (swift build -c release + SDK check).
echo "== Build launcher =="
frontend/tools/build_launcher.sh

# Moonlight deps for the frontend-ios shell package in the bundle.
echo "== Fetch Moonlight deps =="
python3 frontend-ios/tools/fetch_moonlight_deps.py

# Assemble the bundle, step for step like the workflow.
echo "== Assemble bundle =="
cd frontend
APP="NX2Apple DEV.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NX2Apple "$APP/Contents/MacOS/NSPortBuilder"
cp "$WORK/app-icon/Assets.car" "$WORK/app-icon/AppIcon.icns" "$APP/Contents/Resources/"

# Bundled tools and Python, cached like the workflow cache: keyed by
# bundle_tools.sh, the bundled Python requirements and the Xcode in use.
CACHE_KEY=$(cat tools/bundle_tools.sh bundled-python/requirements.txt | shasum -a 256 | cut -c1-16)
CACHE="$HOME/Library/Caches/NX2Apple/bundle-tools-$CACHE_KEY-$(basename "$(dirname "$DEVELOPER_DIR")")"
if [ -d "$CACHE/tools" ] && [ -d "$CACHE/python" ]; then
  echo "Restoring cached bundled tools and Python into $APP/Contents/Resources"
  ditto "$CACHE/tools" "$APP/Contents/Resources/tools"
  ditto "$CACHE/python" "$APP/Contents/Resources/python"
else
  tools/bundle_tools.sh "$APP/Contents/Resources" "$WORK/bundle-tools-work"
  rm -rf "$CACHE"
  mkdir -p "$CACHE"
  ditto "$APP/Contents/Resources/tools" "$CACHE/tools"
  ditto "$APP/Contents/Resources/python" "$CACHE/python"
fi

# nxkit (and the bundled Sunshine.app, which this fetch also bundles).
python3 tools/nxbuild.py fetch "$APP/Contents/Resources" "$WORK/nxbuild-work"

# Engine tree, signed the same way as the workflow (only unsigned Mach-O).
ditto "$WORK/engine-tree" "$APP/Contents/Resources/engine"
tools/sign_engine_tree.sh "$APP/Contents/Resources/engine" "$WORK/engine-tree"

# iPhone shell package and language files.
rsync -a --exclude .build --exclude .swiftpm ../frontend-ios/ "$APP/Contents/Resources/frontend-ios/"
rsync -a l10n/ "$APP/Contents/Resources/l10n/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>NSPortBuilder</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>org.nxnative.NSPortBuilder</string>
  <key>CFBundleName</key><string>NX2Apple</string>
  <key>CFBundleDisplayName</key><string>NX2Apple</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$V</string>
  <key>CFBundleVersion</key><string>$V</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>sv</string><string>de</string><string>fr</string><string>it</string><string>ja</string><string>es</string><string>ko</string><string>pt-BR</string></array>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# Fixed signing: stable certificate identity across rebuilds.
tools/sign_dev_app.sh "$APP"
plutil -p "$APP/Contents/Info.plist" | grep -i version

# Check the assembled bundle, same checks as the workflow.
echo "== Check bundle =="
tools/check_bundle.sh "$APP"
codesign -v --deep --strict "$APP"
E="$APP/Contents/Resources/engine"
cmp "$E/.engine-id" "$WORK/engine-tree/.engine-id"
cmp "$E/.upstream-ref" ../.upstream-ref
test -f "$E/scripts/build_ipa_from_nsp.py" && test -f "$E/dm/tools/romfs_image.py" && test -f "$E/dm/fork_patches.txt"
test -f "$APP/Contents/Resources/frontend-ios/Package.swift" && test -d "$APP/Contents/Resources/frontend-ios/AppIcon.icon"
diff -r l10n "$APP/Contents/Resources/l10n"
test ! -e "$E/.git"
tools/sign_engine_tree.sh --check "$E" "$WORK/engine-tree"
echo "engine in the bundle: $(cat "$E/.engine-id")"

# Package the zip, same name as the workflow artifact.
echo "== Package =="
rm -f NX2Apple-DEV-macOS-arm64.zip
ditto -c -k --keepParent "$APP" NX2Apple-DEV-macOS-arm64.zip
ls -la NX2Apple-DEV-macOS-arm64.zip
du -sh "$APP" "$APP/Contents/Resources/tools" "$APP/Contents/Resources/python"

echo ""
echo "Done:"
echo "  $ROOT/frontend/$APP"
echo "  $ROOT/frontend/NX2Apple-DEV-macOS-arm64.zip"
