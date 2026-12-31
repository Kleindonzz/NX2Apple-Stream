import Foundation
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Stream parameters for one connection (kk 4): iPhone 1080p60 at 20 Mbps,
/// Apple TV 4K60 at 40 Mbps (never 1080p on TV), HEVC with H.264 fallback when
/// the host does not report HEVC. Bitrate stays adjustable within sane bounds.
public struct StreamingConfiguration: Equatable, Sendable {
    public var platform: StreamingPlatform
    public var width: Int
    public var height: Int
    public var frameRate = 60
    public var bitRateKbps: Int {
        didSet { bitRateKbps = min(max(bitRateKbps, 1_000), 150_000) }
    }
    public var codec: StreamingCodec = .hevc
    /// The Sunshine application that opens straight into the launcher library.
    public var appName = StreamingHostApp.defaultName
    /// Client-generated pairing PIN for this attempt, nil when already paired.
    public var pairingPin: String?
    public var playAudioOnPC = false
    /// Moonlight settings, applied from StreamingSettings.
    public var codecPreference: StreamingCodecPreference = .automatic
    public var enableHDR = false
    public var framePacing = false
    public var audioConfiguration: StreamingAudioConfiguration = .stereo
    public var optimizeGameSettings = false
    public var quitAppOnDisconnect = true
    public var videoScaling: StreamingVideoScaling = .stretch
    public var showStats = false
    /// Bitmask of gamepads connected when launch/resume is sent
    /// (moonlight-ios getConnectedGamepadMask). The page fills this in
    /// at connect time; 0 means no pad was connected then.
    public var remoteControllersBitmap = 0
    /// Moonlight's swapABXYButtons setting: off by default, face
    /// buttons go by printed label. On swaps A<->B and X<->Y once,
    /// into Xbox positions, for hosts/games that read by position.
    public var swapABXYButtons = false
    /// Pad-to-keyboard fallback. On by default (hosts without a virtual
    /// gamepad need it); turn off when the host has one (OpenJoystickDriver
    /// on the Mac) so pad and keys do not double-input.
    public var keyboardFallback = true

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
        // Only Automatic follows the host report; a forced codec stays.
        if codecPreference == .automatic, serverInfo.supportsHEVC == false {
            codec = .h264
        }
    }

    /// supportedVideoFormats mask for LiStartConnection. HDR adds the
    /// HEVC Main10 profile Moonlight negotiates for HDR streaming.
    public var supportedVideoFormats: Int32 {
        switch codec {
        case .h264: return 0x001
        case .hevc: return enableHDR ? 0x301 : 0x101
        }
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
    /// Disconnect without quitting the host app session (app went to
    /// background; the session stays resumable on the host).
    func disconnect(quitHostApp: Bool)
    /// Controller state for `LiSendMultiControllerEvent`. No-op before streaming.
    func sendController(_ state: StreamingControllerState)
    /// Hardware decode surface to embed while streaming, nil when this
    /// build has no renderer (macOS, tests, previews).
    var streamDisplayLayer: CALayer? { get }
    /// One-line stats for the overlay, empty when not streaming.
    var streamStatsText: String { get }
    /// Normalized touch on the video area; false = host has no touch
    /// events, caller falls back to mouse position + button.
    @discardableResult
    func sendTouch(eventType: UInt8, pointerId: UInt32, x: Float, y: Float) -> Bool
    func sendMousePosition(x: Int16, y: Int16, referenceWidth: Int16, referenceHeight: Int16)
    func sendMouseButton(pressed: Bool)
    /// Relative mouse move (right-stick camera view in games).
    func sendMouseMove(dx: Int16, dy: Int16)
    func sendKeyboard(keyCode: Int16, pressed: Bool, modifiers: Int8)
}

/// Placeholder for tests and previews; the core default is LimelightTransport.
/// Reports nothing and claims no availability, so pairing ends in `.coreUnavailable`.
/// `LimelightTransport` in MoonlightHTTP.swift is the real HTTP seam behind it.
public extension MoonlightTransport {
    func disconnect(quitHostApp: Bool) { disconnect() }
    func pairingPinRegenerated(_ pin: String) {}
    var streamDisplayLayer: CALayer? { nil }
    var streamStatsText: String { "" }
    @discardableResult
    func sendTouch(eventType: UInt8, pointerId: UInt32, x: Float, y: Float) -> Bool { false }
    func sendMousePosition(x: Int16, y: Int16, referenceWidth: Int16, referenceHeight: Int16) {}
    func sendMouseButton(pressed: Bool) {}
    func sendMouseMove(dx: Int16, dy: Int16) {}
    func sendKeyboard(keyCode: Int16, pressed: Bool, modifiers: Int8) {}
}

public final class UnavailableMoonlightTransport: MoonlightTransport {
    public init() {}
    public var isAvailable: Bool { false }
    public func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                               events: @escaping @Sendable (StreamingTransportEvent) -> Void) {}
    public func disconnect() {}
    public func sendController(_ state: StreamingControllerState) {}
}
