import Foundation
#if canImport(QuartzCore)
import QuartzCore
#endif
#if os(iOS) || os(tvOS)
import AVFoundation
import CoreMedia
import MoonlightCommonC
#endif

/// The live Moonlight stream: moonlight-common-c connection with hardware
/// video decode/render, Opus audio and input return.
///
/// Flow (moonlight-ios Limelight/Stream/Connection.m + VideoDecoderRenderer.m,
/// GPL-3.0, reimplemented in Swift): the transport does applist/launch over
/// mTLS HTTPS, then hands the RTSP session URL and the remote-input key here.
/// `LiStartConnection` runs on a dedicated serial queue (it blocks through
/// the RTSP/control/video/audio/input stages); its callbacks drive an
/// `AVSampleBufferDisplayLayer` (VideoToolbox hardware decode of the Annex B
/// H.264/HEVC units, converted to length-prefixed AVCC/HVCC) and an
/// AVAudioEngine player fed by libopus multistream decoding (the same
/// moonlight-apple-deps zip the crypto libraries come from).
///
/// On macOS the C core does not link (no OpenSSL/expat/opus slices), so
/// starting honestly reports `.rendererUnavailable` there.
public final class MoonlightStreamSession: @unchecked Sendable {
    public typealias Events = @Sendable (StreamingTransportEvent) -> Void

    private let configuration: StreamingConfiguration
    private let events: Events
    private let lock = NSLock()
    private var started = false
    private var stopped = false
    private var heldKeyboardKeys: Set<Int16> = []
    private var keyboardRepeater = StreamingKeyboardRepeater()
    private var inputSendFailures = 0
    /// Arrival signature last accepted by the host (number/mask/type/
    /// supported/caps); nil until LiSendControllerArrivalEvent succeeds.
    private var reportedArrival: String?
    private var loggedArrivalFailure = false

    #if os(iOS) || os(tvOS)
    /// Hardware decode surface the streaming page embeds while inLibrary.
    public let displayLayer = AVSampleBufferDisplayLayer()
    private let queue = DispatchQueue(label: "org.nxnative.shell.moonlight-connection")
    private var formatDescription: CMVideoFormatDescription?
    private var videoFormat: Int32 = 0
    private var parameterSets: [Int32: Data] = [:]   // BUFFER_TYPE_* -> NAL payload
    private var audioEngine: AVAudioEngine?
    private var audioPlayer: AVAudioPlayerNode?
    private var opusDecoder: OpaquePointer?
    private var submittedFrames = 0
    private var submittedBytes = 0
    private var droppedVideoFrames = 0
    private var firstPresentationTimeUs: UInt64?
    private var opusChannels: Int32 = 2
    private var opusSamplesPerFrame: Int32 = 240
    private var audioFramesDecoded = 0
    private var audioDecodeFailures = 0
    private var audioBuffersInFlight = 0
    private var audioDroppedBackpressure = 0
    private var audioPlcFrames = 0
    /// True after a DR_NEED_IDR until a frame submits again: held
    /// frames after the first are dropped with DR_OK so the host is
    /// asked for one IDR, not one per held frame (IDR storm).
    private var idrRequestOutstanding = false
    private var displayRefreshRate = 60
    private var displayLink: CADisplayLink?
    private var displayLinkTarget: DisplayLinkTarget?
    private var attachedSuperlayer: CALayer?
    private var loggedLayerNotAttached = false
    #else
    public var displayLayer: CALayer? { nil }
    #endif

    public init(configuration: StreamingConfiguration, events: @escaping Events) {
        self.configuration = configuration
        self.events = events
        #if os(iOS) || os(tvOS)
        // The view frames the layer at exactly 16:9, so resize (not
        // resizeAspect) like moonlight-ios: aspect handling inside the
        // layer also honors SPS PAR, which can shrink the picture.
        displayLayer.videoGravity = switch configuration.videoScaling {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
        displayLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Hidden until the first IDR is submitted in the hierarchy
        // (moonlight-ios), so a black layer never covers the connecting UI.
        displayLayer.isHidden = true
        // No controlTimebase (moonlight-ios VideoDecoderRenderer sets none):
        // a hand-made timebase starts at zero while sample PTS values live
        // on another clock, so the layer schedules every frame far in the
        // future and the screen stays black even though frames submit.
        #endif
    }

    public var isStarted: Bool { lock.withLock { started } }

    /// The 16-byte remote-input AES IV for a `rikeyid`: the id big-endian
    /// in the FIRST word, zeros after. moonlight-common-c reads the audio
    /// decryption key id from the first four bytes of
    /// `remoteInputAesIv` (AudioStream.c: memcpy + BE32) and builds each
    /// packet IV from `rikeyid + sequenceNumber`; moonlight-ios fills the
    /// IV the same way. Putting the id in the last word (the old code)
    /// made every audio packet decrypt with IV sequence-only, so libopus
    /// rejected all of them with OPUS_INVALID_PACKET (-4) for the whole
    /// stream while video and input (other IV schemes) kept working.
    public static func remoteInputAesIv(riKeyId: Int32) -> [UInt8] {
        var iv = [UInt8](repeating: 0, count: 16)
        let word = UInt32(bitPattern: riKeyId).bigEndian
        withUnsafeBytes(of: word) { iv.replaceSubrange(0..<4, with: $0) }
        return iv
    }

    /// One-line stream stats for the Moonlight-style overlay.
    public var statsText: String {
        #if os(iOS) || os(tvOS)
        let avg = submittedFrames > 0 ? submittedBytes / submittedFrames : 0
        return "\(configuration.width)×\(configuration.height)@\(configuration.frameRate) \(configuration.bitRateKbps / 1000) Mbps \(configuration.codec.rawValue) frames=\(submittedFrames) avgBytes=\(avg)"
        #else
        return ""
        #endif
    }

    // MARK: - Lifecycle

    /// Start the C connection. `riKey` is the 16-byte remote-input AES key
    /// sent as `rikey` in /launch; `riKeyId` becomes the IV's first word
    /// (see `remoteInputAesIv`).
    public func start(address: String, appVersion: String?,
                      codecModeSupport: Int32, sessionUrl: String?,
                      riKey: [UInt8], riKeyId: Int32) {
        #if os(iOS) || os(tvOS)
        lock.withLock { stopped = false }
        MoonlightStreamSession.current = self
        let config = configuration
        let emit = events
        queue.async { [weak self] in
            guard let self else { return }
            var serverInfo = SERVER_INFORMATION()
            LiInitializeServerInformation(&serverInfo)
            var streamConfig = STREAM_CONFIGURATION()
            LiInitializeStreamConfiguration(&streamConfig)
            streamConfig.width = Int32(config.width)
            streamConfig.height = Int32(config.height)
            streamConfig.fps = Int32(config.frameRate)
            // STREAM_CONFIGURATION.bitrate is in Kbps (Limelight.h; SDP
            // x-nv-video[0].initialBitrateKbps / x-ml-video.configuredBitrateKbps).
            // Multiplying by 1000 sent Sunshine 20,000,000 Kbps, its encoder
            // never produced frames, and the client terminated after 10 s
            // with ML_ERROR_NO_VIDEO_TRAFFIC (-100).
            streamConfig.bitrate = Int32(config.bitRateKbps)
            streamConfig.packetSize = 1392
            streamConfig.streamingRemotely = 0   // STREAM_CFG_LOCAL, LAN only
            streamConfig.audioConfiguration = config.audioConfiguration.audioConfigurationValue
            streamConfig.supportedVideoFormats = config.supportedVideoFormats
            streamConfig.clientRefreshRateX100 = Int32(config.frameRate * 100)
            // HDR negotiates Rec. 2020 like Moonlight; SDR stays Rec. 709.
            streamConfig.colorSpace = config.enableHDR ? 2 : 1
            streamConfig.colorRange = 0          // COLOR_RANGE_LIMITED
            streamConfig.encryptionFlags = -1    // ENCFLG_ALL
            withUnsafeMutableBytes(of: &streamConfig.remoteInputAesKey) { raw in
                for (index, byte) in riKey.prefix(16).enumerated() {
                    raw[index] = byte
                }
            }
            withUnsafeMutableBytes(of: &streamConfig.remoteInputAesIv) { raw in
                for (index, byte) in Self.remoteInputAesIv(riKeyId: riKeyId).enumerated() {
                    raw[index] = byte
                }
            }

            var clCallbacks = CONNECTION_LISTENER_CALLBACKS()
            LiInitializeConnectionCallbacks(&clCallbacks)
            clCallbacks.stageStarting = { stage in
                StreamingLog.record("stream stage starting \(stage)")
            }
            clCallbacks.stageComplete = { stage in
                StreamingLog.record("stream stage complete \(stage)")
            }
            clCallbacks.stageFailed = { stage, errorCode in
                StreamingLog.record("stream stage failed \(stage) error \(errorCode)")
                MoonlightStreamSession.current?.connectionFailed(stage: stage, errorCode: errorCode)
            }
            clCallbacks.connectionStarted = {
                StreamingLog.record("stream connection started")
                MoonlightStreamSession.current?.connectionStarted()
            }
            clCallbacks.connectionTerminated = { errorCode in
                // ML_ERROR_NO_VIDEO_TRAFFIC -100 / NO_VIDEO_FRAME -101 /
                // UNEXPECTED_EARLY_TERMINATION -102 (Limelight.h).
                let reason = switch errorCode {
                case 0: "graceful"
                case -100: "noVideoTraffic"
                case -101: "noVideoFrame"
                case -102: "earlyTermination"
                default: "other"
                }
                StreamingLog.record("stream connection terminated error \(errorCode) (\(reason))")
                MoonlightStreamSession.current?.connectionTerminated(errorCode: errorCode)
            }

            var drCallbacks = DECODER_RENDERER_CALLBACKS()
            LiInitializeVideoCallbacks(&drCallbacks)
            drCallbacks.setup = { videoFormat, width, height, redrawRate, _, _ in
                MoonlightStreamSession.current?.videoSetup(
                    videoFormat: videoFormat, width: width, height: height,
                    redrawRate: redrawRate) ?? -1
            }
            drCallbacks.start = {
                StreamingLog.record("video renderer start")
                MoonlightStreamSession.current?.videoStart()
            }
            drCallbacks.stop = {
                StreamingLog.record("video renderer stop")
                MoonlightStreamSession.current?.videoStop()
            }
            drCallbacks.cleanup = {
                MoonlightStreamSession.current?.videoCleanup()
            }
            // Pull renderer (moonlight-ios Connection.m), not DIRECT_SUBMIT:
            // frames are polled and submitted on the main thread from a
            // CADisplayLink, so enqueue, layer geometry and hierarchy all
            // happen where UIKit owns them. Direct submit enqueued from
            // the common-c video thread, racing the SwiftUI embedding of
            // the layer; frames submitted before the layer was in the
            // hierarchy decoded into a layer that stayed black even
            // though status was rendering and ready was true.
            // CAPABILITY_PULL_RENDERER | CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC.
            // No submitDecodeUnit callback with the pull model.
            drCallbacks.capabilities = 0x20 | 0x04

            var arCallbacks = AUDIO_RENDERER_CALLBACKS()
            LiInitializeAudioCallbacks(&arCallbacks)
            arCallbacks.`init` = { _, opusConfig, _, _ in
                guard let opusConfig else { return -1 }
                return MoonlightStreamSession.current?.audioInit(opusConfig: opusConfig) ?? -1
            }
            arCallbacks.start = { MoonlightStreamSession.current?.audioStart() }
            arCallbacks.stop = { MoonlightStreamSession.current?.audioStop() }
            arCallbacks.cleanup = { MoonlightStreamSession.current?.audioCleanup() }
            arCallbacks.decodeAndPlaySample = { sampleData, sampleLength in
                // NULL/0 is common-c asking for packet-loss concealment
                // (moonlight-ios feeds it to opus); swallowing it left
                // a gap and desynced the decoder state.
                if let sampleData, sampleLength > 0 {
                    MoonlightStreamSession.current?.audioDecode(
                        data: sampleData, length: sampleLength)
                } else {
                    MoonlightStreamSession.current?.audioDecodePLC()
                }
            }
            // CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION (moonlight-ios);
            // direct submit delivered audio on the network thread.
            arCallbacks.capabilities = 0x10

            StreamingLog.record("LiStartConnection \(address) \(config.width)x\(config.height)x\(config.frameRate) \(config.bitRateKbps)kbps codec=\(config.codec.rawValue)")
            let result: Int32 = address.withCString { addressPtr in
                (appVersion ?? "").withCString { versionPtr in
                    (sessionUrl ?? "").withCString { sessionPtr in
                        serverInfo.address = addressPtr
                        serverInfo.serverInfoAppVersion = appVersion == nil ? nil : versionPtr
                        serverInfo.serverInfoGfeVersion = nil
                        serverInfo.rtspSessionUrl = sessionUrl == nil ? nil : sessionPtr
                        serverInfo.serverCodecModeSupport = codecModeSupport
                        return LiStartConnection(&serverInfo, &streamConfig,
                                                 &clCallbacks, &drCallbacks, &arCallbacks,
                                                 nil, 0, nil, 0)
                    }
                }
            }
            StreamingLog.record("LiStartConnection returned \(result)")
            if result != 0 {
                self.lock.withLock { self.started = false }
                if !self.lock.withLock({ self.stopped }) {
                    emit(.failed(.streamDropped))
                }
            }
        }
        #else
        StreamingLog.record("stream start unavailable on this platform")
        events(.failed(.rendererUnavailable))
        #endif
    }

    /// Interrupt a pending start, then stop on the connection queue once
    /// LiStartConnection has returned (moonlight-ios stopConnection order).
    public func stop() {
        #if os(iOS) || os(tvOS)
        let wasStarted = lock.withLock { () -> Bool in
            let value = started
            started = false
            stopped = true
            return value
        }
        lock.withLock { reportedArrival = nil; loggedArrivalFailure = false }
        for key in lock.withLock({ () -> Set<Int16> in
            let held = heldKeyboardKeys
            heldKeyboardKeys = []
            keyboardRepeater.reset()
            return held
        }) {
            _ = LiSendKeyboardEvent(key, 0x04, 0)
        }
        LiInterruptConnection()
        videoStop()
        queue.async {
            LiStopConnection()
            StreamingLog.record("LiStopConnection done (wasStarted=\(wasStarted))")
        }
        if MoonlightStreamSession.current === self {
            MoonlightStreamSession.current = nil
        }
        displayLayer.flush()
        #endif
    }

    // MARK: - Input return

    public func sendController(_ state: StreamingControllerState) {
        #if os(iOS) || os(tvOS)
        guard isStarted else { return }
        // Controller arrival first (moonlight-ios reportControllerArrival,
        // GPL-3.0): without it the host never learns the pad's type,
        // supported buttons or capabilities and may not create/emulate
        // a gamepad at all -- multi-controller packets alone are the
        // legacy path Limelight.h tells clients to prefer arrival over.
        // Retry until accepted (fails while the connection is still
        // coming up); re-report when identity/mask changes. Removal
        // (mask 0) goes straight through as an empty multi event.
        var arrivalOK = state.activeGamepadMask == 0
        if !arrivalOK {
            let signature = "\(state.controllerNumber)/\(state.activeGamepadMask)/"
                + "\(state.controllerType)/\(state.supportedButtonFlags)/\(state.capabilities)"
            if lock.withLock({ reportedArrival }) == signature {
                arrivalOK = true
            } else {
                let result = LiSendControllerArrivalEvent(
                    state.controllerNumber, state.activeGamepadMask,
                    state.controllerType, UInt32(bitPattern: state.supportedButtonFlags),
                    state.capabilities)
                if result == 0 {
                    arrivalOK = true
                    lock.withLock { reportedArrival = signature; loggedArrivalFailure = false }
                    StreamingLog.record(
                        "controller arrival reported number=\(state.controllerNumber) "
                        + "mask=\(state.activeGamepadMask) type=\(state.controllerType) "
                        + "supported=\(state.supportedButtonFlags) caps=\(state.capabilities)")
                } else if lock.withLock({ () -> Bool in
                    let logged = loggedArrivalFailure
                    loggedArrivalFailure = true
                    return logged
                }) == false {
                    StreamingLog.record("controller arrival failed result=\(result), retrying")
                }
            }
        } else {
            lock.withLock { reportedArrival = nil }
        }
        if arrivalOK {
            let sent = LiSendMultiControllerEvent(
                state.controllerNumber, state.activeGamepadMask,
                state.wireButtonFlags, state.leftTrigger, state.rightTrigger,
                state.leftStickX, state.leftStickY,
                state.rightStickX, state.rightStickY)
            if sent != 0 { noteInputSendFailure("controller event", code: sent) }
        }
        // Keyboard fallback (see StreamingControllerKeyboard): macOS
        // Sunshine has no virtual gamepad without the licensed Virtual
        // HID Broker, so pad packets alone cannot move the launcher.
        // Only advance the held set for keys the C core accepted: the old
        // code recorded the edge before sending and discarded the result,
        // so a press that landed while the input stream was not ready
        // (-2) or its queue was full was lost for good and the launcher
        // never saw it. A failed key stays un-held (or held, for a failed
        // release) and the next poll retries it while the button state
        // still calls for it.
        let held = configuration.keyboardFallback
            ? StreamingControllerKeyboard.heldKeys(state) : []
        let previous = lock.withLock { heldKeyboardKeys }
        if held != previous {
            StreamingLog.record(
                "controller keyboard fallback keys="
                + held.sorted().map { String(format: "0x%02X", $0) }.joined(separator: ","))
        }
        var confirmed = previous
        for key in held.subtracting(previous) {
            let code = LiSendKeyboardEvent(key, 0x03, 0)
            if code == 0 { confirmed.insert(key) }
            else { noteInputSendFailure("keyboard down \(key)", code: code) }
        }
        for key in previous.subtracting(held) {
            let code = LiSendKeyboardEvent(key, 0x04, 0)
            if code == 0 { confirmed.remove(key) }
            else { noteInputSendFailure("keyboard up \(key)", code: code) }
        }
        // Held D-pad arrows repeat (see StreamingKeyboardRepeater):
        // pulse up+down so the host monitor sees a fresh key-down.
        let pulses = lock.withLock {
            keyboardRepeater.pulses(held: confirmed,
                                    now: ProcessInfo.processInfo.systemUptime)
        }
        for key in pulses {
            _ = LiSendKeyboardEvent(key, 0x04, 0)
            let code = LiSendKeyboardEvent(key, 0x03, 0)
            if code != 0 {
                confirmed.remove(key)
                noteInputSendFailure("keyboard repeat \(key)", code: code)
            }
        }
        lock.withLock { heldKeyboardKeys = confirmed }
        #endif
    }

    #if os(iOS) || os(tvOS)
    /// Input send failures were silently discarded, so the runtime log
    /// claimed states were sent while the launcher saw nothing. Log the
    /// first and every 300th (polls run at 60 Hz).
    private func noteInputSendFailure(_ what: String, code: Int32) {
        let count = lock.withLock { () -> Int in
            inputSendFailures += 1
            return inputSendFailures
        }
        if count == 1 || count % 300 == 0 {
            StreamingLog.record("input send failed \(what) code=\(code) failures=\(count)")
        }
    }
    #endif

    /// Normalized (0...1) touch on the video area. Returns false when the
    /// host does not support touch events, so the caller can fall back to
    /// absolute mouse position + button.
    @discardableResult
    public func sendTouch(eventType: UInt8, pointerId: UInt32,
                          x: Float, y: Float) -> Bool {
        #if os(iOS) || os(tvOS)
        guard isStarted else { return false }
        // LI_TOUCH_EVENT_* types, LI_ROT_UNKNOWN pressure unknown = 0.
        let result = LiSendTouchEvent(eventType, pointerId, x, y, 0, 0, 0, 0xFFFF)
        return result != -5501   // LI_ERR_UNSUPPORTED
        #else
        return false
        #endif
    }

    public func sendMousePosition(x: Int16, y: Int16,
                                  referenceWidth: Int16, referenceHeight: Int16) {
        #if os(iOS) || os(tvOS)
        guard isStarted else { return }
        _ = LiSendMousePositionEvent(x, y, referenceWidth, referenceHeight)
        #endif
    }

    public func sendMouseButton(pressed: Bool) {
        #if os(iOS) || os(tvOS)
        guard isStarted else { return }
        // BUTTON_ACTION_PRESS 0x07 / RELEASE 0x08, BUTTON_LEFT 0x01.
        _ = LiSendMouseButtonEvent(pressed ? 0x07 : 0x08, 0x01)
        #endif
    }

    public func sendMouseMove(dx: Int16, dy: Int16) {
        #if os(iOS) || os(tvOS)
        guard isStarted, dx != 0 || dy != 0 else { return }
        _ = LiSendMouseMoveEvent(dx, dy)
        #endif
    }

    public func sendKeyboard(keyCode: Int16, pressed: Bool, modifiers: Int8 = 0) {
        #if os(iOS) || os(tvOS)
        guard isStarted else { return }
        // KEY_ACTION_DOWN 0x03 / UP 0x04, Win32 virtual key codes.
        _ = LiSendKeyboardEvent(keyCode, pressed ? 0x03 : 0x04, modifiers)
        #endif
    }

    // MARK: - Connection callbacks (iOS/tvOS)

    #if os(iOS) || os(tvOS)
    /// The C callbacks without a context parameter (submit/decode/started)
    /// reach the one live session through here. One stream at a time is a
    /// moonlight-common-c constraint (LiStartConnection is not thread-safe).
    private final class DisplayLinkTarget: NSObject {
        var handler: (() -> Void)?
        @objc func tick() { handler?() }
    }

    private final class CurrentBox: @unchecked Sendable {
        let lock = NSLock()
        weak var session: MoonlightStreamSession?
    }
    private static let currentBox = CurrentBox()
    fileprivate static var current: MoonlightStreamSession? {
        get { currentBox.lock.withLock { currentBox.session } }
        set { currentBox.lock.withLock { currentBox.session = newValue } }
    }

    private func connectionStarted() {
        lock.withLock { started = true }
        events(.streaming)
    }

    private func connectionFailed(stage: Int32, errorCode: Int32) {
        lock.withLock { started = false }
        if !lock.withLock({ stopped }) {
            events(.failed(.streamDropped))
        }
    }

    private func connectionTerminated(errorCode: Int32) {
        let wasStarted = lock.withLock { () -> Bool in
            let value = started
            started = false
            return value
        }
        if wasStarted, !lock.withLock({ stopped }) {
            events(.disconnected(.streamDropped))
        }
    }

    // MARK: Video

    private func videoSetup(videoFormat: Int32, width: Int32, height: Int32,
                            redrawRate: Int32) -> Int32 {
        self.videoFormat = videoFormat
        submittedFrames = 0
        submittedBytes = 0
        droppedVideoFrames = 0
        firstPresentationTimeUs = nil
        formatDescription = nil
        parameterSets = [:]
        attachedSuperlayer = nil
        loggedLayerNotAttached = false
        idrRequestOutstanding = false
        DispatchQueue.main.async { [weak self] in self?.displayLayer.isHidden = true }
        StreamingLog.record("video setup format=\(videoFormat) \(width)x\(height)@\(redrawRate)")
        // VIDEO_FORMAT_MASK_H264 0xF / MASK_H265 0xF00.
        return (videoFormat & 0xF) != 0 || (videoFormat & 0xF00) != 0 ? 0 : -1
    }

    /// Pull-model frame pump (moonlight-ios VideoDecoderRenderer start/
    /// displayLinkCallback): a CADisplayLink on the main run loop polls
    /// queued frames and submits them on the main thread.
    private func videoStart() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.displayLink == nil else { return }
            let target = DisplayLinkTarget()
            target.handler = { [weak self] in self?.pollVideoFrames() }
            let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick))
            // Poll at the stream rate (moonlight-ios
            // preferredFrameRateRange), not the display's fastest.
            let fps = Float(min(max(self.configuration.frameRate, 30), 120))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: fps, maximum: fps, preferred: fps)
            // duration is the frame interval at the display maximum.
            self.displayRefreshRate = link.duration > 0
                ? max(1, Int((1 / link.duration).rounded())) : 60
            link.add(to: .main, forMode: .common)
            self.displayLinkTarget = target
            self.displayLink = link
        }
    }

    private func videoStop() {
        let invalidate = { [weak self] in
            self?.displayLink?.invalidate()
            self?.displayLink = nil
            self?.displayLinkTarget = nil
        }
        if Thread.isMainThread {
            invalidate()
        } else {
            DispatchQueue.main.sync(execute: invalidate)
        }
    }

    private func pollVideoFrames() {
        // Backpressure (StreamingQueuePolicy): the old loop drained the
        // whole C queue into the display layer every tick, however far
        // behind the layer was, so a burst became queued latency. Now a
        // small backlog waits in the C queue while the layer is not
        // ready, each tick submits a bounded number, and an overflowing
        // queue drops non-IDR frames, completing through needIDR() so
        // the host is asked for one fresh IDR per episode, not one per
        // dropped frame.
        let pending = LiGetPendingVideoFrames()
        if StreamingQueuePolicy.shouldWaitForDisplayLayer(
            pending: pending,
            layerReady: displayLayer.isReadyForMoreMediaData,
            submittedFrames: submittedFrames) {
            return
        }
        var submittedThisTick = 0
        var handle: UnsafeMutableRawPointer?
        var decodeUnit: UnsafeMutablePointer<DECODE_UNIT>?
        while LiPollNextVideoFrame(&handle, &decodeUnit) {
            let isIDR = decodeUnit?.pointee.frameType == 0x01
            if StreamingQueuePolicy.shouldDropVideoFrame(
                pending: LiGetPendingVideoFrames() + 1, isIDR: isIDR) {
                droppedVideoFrames += 1
                if droppedVideoFrames == 1 || droppedVideoFrames % 60 == 0 {
                    StreamingLog.record("video queue overflow: dropped frame, need IDR (dropped=\(droppedVideoFrames) pending=\(pending))")
                }
                LiCompleteVideoFrame(handle, needIDR())
                handle = nil
                decodeUnit = nil
                continue
            }
            let status = decodeUnit.map { submit(decodeUnit: $0) } ?? -1
            LiCompleteVideoFrame(handle, status)
            handle = nil
            decodeUnit = nil
            submittedThisTick += 1
            if submittedThisTick >= StreamingQueuePolicy.videoMaxSubmitPerTick { break }
            // Moonlight frame pacing: keep one pending frame to smooth
            // network jitter at the cost of a frame of latency, only
            // when the display refresh can actually present at the
            // stream rate (>= 0.9x fps); below that retaining a frame
            // just adds latency the display cannot repay.
            if configuration.framePacing,
               Double(displayRefreshRate) >= 0.9 * Double(configuration.frameRate),
               LiGetPendingVideoFrames() == 1 { break }
        }
    }

    private func videoCleanup() {
        formatDescription = nil
        parameterSets = [:]
        DispatchQueue.main.async { [weak self] in self?.displayLayer.flush() }
    }

    /// Ask the host for an IDR once per hold episode. Further held
    /// frames return DR_OK (dropped) until one submits, instead of
    /// DR_NEED_IDR per frame flooding the control stream.
    private func needIDR() -> Int32 {
        if idrRequestOutstanding { return 0 }
        idrRequestOutstanding = true
        return -1
    }

    /// One Annex B decode unit -> one CMSampleBuffer on the display layer.
    /// Returns DR_OK (0) or DR_NEED_IDR (-1) when the decoder cannot take it.
    private func submit(decodeUnit: UnsafeMutablePointer<DECODE_UNIT>) -> Int32 {
        // Main thread only (display link). Never enqueue into a layer that
        // is not in the view hierarchy yet, and flush + request an IDR if
        // the layer was re-parented mid-stream (full-screen cover,
        // rotation): AVSampleBufferDisplayLayer can keep decoding into a
        // detached/re-attached layer and present black while reporting
        // rendering/ready. Holding frames with DR_NEED_IDR makes the host
        // send a fresh IDR once the layer is actually on screen.
        guard let superlayer = displayLayer.superlayer else {
            if !loggedLayerNotAttached {
                loggedLayerNotAttached = true
                StreamingLog.record("video frame held: display layer not in hierarchy, need IDR")
            }
            return needIDR()
        }
        if let attachedSuperlayer, attachedSuperlayer !== superlayer {
            StreamingLog.record("display layer re-parented, flushing for IDR")
            displayLayer.flush()
            self.attachedSuperlayer = superlayer
            formatDescription = nil
            return needIDR()
        }
        attachedSuperlayer = superlayer
        let unit = decodeUnit.pointee
        var entry = unit.bufferList
        var picData = Data()
        while let current = entry {
            let buffer = current.pointee
            if let data = buffer.data, buffer.length > 0 {
                let bytes = Data(bytes: data, count: Int(buffer.length))
                switch buffer.bufferType {
                case 0x01, 0x02, 0x03:   // SPS / PPS / VPS
                    // Raw parameter set minus its start code, trailing
                    // bytes kept, exactly as moonlight-ios passes
                    // entry->data + startLen with length - startLen.
                    parameterSets[buffer.bufferType] =
                        Self.parameterSetPayload(in: bytes)
                default:                 // BUFFER_TYPE_PICDATA
                    picData.append(bytes)
                }
            }
            entry = buffer.next
        }
        // Assemble contiguous PICDATA first, then convert once, exactly
        // as moonlight-ios submitDecodeUnit does. Converting each entry
        // separately corrupted any NAL split across entries (a fragment
        // without a start code went in raw, with no length prefix), so
        // the decoder was handed a malformed sample and presented black
        // while frames kept submitting. Moonlight on the same host
        // showed the picture because it concatenates first.
        let sampleData = Self.lengthPrefixedAnnexB(picData)
        guard !picData.isEmpty, !sampleData.isEmpty else { return needIDR() }

        if formatDescription == nil || unit.frameType == 0x01 {   // FRAME_TYPE_IDR
            if let rebuilt = makeFormatDescription() {
                if formatDescription == nil
                    || !CMFormatDescriptionEqual(rebuilt, otherFormatDescription: formatDescription!) {
                    // No flush here, and never an async one: the old
                    // main-queue flush landed after this IDR was enqueued,
                    // wiped it, and every following P-frame had no reference
                    // to decode against — black until a new IDR that nobody
                    // requested. Sample buffers carry their own format
                    // description; the layer picks the change up itself
                    // (moonlight-ios rebuilds formatDesc per IDR, no flush).
                    formatDescription = rebuilt
                }
            } else if formatDescription == nil {
                StreamingLog.record("video format description unavailable, need IDR")
                return needIDR()
            }
        }
        guard let formatDescription else { return needIDR() }
        if displayLayer.status == .failed {
            StreamingLog.record("display layer failed (\(String(describing: displayLayer.error))), flushing for IDR")
            // Synchronous, before returning DR_NEED_IDR, so the requested
            // IDR cannot be enqueued and then wiped by a late flush.
            displayLayer.flush()
            return needIDR()
        }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = sampleData.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: sampleData.count,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                dataLength: sampleData.count, flags: 0, blockBufferOut: &blockBuffer)
                == noErr && CMBlockBufferReplaceDataBytes(
                    with: base, blockBuffer: blockBuffer!, offsetIntoDestination: 0,
                    dataLength: sampleData.count) == noErr ? noErr : -1
        }
        guard blockStatus == noErr, let blockBuffer else { return needIDR() }

        // PTS from the decode unit, rebased to the first submitted
        // frame. presentationTimeUs derives from the host RTP timestamp,
        // whose epoch is the host's clock, not this layer's: handed over
        // raw, every frame can sit far in the layer's future and never
        // present while status reads rendering and ready reads true
        // (the device black screen at 1500 submitted frames). Rebasing
        // keeps frame spacing and drops the foreign epoch.
        if firstPresentationTimeUs == nil {
            firstPresentationTimeUs = unit.presentationTimeUs
        }
        let rebasedUs = unit.presentationTimeUs >= (firstPresentationTimeUs ?? 0)
            ? unit.presentationTimeUs - (firstPresentationTimeUs ?? 0) : 0
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(rebasedUs),
                                          timescale: 1_000_000),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: blockBuffer,
            formatDescription: formatDescription, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer)
        guard sampleStatus == noErr, let sampleBuffer else { return needIDR() }
        // Live stream: present on enqueue, do not let the layer schedule
        // against a timeline nobody here controls. This is the one
        // deliberate deviation from moonlight-ios, whose layer is in
        // the hierarchy from connection start; ours is embedded by
        // SwiftUI only once the phase flips to inLibrary, and frames
        // enqueued around that transition presented black.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        displayLayer.enqueue(sampleBuffer)
        displayLayer.isHidden = false
        idrRequestOutstanding = false
        loggedLayerNotAttached = false
        submittedFrames += 1
        submittedBytes += sampleData.count
        if submittedFrames == 1 || submittedFrames % 300 == 0 {
            let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
            StreamingLog.record("video frame \(submittedFrames) submitted idr=\(unit.frameType == 0x01) layerStatus=\(displayLayer.status.rawValue) ready=\(displayLayer.isReadyForMoreMediaData) hidden=\(displayLayer.isHidden) frame=\(Int(displayLayer.frame.width))x\(Int(displayLayer.frame.height)) bounds=\(Int(displayLayer.bounds.width))x\(Int(displayLayer.bounds.height)) ptsUs=\(unit.presentationTimeUs) rebasedUs=\(rebasedUs) bytes=\(sampleData.count) avgBytes=\(submittedBytes / max(1, submittedFrames)) video=\(dimensions.width)x\(dimensions.height)")
        }
        return 0
    }

    private func makeFormatDescription() -> CMVideoFormatDescription? {
        let isHEVC = (videoFormat & 0xF00) != 0
        var sets: [Data] = []
        if isHEVC {
            guard let vps = parameterSets[0x03], let sps = parameterSets[0x01],
                  let pps = parameterSets[0x02] else { return nil }
            sets = [vps, sps, pps]
        } else {
            guard let sps = parameterSets[0x01], let pps = parameterSets[0x02]
            else { return nil }
            sets = [sps, pps]
        }
        var description: CMVideoFormatDescription?
        let status: OSStatus = sets.withUnsafeBufferPointers { pointers, sizes in
            if isHEVC {
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: sets.count,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, extensions: nil,
                    formatDescriptionOut: &description)
            }
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: nil, parameterSetCount: sets.count,
                parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, formatDescriptionOut: &description)
        }
        return status == noErr ? description : nil
    }

    // MARK: Audio

    private func audioInit(opusConfig: UnsafePointer<OPUS_MULTISTREAM_CONFIGURATION>) -> Int32 {
        let config = opusConfig.pointee
        audioFramesDecoded = 0
        audioDecodeFailures = 0
        audioBuffersInFlight = 0
        audioDroppedBackpressure = 0
        audioPlcFrames = 0
        opusChannels = config.channelCount
        opusSamplesPerFrame = config.samplesPerFrame
        var mapping = config.mapping
        var error: Int32 = 0
        opusDecoder = withUnsafeBytes(of: &mapping) { raw in
            opus_multistream_decoder_create(
                config.sampleRate, config.channelCount, config.streams,
                config.coupledStreams,
                raw.baseAddress!.assumingMemoryBound(to: UInt8.self), &error)
        }
        StreamingLog.record("audio init \(config.sampleRate)Hz channels=\(config.channelCount) streams=\(config.streams) coupled=\(config.coupledStreams) samplesPerFrame=\(config.samplesPerFrame) error=\(error)")
        guard opusDecoder != nil, error == 0 else { return -1 }

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: Double(config.sampleRate),
            channels: AVAudioChannelCount(max(1, config.channelCount)),
            interleaved: true) else { return -1 }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        audioEngine = engine
        audioPlayer = player
        return 0
    }

    private func audioStart() {
        guard let audioEngine, let audioPlayer else { return }
        do {
            try audioEngine.start()
            audioPlayer.play()
            StreamingLog.record("audio start")
        } catch {
            StreamingLog.record("audio engine start failed: \(error)")
        }
    }

    private func audioStop() {
        StreamingLog.record("audio stop frames=\(audioFramesDecoded) failures=\(audioDecodeFailures) droppedBackpressure=\(audioDroppedBackpressure) plc=\(audioPlcFrames) inFlight=\(audioBuffersInFlight) videoDropped=\(droppedVideoFrames)")
        audioPlayer?.stop()
        audioEngine?.stop()
    }

    private func audioCleanup() {
        audioStop()
        if let opusDecoder { opus_multistream_decoder_destroy(opusDecoder) }
        opusDecoder = nil
        audioPlayer = nil
        audioEngine = nil
    }

    /// Packet-loss concealment: common-c calls decodeAndPlaySample
    /// with NULL/0 for a lost packet; opus synthesises one frame.
    private func audioDecodePLC() {
        audioPlcFrames += 1
        if audioPlcFrames == 1 || audioPlcFrames % 500 == 0 {
            StreamingLog.record("audio plc frame \(audioPlcFrames)")
        }
        decodeAndSchedule(data: nil, length: 0)
    }

    private func audioDecode(data: UnsafeMutablePointer<Int8>, length: Int32) {
        // Backpressure (moonlight-ios): if common-c already holds
        // >30 ms of pending audio, or too many buffers are scheduled
        // ahead of playback, drop this frame whole instead of letting
        // latency and the queue grow without bound (audio queue
        // overflow in device logs).
        let pendingMs = LiGetPendingAudioDuration()
        let inFlight = lock.withLock { audioBuffersInFlight }
        if pendingMs > 30 || inFlight >= 16 {
            audioDroppedBackpressure += 1
            if audioDroppedBackpressure == 1
                || audioDroppedBackpressure % 500 == 0 {
                StreamingLog.record(
                    "audio dropped backpressure count=\(audioDroppedBackpressure) "
                    + "pendingMs=\(pendingMs) inFlight=\(inFlight)")
            }
            return
        }
        decodeAndSchedule(
            data: UnsafeRawPointer(data).assumingMemoryBound(to: UInt8.self),
            length: length)
    }

    private func decodeAndSchedule(data: UnsafePointer<UInt8>?, length: Int32) {
        guard let opusDecoder, let audioPlayer else { return }
        let format = audioPlayer.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { return }
        let frameCapacity = AVAudioFrameCount(max(1, opusSamplesPerFrame))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: frameCapacity),
              let channelData = buffer.int16ChannelData else { return }
        let decoded = opus_multistream_decode(
            opusDecoder, data, length, channelData[0], opusSamplesPerFrame, 0)
        guard decoded > 0 else {
            audioDecodeFailures += 1
            if audioDecodeFailures == 1 || audioDecodeFailures % 500 == 0 {
                StreamingLog.record("audio decode failed result=\(decoded) failures=\(audioDecodeFailures) bytes=\(length)")
            }
            return
        }
        buffer.frameLength = AVAudioFrameCount(decoded)
        lock.withLock { audioBuffersInFlight += 1 }
        audioPlayer.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.audioBuffersInFlight = max(0, self.audioBuffersInFlight - 1)
            }
        }
        audioFramesDecoded += 1
        if audioFramesDecoded == 1 || audioFramesDecoded % 500 == 0 {
            StreamingLog.record("audio frame \(audioFramesDecoded) decoded=\(decoded) channels=\(opusChannels) bytes=\(length) failures=\(audioDecodeFailures)")
        }
    }
    #endif

    // MARK: - Annex B helpers (pure, unit-tested)

    /// Split Annex B data (00 00 01 / 00 00 00 01 start codes) into NAL
    /// payloads without start codes or trailing zero bytes.
    public static func nalPayloads(in data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(payloadStart: Int, codeStart: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append((index + 3, index))
                index += 3
            } else if index + 3 < bytes.count, bytes[index] == 0,
                      bytes[index + 1] == 0, bytes[index + 2] == 0,
                      bytes[index + 3] == 1 {
                starts.append((index + 4, index))
                index += 4
            } else {
                index += 1
            }
        }
        guard !starts.isEmpty else {
            return data.isEmpty ? [] : [data]
        }
        var payloads: [Data] = []
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1].codeStart : bytes.count
            var slice = Array(bytes[start.payloadStart..<end])
            while slice.last == 0 { slice.removeLast() }
            if !slice.isEmpty { payloads.append(Data(slice)) }
        }
        return payloads
    }

    public static func firstNALPayload(in data: Data) -> Data? {
        nalPayloads(in: data).first
    }

    /// Parameter-set entry minus its Annex B start code (3 or 4 bytes),
    /// trailing bytes kept (moonlight-ios startLen logic).
    public static func parameterSetPayload(in data: Data) -> Data {
        let bytes = [UInt8](data)
        if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0,
           bytes[2] == 0, bytes[3] == 1 {
            return Data(bytes[4...])
        }
        if bytes.count >= 3, bytes[0] == 0, bytes[1] == 0, bytes[2] == 1 {
            return Data(bytes[3...])
        }
        return data
    }

    /// Annex B to length-prefixed exactly as moonlight-ios
    /// updateAnnexBBufferForRange: find 00 00 01 starts, each NAL is
    /// everything from after its start code to the next start code
    /// (a 00 00 00 01 sequence therefore leaves one leading zero byte
    /// on the previous NAL, as upstream does), 4-byte big-endian
    /// length prefix in front. No start code: data unchanged.
    public static func lengthPrefixedAnnexB(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var starts: [Int] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append(index)
                index += 3
            } else {
                index += 1
            }
        }
        guard !starts.isEmpty else { return data }
        var out = Data()
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1] : bytes.count
            let payload = bytes[(start + 3)..<end]
            var length = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(contentsOf: payload)
        }
        return out
    }

    /// SPS/PPS (H.264 types 7/8) and VPS/SPS/PPS (HEVC types 32/33/34) ride
    /// in the format description, never in the sample data.
    public static func isParameterSetNAL(_ nal: Data, videoFormat: Int32) -> Bool {
        guard let first = nal.first else { return false }
        if (videoFormat & 0xF00) != 0 {   // HEVC
            let type = (first >> 1) & 0x3F
            return type == 32 || type == 33 || type == 34
        }
        let type = first & 0x1F
        return type == 7 || type == 8
    }
}

#if os(iOS) || os(tvOS)
// libopus multistream decoder (BSD-3-Clause, from the pinned
// moonlight-apple-deps zip; see tools/fetch_moonlight_deps.py). Declared
// here instead of vendoring the opus headers.
@_silgen_name("opus_multistream_decoder_create")
private func opus_multistream_decoder_create(
    _ sampleRate: Int32, _ channels: Int32, _ streams: Int32,
    _ coupledStreams: Int32, _ mapping: UnsafePointer<UInt8>,
    _ error: UnsafeMutablePointer<Int32>) -> OpaquePointer?

@_silgen_name("opus_multistream_decode")
private func opus_multistream_decode(
    _ decoder: OpaquePointer, _ data: UnsafePointer<UInt8>?, _ length: Int32,
    _ pcm: UnsafeMutablePointer<Int16>, _ frameSize: Int32,
    _ decodeFec: Int32) -> Int32

@_silgen_name("opus_multistream_decoder_destroy")
private func opus_multistream_decoder_destroy(_ decoder: OpaquePointer)

private extension Array where Element == Data {
    /// Borrow every element's bytes at once for the CM parameter-set calls.
    func withUnsafeBufferPointers<T>(
        _ body: ([UnsafePointer<UInt8>], [Int]) -> T) -> T {
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        func borrow(_ index: Int) -> T {
            if index == count { return body(pointers, sizes) }
            return self[index].withUnsafeBytes { raw in
                pointers.append(raw.baseAddress!.assumingMemoryBound(to: UInt8.self))
                sizes.append(self[index].count)
                defer { pointers.removeLast(); sizes.removeLast() }
                return borrow(index + 1)
            }
        }
        return borrow(0)
    }
}
#endif
