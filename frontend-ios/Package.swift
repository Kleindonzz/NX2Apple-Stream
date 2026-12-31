// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShellUI",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "ShellUI", targets: ["ShellUI"]),
        // The controller adapter: GameController input turned into ShellInput, kept apart from the views.
        .library(name: "ShellControllers", targets: ["ShellControllers"]),
        // The host layer behind the views: catalogue, settings, game data, cloud saves, log and the launcher seam.
        .library(name: "ShellHost", targets: ["ShellHost"]),
        // The Moonlight streaming core: host model, discovery and the pair-and-connect
        // state machine the streaming page renders (GPL-3.0, the C core is linked).
        .library(name: "MoonlightCore", targets: ["MoonlightCore"]),
        .executable(name: "ShellDemo", targets: ["ShellDemo"])
    ],
    targets: [
        // OpenSSL 4.1.1 prebuilt from moonlight-apple-deps v4 (see
        // Sources/MoonlightCommonC/openssl/README-crypto-deps.md). The .a
        // slices are not committed (63 MB of binaries): run
        // tools/fetch_moonlight_deps.py once after checkout (build_shell.sh
        // and CI do) to download the pinned deps zip and assemble Vendor/.
        // Slices cover
        // iOS/tvOS device and simulator only, so the dependencies below are
        // conditional: no macOS slice was provided, nothing on macOS may
        // call into the C core, and MoonlightCore therefore only depends
        // on MoonlightCommonC on iOS/tvOS. Without that, SwiftPM links the
        // C objects into the macOS test bundles and the link fails on the
        // OpenSSL/expat symbols they reference (tests #69).
        .binaryTarget(name: "libcrypto", path: "Vendor/OpenSSL/libcrypto.xcframework"),
        .binaryTarget(name: "libssl", path: "Vendor/OpenSSL/libssl.xcframework"),
        // libexpat 2.11.0 prebuilt from the same moonlight-apple-deps v4 zip
        // (headers in Sources/MoonlightCommonC/expat, MIT). Same slice layout
        // as OpenSSL, so the dependency below is conditional the same way.
        .binaryTarget(name: "libexpat", path: "Vendor/Expat/libexpat.xcframework"),
        // libopus prebuilt from the same moonlight-apple-deps v4 zip
        // (opus/lib/<slice>/libopus.a), for stream audio decoding.
        // Same iOS/tvOS-only slice layout as OpenSSL/expat.
        .binaryTarget(name: "libopus", path: "Vendor/Opus/libopus.xcframework"),
        // Vendored moonlight-common-c (GPL-3.0) with enet, nanors, OpenSSL
        // and expat headers. The C core is enabled: every vendored .c builds
        // except enet/win32.c (Windows only), including src/Pairing.c now
        // that libexpat is vendored (see Sources/MoonlightCommonC/README.md).
        // Pairing entry points link on iOS/tvOS; on macOS nothing may call
        // into the C core (no OpenSSL/expat macOS slices).
        .target(name: "MoonlightCommonC", dependencies: [
            .target(name: "libcrypto", condition: .when(platforms: [.iOS, .tvOS])),
            .target(name: "libssl", condition: .when(platforms: [.iOS, .tvOS])),
            .target(name: "libexpat", condition: .when(platforms: [.iOS, .tvOS]))
        ], exclude: [
            "README.md", "LICENSE.txt",
            "enet/LICENSE",
            "enet/win32.c",
            "nanors/LICENSE",
            "openssl/README-crypto-deps.md",
            "openssl/LICENSE.txt",
            "expat/LICENSE",
            "shim.c"
        ], publicHeadersPath: "include", cSettings: [
            .headerSearchPath("src"),
            .headerSearchPath("enet/include"),
            .headerSearchPath("nanors"),
            .headerSearchPath("nanors/deps/obl"),
            .headerSearchPath("openssl/include"),
            .headerSearchPath("expat/include")
        ]),
        // MoonlightHTTP.swift guards its MoonlightCommonC import and the
        // one C call with #if os(iOS) || os(tvOS), matching this condition.
        .target(name: "MoonlightCore", dependencies: [
            .target(name: "MoonlightCommonC", condition: .when(platforms: [.iOS, .tvOS])),
            .target(name: "libopus", condition: .when(platforms: [.iOS, .tvOS]))
        ]),
        .target(name: "ShellUI", dependencies: ["MoonlightCore"], resources: [.process("Resources")]),
        .target(name: "ShellControllers", dependencies: ["ShellUI"]),
        .target(name: "ShellHost", dependencies: ["ShellUI", "ShellControllers"], resources: [.process("Resources")]),
        .executableTarget(name: "ShellDemo", dependencies: ["ShellUI", "ShellControllers", "ShellHost"], resources: [.process("Resources")]),
        .testTarget(name: "ShellUITests", dependencies: ["ShellUI", "MoonlightCore"]),
        .testTarget(name: "ShellHostTests", dependencies: ["ShellHost", "ShellUI", "ShellControllers"], resources: [.copy("Fixtures")]),
        .testTarget(name: "ShellControllersTests", dependencies: ["ShellControllers", "ShellUI"]),
        .testTarget(name: "MoonlightCoreTests", dependencies: ["MoonlightCore"])
    ]
)
