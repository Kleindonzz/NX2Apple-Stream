import Foundation

/// Video codec preference. HEVC first, H.264 fallback when the host or decoder
/// cannot do HEVC (kk interface baseline, 2026-12-29).
public enum StreamingCodec: Equatable, Sendable {
    case hevc
    case h264
}

/// Stream parameters for one connection. Defaults are kk's confirmed baseline:
/// iPhone 1080p60 at 20 Mbps HEVC, Apple TV 4K60 at 40 Mbps HEVC (bitrate
/// adjustable). Every value stays overridable here.
public struct StreamingConfiguration: Equatable, Sendable {
    public var width = 1920
    public var height = 1080
    public var frameRate = 60
    public var bitRateKbps = 20_000
    public var codec: StreamingCodec = .hevc
    /// The Sunshine application that opens straight into the launcher library.
    /// Fixed name NX2Apple (kk): select it by default, fall back to the app list
    /// when missing, never auto-connect Desktop.
    public var appName = "NX2Apple"
    public var playAudioOnPC = false

    public init() {}

    /// Apple TV big-screen preset: 4K60, 40 Mbps, HEVC.
    public static var appleTV: StreamingConfiguration {
        var configuration = StreamingConfiguration()
        configuration.width = 3840
        configuration.height = 2160
        configuration.bitRateKbps = 40_000
        return configuration
    }
}

/// Events the transport reports while pairing and streaming. The core turns them into
/// `StreamingPhase` transitions; the page never talks to the transport directly.
public enum StreamingTransportEvent: Sendable {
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
    /// False when this build has no protocol core linked (missing enet/nanors/OpenSSL
    /// vendoring or renderer). The core then lands in `.coreUnavailable`, honestly.
    var isAvailable: Bool { get }
    func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                        events: @escaping @Sendable (StreamingTransportEvent) -> Void)
    func disconnect()
    /// Controller state for `LiSendMultiControllerEvent`. No-op before streaming.
    func sendController(_ state: StreamingControllerState)
}

/// Placeholder used until the Limelight subset and moonlight-common-c are linked.
/// Reports nothing and claims no availability, so pairing ends in `.coreUnavailable`.
public final class UnavailableMoonlightTransport: MoonlightTransport {
    public init() {}
    public var isAvailable: Bool { false }
    public func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                               events: @escaping @Sendable (StreamingTransportEvent) -> Void) {}
    public func disconnect() {}
    public func sendController(_ state: StreamingControllerState) {}
}
