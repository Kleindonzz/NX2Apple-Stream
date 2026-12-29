# MoonlightCommonC (vendored, C core enabled)

moonlight-common-c upstream master, vendored 2026-12-29 from
`moonlight-common-c-master.zip` (53 entries). `src/` is the upstream source tree and
`include/Limelight.h` is its public header. License: GPL-3.0, see LICENSE.txt.
Upstream attribution stays in every file header. Linking this into DmShell/DmShellTV
makes the whole shared launcher app GPL-3.0 when distributed, and complete
corresponding source must be offered with any binary.

Since item 1 v4 the C sources build: Package.swift drops the `.c` exclusions and
the old `shim.c`, and adds header search paths `src`, `enet/include`, `nanors`,
`nanors/deps/obl`, `openssl/include`, `expat/include`. One file stays excluded:

- `enet/win32.c` is Windows only, never built on Apple platforms.

`src/Pairing.c` builds since libexpat 2.11.0 was vendored from the same
moonlight-apple-deps v4 zip (headers in `expat/include`, MIT, see
`expat/LICENSE`; `libexpat.a` iOS/tvOS device+simulator slices as an
xcframework binary target under `frontend-ios/Vendor/Expat/` (assembled by
`frontend-ios/tools/fetch_moonlight_deps.py`, slices not committed), linked only on
iOS/tvOS like OpenSSL). The pairing entry points in Limelight.h therefore
link on iOS/tvOS, but nothing calls them yet: `LimelightTransport` still
reports unavailable until the pairing flow and renderer land. On macOS
nothing may call into the C core (no OpenSSL/expat macOS slices).

## Vendored dependencies

- `enet/` is enet upstream master (`enet-master.zip`, 42 entries, version 1.3.13 in
  `include/enet/enet.h`), sources plus `include/enet/` headers and its LICENSE
  (MIT-style, Lee Salzman). Only the library sources are vendored, not the docs,
  build files or tests.
- `nanors/` is nanors upstream master (`nanors-master.zip`, 44 entries), `rs*`
  sources plus `deps/obl/` and its LICENSE (MIT, Joseph Calderon). Tests and
  benchmarks are not vendored.
- `openssl/include/` is the OpenSSL 4.1.1 header tree from
  `moonlight-crypto-deps-openssl.zip` (23 MB, 161 entries / 153 files), prebuilt
  by moonlight-apple-deps v4 whose zip sha256 was verified earlier
  (`977ad42f...e8e27`, see `openssl/README-crypto-deps.md`). The matching
  `libcrypto.a` / `libssl.a` for iOS, tvOS, iOS-Sim and tvOS-Sim are vendored as
  xcframework binary targets under `frontend-ios/Vendor/OpenSSL/` and linked
  only on iOS/tvOS: no macOS slice was provided, so the macOS build compiles
  the C sources against these headers but does not link OpenSSL, and nothing
  on macOS may call into the C core. The crypto package carried no OpenSSL
  LICENSE file; OpenSSL 4.1.1 is Apache-2.0 and its license text is vendored
  at `openssl/LICENSE.txt` next to the headers.

## Version and symbol check (v4, 2026-12-29)

Snapshot pins, as reported by the integration side: nanors master `5c1685d`
matches the moonlight-common-c submodule pin. enet master `299ab26` differs
from the common-c pin `dc2b340`, and common-c master `44e770a` differs from
the NXStream submodule pin `b926036` with `src/` differing only in
`RtpAudioQueue.c` at check time.

Re-checking symbols against the vendored trees found one real mismatch from
the enet snapshot difference: common-c `ControlStream.c` reads
`host->receivedPeerAddress`, the moonlight enet fork's name, while vendored
enet called the field `receivedAddress`. The vendored enet was renamed to
`receivedPeerAddress` (declaration in `enet/include/enet/enet.h`, uses in
`enet/host.c` and `enet/protocol.c`, 8 sites) so the field common-c reads is
the sender address enet maintains. All 22 `enet_*` functions and the
`ENetHost`/`ENetPeer`/`ENetEvent` types common-c uses are declared in the
vendored headers, all 4 `reed_solomon_*` functions are declared in
`nanors/rs.h`, and all `Li*` functions NXStream's Limelight calls are
declared in `include/Limelight.h`, including the newer pairing API.

`src/PlatformCrypto.c` against OpenSSL 4.1.1: every OpenSSL symbol it uses is
declared in the vendored headers (the `PEM_read_bio_*` / `X509_new` family is
macro-generated), and the source already carries the 4.1 version branch
(`ASN1_STRING_get_length`). No deprecation removals block the build at the
header level. This was checked by declaration grep and a Linux `gcc
-fsyntax-only` pass over every enabled `.c` file, not by an Apple compile:
the xcframework slices, linking and any runtime behaviour still need the
cloud iOS build and a real device.

## What is still missing

1. The real pairing flow on top of the now-linked Pairing.c entry points.
2. The Limelight renderer/input port (VideoDecoderRenderer, audio, gamepad
   return) and pinned-certificate HTTPS for applist/launch. The HTTP seam
   (server-info, app list, launch/resume, quit request building and XML
   parsing) is implemented in Swift in
   `MoonlightCore/MoonlightHTTP.swift`; `LimelightTransport` still reports
   unavailable until pairing and rendering land, so the page honestly lands
   in coreUnavailable instead of pretending to stream.
3. Mac and real-device verification: discovery, pairing PIN, straight into
   the Mac library, gamepad return.

## GPL-3.0 source offer (kk, 2026-12-29)

The public repository is the source offer. Every Release must link
https://github.com/Kleindonzz/NX2Apple-Stream and name the exact commit the
binary was built from (placeholder `<release-commit>` in
`StreamingSourceOffer`, filled in by the release step, never shipped as-is).
The app bundles the Moonlight license text as
`ShellUI/Resources/Moonlight-LICENSE.txt` for the in-app license page.
