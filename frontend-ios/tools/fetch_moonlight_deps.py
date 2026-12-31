#!/usr/bin/env python3
"""Fetch the prebuilt Moonlight crypto/expat libraries and assemble xcframeworks.

The vendored C core (Sources/MoonlightCommonC) links OpenSSL 4.1.1 and
libexpat 2.11.0 on iOS/tvOS. Their headers are vendored in the repo, but the
static libraries are ~63 MB of binaries, so they are not committed: this
script downloads the pinned moonlight-apple-deps v4 zip (the same deps
Moonlight's own setup-deps.py uses), verifies its sha256, and assembles
Vendor/OpenSSL/{libcrypto,libssl}.xcframework and
Vendor/Expat/libexpat.xcframework with iOS/tvOS device+simulator slices.

Run once after checkout, and in CI before building frontend-ios:
    python3 frontend-ios/tools/fetch_moonlight_deps.py
Idempotent: if every slice already exists it does nothing (use --force to
redo). Set MOONLIGHT_DEPS_ZIP to a local copy of the zip to skip the
download (still sha256-verified).
"""
import hashlib
import os
import shutil
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

URL = "https://github.com/moonlight-stream/moonlight-mobile-deps/releases/download/v4/moonlight-apple-deps.zip"
SHA256 = "977ad42fa611ee7556b742b1c6aa7e4661a8b4fa8ddcb076e231806f9c9e8e27"

# zip prefix -> (Vendor dir, library names)
LIBS = {
    "openssl": ("Vendor/OpenSSL", ["libcrypto", "libssl"]),
    "libexpat": ("Vendor/Expat", ["libexpat"]),
    "opus": ("Vendor/Opus", ["libopus"]),
}
SLICES = {  # zip lib dir -> (xcframework identifier, platform, variant or None, archs)
    "iOS": ("ios-arm64", "ios", None, ["arm64"]),
    "iOS-Sim": ("ios-arm64_x86_64-simulator", "ios", "simulator", ["arm64", "x86_64"]),
    "tvOS": ("tvos-arm64", "tvos", None, ["arm64"]),
    "tvOS-Sim": ("tvos-arm64_x86_64-simulator", "tvos", "simulator", ["arm64", "x86_64"]),
}

ROOT = Path(__file__).resolve().parent.parent  # frontend-ios/


def info_plist(lib):
    libs = []
    for ident, platform, variant, archs in SLICES.values():
        arch_xml = "".join(f"\t\t\t\t<string>{a}</string>\n" for a in archs)
        variant_xml = ""
        if variant:
            variant_xml = (f"\t\t\t<key>SupportedPlatformVariant</key>\n"
                           f"\t\t\t<string>{variant}</string>\n")
        libs.append(
            "\t\t<dict>\n"
            f"\t\t\t<key>LibraryIdentifier</key>\n\t\t\t<string>{ident}</string>\n"
            f"\t\t\t<key>LibraryPath</key>\n\t\t\t<string>{lib}.a</string>\n"
            f"\t\t\t<key>SupportedArchitectures</key>\n\t\t\t<array>\n{arch_xml}\t\t\t</array>\n"
            f"\t\t\t<key>SupportedPlatform</key>\n\t\t\t<string>{platform}</string>\n"
            f"{variant_xml}\t\t</dict>\n")
    return ('<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0">\n<dict>\n\t<key>AvailableLibraries</key>\n\t<array>\n'
            + "".join(libs) +
            '\t</array>\n\t<key>CFBundlePackageType</key>\n\t<string>XFWK</string>\n'
            '\t<key>XCFrameworkFormatVersion</key>\n\t<string>1.0</string>\n</dict>\n</plist>\n')


def targets():
    for vendor, libs in LIBS.values():
        for lib in libs:
            for ident, *_ in SLICES.values():
                yield ROOT / vendor / f"{lib}.xcframework" / ident / f"{lib}.a"


def main():
    force = "--force" in sys.argv
    if not force and all(p.is_file() and p.stat().st_size > 0 for p in targets()):
        print("moonlight deps: xcframework slices already present, skipping")
        return 0
    local = os.environ.get("MOONLIGHT_DEPS_ZIP")
    with tempfile.TemporaryDirectory() as td:
        zpath = Path(td) / "moonlight-apple-deps.zip"
        if local:
            shutil.copyfile(local, zpath)
        else:
            print(f"moonlight deps: downloading {URL}")
            urllib.request.urlretrieve(URL, zpath)
        digest = hashlib.sha256(zpath.read_bytes()).hexdigest()
        if digest != SHA256:
            print(f"moonlight deps: sha256 mismatch: {digest} != {SHA256}", file=sys.stderr)
            return 1
        with zipfile.ZipFile(zpath) as z:
            names = set(z.namelist())
            for prefix, (vendor, libs) in LIBS.items():
                for lib in libs:
                    xcf = ROOT / vendor / f"{lib}.xcframework"
                    for zipdir, (ident, *_rest) in SLICES.items():
                        member = f"{prefix}/lib/{zipdir}/{lib}.a"
                        if member not in names:
                            print(f"moonlight deps: {member} missing in zip", file=sys.stderr)
                            return 1
                        dest = xcf / ident / f"{lib}.a"
                        dest.parent.mkdir(parents=True, exist_ok=True)
                        dest.write_bytes(z.read(member))
                    (xcf / "Info.plist").write_text(info_plist(lib))
    print("moonlight deps: Vendor/OpenSSL + Vendor/Expat + Vendor/Opus xcframeworks assembled")
    return 0


if __name__ == "__main__":
    sys.exit(main())
