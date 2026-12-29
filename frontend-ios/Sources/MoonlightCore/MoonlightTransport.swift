import Foundation

/// Stream parameters for one connection (kk 4): iPhone 1080p60 at 20 Mbps,
/// Apple TV 4K60 at 40 Mbps (never 1080p on TV), HEVC with H.264 fallback when
/// the host does not report HEVC. Bitrate stays adjustable within sane bounds.
public struct StreamingConfiguration: Equatable, Sendable {
    public var platform: StreamingPlatform
    public var width: Int
    public var height: Int
    public var frameRate = 60
    public var bitRateKbps: Int {
        didSet { bitRateKbps = min(max(bitRateKbps, 1_000), 100_000) }
    }
    public var codec: StreamingCodec = .hevc
    /// The Sunshine application that opens straight into the launcher library.
    public var appName = StreamingHostApp.defaultName
    /// Client-generated pairing PIN for this attempt, nil when already paired.
    public var pairingPin: String?
    public var playAudioOnPC = false

    public init(platform: StreamingPlatform = .current) {
        self.platform = platform
        switch platform {
        case .iPhone:
            width = 1920; height = 1080; bitRateKbps = 20_000
        case .appleTV:
            width = 3840; height = 2160; bitRateKbps = 40_000
        }
    }

    /// Apply the host's server-info: authoritative for codec support (kk 3/4).
    public mutating func apply(serverInfo: StreamingServerInfo) {
        if serverInfo.supportsHEVC == false { codec = .h264 }
    }
}

/// Events the transport reports while pairing and streaming. The core turns them into
/// `StreamingPhase` transitions; the page never talks to the transport directly.
public enum StreamingTransportEvent: Sendable {
    case serverInfo(StreamingServerInfo)
    /// Host app list after connect; the core picks NX2Apple or falls back (kk 1).
    case appList([String])
    case pairingOutcome(PairingOutcome)
    case pairingPin(String)
    case paired(serverId: String?)
    case connecting
    case reconnecting
    case streaming
    case disconnected(StreamingFailure)
    case failed(StreamingFailure)
}

/// The Moonlight protocol seam: Limelight's PairManager/HttpManager/Connection and
/// moonlight-common-c behind one protocol, so the state machine and the page can be
/// built and tested before the C core is linked.
///
/// A real implementation must, in order: fetch server info, pair when needed (reporting
/// the generated PIN), launch or resume `configuration.appName`, then start the
/// moonlight-common-c connection with video/audio renderer callbacks and controller input.
public protocol MoonlightTransport: AnyObject {
    /// False when this build cannot pair and stream end to end yet (expat-backed
    /// pairing or the renderer missing). The core then lands in
    /// `.coreUnavailable`, honestly.
    var isAvailable: Bool { get }
    func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                        events: @escaping @Sendable (StreamingTransportEvent) -> Void)
    /// The waiting PIN timed out and the core minted a fresh one (never reused).
    func pairingPinRegenerated(_ pin: String)
    func disconnect()
    /// Controller state for `LiSendMultiControllerEvent`. No-op before streaming.
    func sendController(_ state: StreamingControllerState)
}

/// Placeholder kept as the default until pairing (expat) and the renderer land.
/// Reports nothing and claims no availability, so pairing ends in `.coreUnavailable`.
/// `LimelightTransport` in MoonlightHTTP.swift is the real HTTP seam behind it.
public extension MoonlightTransport {
    func pairingPinRegenerated(_ pin: String) {}
}

public final class UnavailableMoonlightTransport: MoonlightTransport {
    public init() {}
    public var isAvailable: Bool { false }
    public func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                               events: @escaping @Sendable (StreamingTransportEvent) -> Void) {}
    public func disconnect() {}
    public func sendController(_ state: StreamingControllerState) {}
}
