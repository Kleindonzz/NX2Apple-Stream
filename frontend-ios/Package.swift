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
        // state machine the streaming page renders (GPL-3.0 once the C core is linked).
        .library(name: "MoonlightCore", targets: ["MoonlightCore"]),
        .executable(name: "ShellDemo", targets: ["ShellDemo"])
    ],
    targets: [
        // Vendored moonlight-common-c (GPL-3.0) with enet and nanors. The C sources
        // stay excluded until OpenSSL/mbedTLS is provided too, see
        // Sources/MoonlightCommonC/README.md.
        .target(name: "MoonlightCommonC", exclude: [
            "README.md", "LICENSE.txt",
            "src/AudioStream.c",
            "src/ByteBuffer.c",
            "src/Connection.c",
            "src/ConnectionTester.c",
            "src/ControlStream.c",
            "src/FakeCallbacks.c",
            "src/InputStream.c",
            "src/LinkedBlockingQueue.c",
            "src/Misc.c",
            "src/Pairing.c",
            "src/Platform.c",
            "src/PlatformCrypto.c",
            "src/PlatformSockets.c",
            "src/RecorderCallbacks.c",
            "src/RtpAudioQueue.c",
            "src/RtpVideoQueue.c",
            "src/RtspConnection.c",
            "src/RtspParser.c",
            "src/SdpGenerator.c",
            "src/SimpleStun.c",
            "src/VideoDepacketizer.c",
            "src/VideoFormats.c",
            "src/VideoStream.c",
            "enet/LICENSE",
            "enet/callbacks.c",
            "enet/compress.c",
            "enet/host.c",
            "enet/list.c",
            "enet/packet.c",
            "enet/peer.c",
            "enet/protocol.c",
            "enet/unix.c",
            "enet/win32.c",
            "nanors/LICENSE",
            "nanors/rs.c",
            "nanors/rs16.c",
            "nanors/rs16_afft.c",
            "nanors/deps/obl/oblas16.c",
            "nanors/deps/obl/oblas16_afft.c",
            "nanors/deps/obl/oblas_common.c",
            "nanors/deps/obl/oblas_lite.c"
        ], publicHeadersPath: "include"),
        .target(name: "MoonlightCore", dependencies: ["MoonlightCommonC"]),
        .target(name: "ShellUI", dependencies: ["MoonlightCore"], resources: [.process("Resources")]),
        .target(name: "ShellControllers", dependencies: ["ShellUI"]),
        .target(name: "ShellHost", dependencies: ["ShellUI", "ShellControllers"], resources: [.process("Resources")]),
        .executableTarget(name: "ShellDemo", dependencies: ["ShellUI", "ShellControllers", "ShellHost"], resources: [.process("Resources")]),
        .testTarget(name: "ShellUITests", dependencies: ["ShellUI"]),
        .testTarget(name: "ShellHostTests", dependencies: ["ShellHost", "ShellUI", "ShellControllers"], resources: [.copy("Fixtures")]),
        .testTarget(name: "ShellControllersTests", dependencies: ["ShellControllers", "ShellUI"]),
        .testTarget(name: "MoonlightCoreTests", dependencies: ["MoonlightCore"])
    ]
)
