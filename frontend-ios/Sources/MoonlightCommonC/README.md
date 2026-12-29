# MoonlightCommonC (vendored, not yet linked)

moonlight-common-c upstream master, vendored 2026-12-29 from
`moonlight-common-c-master.zip` (53 entries). `src/` is the upstream source tree and
`include/Limelight.h` is its public header. License: GPL-3.0, see LICENSE.txt.
Upstream attribution stays in every file header. Linking this into DmShell/DmShellTV
makes the whole shared launcher app GPL-3.0 when distributed, and complete
corresponding source must be offered with any binary.

## Vendored dependencies (2026-12-29, item 1 v2)

- `enet/` is enet upstream master (`enet-master.zip`, 42 entries, version 1.3.13 in
  `include/enet/enet.h`), sources plus `include/enet/` headers and its LICENSE
  (MIT-style, Lee Salzman). Only the library sources are vendored, not the docs,
  build files or tests.
- `nanors/` is nanors upstream master (`nanors-master.zip`, 44 entries), `rs*`
  sources plus `deps/obl/` and its LICENSE (MIT, Joseph Calderon). Tests and
  benchmarks are not vendored.
- Both zips are upstream master snapshots. The exact submodule commits
  moonlight-common-c pins could not be compared (the common-c package shipped those
  submodule directories empty), so if a pin turns out older, re-check the symbols
  below first. Against the vendored common-c sources the interface matches: all 22
  `enet_*` functions and the `ENetHost`/`ENetPeer`/`ENetEvent` types it uses are
  declared in `enet/include/enet/enet.h` (plus `enet/time.h`), and all 4
  `reed_solomon_*` functions it calls are declared in `nanors/rs.h`.
  `nanors/rs.h` includes `oblas_common.h` and `nanors/rs.c` includes
  `oblas_lite.h`, both under `nanors/deps/obl/`.

## Version check against NXStream

NXStream pins moonlight-common-c as a git submodule
(`moonlight-common/moonlight-common-c`, moonlight-stream/moonlight-common-c) but the
code package shipped that directory empty, so the exact pinned commit could not be
compared. Against the Limelight sources that are present, this master header matches:
all 52 `Li*` functions NXStream calls are declared here, including the newer pairing
API (`LiGeneratePairingPin`, `LiAllocatePairingContext`, `LiNextPairingStep`,
`LiGenerateClientKeyPair`, `LiFetchServerIdentity`). If the submodule pin turns out
older, re-check those pairing symbols first.

## Why the sources are still excluded from the build

enet and nanors are vendored now, but `src/PlatformCrypto.c` still needs OpenSSL
(or mbedTLS with USE_MBEDTLS, via `psa/crypto.h`), and how OpenSSL/mbedTLS is
provided for iOS/tvOS is not decided yet. Without a crypto library the C core
cannot compile, so Package.swift still excludes every vendored `.c` file
(common-c `src/`, `enet/`, `nanors/`) and builds only `shim.c`. The headers are
available for the bridge work. This was not compile- or device-verified on Linux.

## Enabling the real core (once crypto lands)

1. Provide OpenSSL or mbedTLS for iOS/tvOS (NXStream's setup-deps.py downloads
   prebuilt deps on a Mac) and link it into this target. With mbedTLS also define
   USE_MBEDTLS.
2. In Package.swift, drop the `.c` exclusions and `shim.c`, keep excluding the
   LICENSE/README files and `enet/win32.c` (Windows only, never built on Apple
   platforms), and add header search paths: `src`, `enet/include`, `nanors`,
   `nanors/deps/obl`.
3. Then implement `MoonlightTransport` over Limelight's PairManager/HttpManager/
   Connection and VideoDecoderRenderer, and verify on a Mac and a real device
   (discovery, pairing PIN, straight into the Mac library, gamepad return).

## GPL-3.0 source offer (kk, 2026-12-29)

The public repository is the source offer. Every Release must link
https://github.com/Kleindonzz/NX2Apple-Stream and name the exact commit the
binary was built from (placeholder `<release-commit>` in
`StreamingSourceOffer`, filled in by the release step, never shipped as-is).
The app bundles the Moonlight license text as
`ShellUI/Resources/Moonlight-LICENSE.txt` for the in-app license page.
