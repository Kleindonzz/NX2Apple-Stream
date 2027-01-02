import XCTest
@testable import MoonlightCore

final class MoonlightStreamTests: XCTestCase {
    func testAnnexBSplitThreeAndFourByteStartCodes() {
        let data = Data([0, 0, 0, 1, 0x67, 0x42, 0, 0, 1, 0x68, 0xCE, 0,
                         0, 0, 0, 1, 0x65, 0x88, 0x84])
        let nals = MoonlightStreamSession.nalPayloads(in: data)
        XCTAssertEqual(nals, [Data([0x67, 0x42]), Data([0x68, 0xCE]),
                              Data([0x65, 0x88, 0x84])])
    }

    func testAnnexBWithoutStartCodePassesThrough() {
        XCTAssertEqual(MoonlightStreamSession.nalPayloads(in: Data([0x65, 1, 2])),
                       [Data([0x65, 1, 2])])
        XCTAssertEqual(MoonlightStreamSession.nalPayloads(in: Data()), [])
    }

    func testParameterSetDetection() {
        // H.264 SPS 7 / PPS 8 / IDR 5.
        XCTAssertTrue(MoonlightStreamSession.isParameterSetNAL(Data([0x67]), videoFormat: 0x1))
        XCTAssertTrue(MoonlightStreamSession.isParameterSetNAL(Data([0x68]), videoFormat: 0x1))
        XCTAssertFalse(MoonlightStreamSession.isParameterSetNAL(Data([0x65]), videoFormat: 0x1))
        // HEVC VPS 32 / SPS 33 / PPS 34 / IDR_W_RADL 19, type in bits 1...6.
        XCTAssertTrue(MoonlightStreamSession.isParameterSetNAL(Data([32 << 1]), videoFormat: 0x100))
        XCTAssertTrue(MoonlightStreamSession.isParameterSetNAL(Data([33 << 1]), videoFormat: 0x100))
        XCTAssertTrue(MoonlightStreamSession.isParameterSetNAL(Data([34 << 1]), videoFormat: 0x100))
        XCTAssertFalse(MoonlightStreamSession.isParameterSetNAL(Data([19 << 1]), videoFormat: 0x100))
    }

    func testLengthPrefixedAnnexBKeepsTrailingBytes() {
        // moonlight-ios conversion: 00 00 01 starts only, trailing zero
        // bytes stay on the NAL, 00 00 00 01 leaves one zero behind.
        let data = Data([0, 0, 1, 0x26, 0x01, 0, 0, 0, 1, 0x02, 0x01, 0])
        XCTAssertEqual(MoonlightStreamSession.lengthPrefixedAnnexB(data),
                       Data([0, 0, 0, 3, 0x26, 0x01, 0,
                             0, 0, 0, 3, 0x02, 0x01, 0]))
        XCTAssertEqual(MoonlightStreamSession.lengthPrefixedAnnexB(Data([0x65, 1])),
                       Data([0x65, 1]))
    }

    func testParameterSetPayloadKeepsTrailingBytes() {
        XCTAssertEqual(MoonlightStreamSession.parameterSetPayload(
            in: Data([0, 0, 0, 1, 0x42, 0x01, 0])),
            Data([0x42, 0x01, 0]))
        XCTAssertEqual(MoonlightStreamSession.parameterSetPayload(
            in: Data([0, 0, 1, 0x42, 0x01])),
            Data([0x42, 0x01]))
    }

    func testLaunchReplyParsing() {
        let ok = Data("<root status_code=\"200\"><gamesession>1</gamesession><sessionUrl0>rtsp://192.168.1.10:48010</sessionUrl0></root>".utf8)
        XCTAssertEqual(MoonlightXML.parseLaunchSessionUrl(ok),
                       "rtsp://192.168.1.10:48010")
        let resume = Data("<root status_code=\"200\"><resume>1</resume><sessionUrl0>rtsp://192.168.1.10:48010</sessionUrl0></root>".utf8)
        XCTAssertEqual(MoonlightXML.parseLaunchSessionUrl(resume),
                       "rtsp://192.168.1.10:48010")
        let refused = Data("<root status_code=\"200\"><gamesession>0</gamesession></root>".utf8)
        XCTAssertNil(MoonlightXML.parseLaunchSessionUrl(refused))
    }

    func testServerInfoCurrentGameAndCodecSupport() {
        let xml = Data("<root><hostname>Mac</hostname><currentgame>12345</currentgame><ServerCodecModeSupport>257</ServerCodecModeSupport></root>".utf8)
        let info = MoonlightXML.parseServerInfo(xml)
        XCTAssertEqual(info?.currentGameId, "12345")
        XCTAssertEqual(info?.codecModeSupport, 257)
        XCTAssertEqual(info?.supportsHEVC, true)
    }

    func testSettingsDefaultsAndConfiguration() {
        let settings = StreamingSettings(platform: .iPhone)
        XCTAssertEqual(settings.resolution, .p1080)
        XCTAssertEqual(settings.frameRate, 60)
        XCTAssertEqual(settings.bitRateMbps, 20)
        let config = settings.configuration(platform: .iPhone)
        XCTAssertEqual(config.width, 1920)
        XCTAssertEqual(config.bitRateKbps, 20_000)
        XCTAssertEqual(config.supportedVideoFormats, 0x101)
        XCTAssertEqual(config.audioConfiguration.surroundAudioInfo, 196610)
    }

    func testSettingsCodecHDRAndAudio() {
        var settings = StreamingSettings(platform: .appleTV)
        settings.codecPreference = .h264
        settings.enableHDR = true
        settings.audioConfiguration = .surround71
        var config = settings.configuration(platform: .appleTV)
        XCTAssertEqual(config.codec, .h264)
        XCTAssertEqual(config.supportedVideoFormats, 0x001)
        // Forced H.264 stays even when the host reports HEVC.
        config.apply(serverInfo: StreamingServerInfo(supportsHEVC: true))
        XCTAssertEqual(config.codec, .h264)
        settings.codecPreference = .hevc
        config = settings.configuration(platform: .appleTV)
        XCTAssertEqual(config.supportedVideoFormats, 0x301)
        XCTAssertEqual(config.audioConfiguration.channelCount, 8)
        // Automatic falls back when the host has no HEVC.
        settings.codecPreference = .automatic
        config = settings.configuration(platform: .appleTV)
        config.apply(serverInfo: StreamingServerInfo(supportsHEVC: false))
        XCTAssertEqual(config.codec, .h264)
    }

    func testSettingsCodableRoundTrip() throws {
        var settings = StreamingSettings(platform: .iPhone)
        settings.resolution = .p1440
        settings.frameRate = 120
        settings.bitRateMbps = 80
        settings.swapABXYButtons = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(StreamingSettings.self, from: data), settings)
        // Persisted settings from before the swap key decode with it off.
        let legacy = Data("{\"frameRate\":90}".utf8)
        let decoded = try JSONDecoder().decode(StreamingSettings.self, from: legacy)
        XCTAssertEqual(decoded.frameRate, 90)
        XCTAssertFalse(decoded.swapABXYButtons)
    }

    func testControllerKeyboardFallbackMapping() {
        // The engine's default keyboard layout: the same keys drive the
        // library (WASD/J/K) and a running game (full table).
        var state = StreamingControllerState()
        XCTAssertTrue(StreamingControllerKeyboard.heldKeys(state).isEmpty)
        state.buttonFlags = StreamingControllerState.Button.a
            | StreamingControllerState.Button.right
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state), [0x4A, 0x27])
        state.buttonFlags = StreamingControllerState.Button.b
        // The left stick sends no arrow keys: in a game they moved the
        // camera while the stick itself never arrived.
        state.leftStickY = 20000
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state), [0x4B, 0x57])
        state.leftStickY = 1000
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state), [0x4B])
        state.buttonFlags = StreamingControllerState.Button.x
            | StreamingControllerState.Button.y
            | StreamingControllerState.Button.leftBumper
            | StreamingControllerState.Button.rightBumper
        state.leftTrigger = 255
        state.rightTrigger = 255
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state),
                       [0x55, 0x49, 0x51, 0x45, 0x5A, 0x43])
        state.buttonFlags = StreamingControllerState.Button.start
            | StreamingControllerState.Button.back
            | StreamingControllerState.Button.leftStick
            | StreamingControllerState.Button.rightStick
        state.leftTrigger = 0
        state.rightTrigger = 0
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state),
                       [0x0D, 0x09, 0x08, 0x46, 0x47])
        // Right stick is the mouse view: no key.
        state.buttonFlags = 0
        state.rightStickX = 32767
        state.rightStickY = 32767
        XCTAssertTrue(StreamingControllerKeyboard.heldKeys(state).isEmpty)
    }

    func testSwapFaceButtonsOnlyWhenSettingOn() {
        // Default off (moonlight-ios): labels go as-is, even Nintendo.
        XCTAssertFalse(StreamingSettings(platform: .iPhone).swapABXYButtons)
        XCTAssertFalse(StreamingConfiguration(platform: .iPhone).swapABXYButtons)
        var state = StreamingControllerState()
        state.buttonFlags = StreamingControllerState.Button.a
            | StreamingControllerState.Button.x
            | StreamingControllerState.Button.up
            | StreamingControllerState.Button.leftBumper
        // Xbox/PlayStation pads already match the positional flags.
        XCTAssertEqual(state.wireButtonFlags, state.buttonFlags)
        state.swapABXY = true
        XCTAssertEqual(state.wireButtonFlags,
                       StreamingControllerState.Button.b
                           | StreamingControllerState.Button.y
                           | StreamingControllerState.Button.up
                           | StreamingControllerState.Button.leftBumper)
        // Label-based flags (keyboard fallback, logs) are unchanged:
        // the fallback table reads labels (A=J, X=U, LB=Q, Up arrow).
        XCTAssertEqual(StreamingControllerKeyboard.heldKeys(state), [0x26, 0x4A, 0x51, 0x55])
        XCTAssertTrue(StreamingControllerState.isNintendoLayout(
            productCategory: "Switch Pro Controller"))
        XCTAssertTrue(StreamingControllerState.isNintendoLayout(
            productCategory: "Nintendo Switch Joy-Con (L/R)"))
        XCTAssertFalse(StreamingControllerState.isNintendoLayout(
            productCategory: "Xbox One"))
        XCTAssertFalse(StreamingControllerState.isNintendoLayout(
            productCategory: "DualSense"))
    }

    func testRemoteInputAesIvPutsKeyIdInFirstWord() {
        // AudioStream.c reads the audio key id from the first four
        // bytes (BE32); the last-word layout decrypted every Opus
        // packet with the wrong IV (-4 for the whole stream).
        let iv = MoonlightStreamSession.remoteInputAesIv(riKeyId: 0x01020304)
        XCTAssertEqual(Array(iv[0..<4]), [0x01, 0x02, 0x03, 0x04])
        XCTAssertEqual(Array(iv[4..<16]), [UInt8](repeating: 0, count: 12))
    }

    func testControllerLogSummaryAndButtonNames() {
        var state = StreamingControllerState()
        XCTAssertEqual(StreamingControllerState.buttonNames(for: 0), [])
        XCTAssertTrue(state.logSummary.contains("buttons=none"))
        state.buttonFlags = StreamingControllerState.Button.a
            | StreamingControllerState.Button.up
        state.leftTrigger = 200
        state.leftStickX = -1234
        XCTAssertEqual(
            StreamingControllerState.buttonNames(for: state.buttonFlags), ["A", "Up"])
        XCTAssertTrue(state.logSummary.contains("buttons=A+Up"))
        XCTAssertTrue(state.logSummary.contains("lt=200"))
        XCTAssertTrue(state.logSummary.contains("ls=-1234,0"))
    }

    func testKeyboardRepeaterPulsesHeldArrowOnly() {
        var repeater = StreamingKeyboardRepeater()
        // First sight of the held key starts the clock, no pulse yet.
        XCTAssertTrue(repeater.pulses(held: [0x27], now: 100).isEmpty)
        XCTAssertTrue(repeater.pulses(held: [0x27], now: 100.3).isEmpty)
        // Past the initial delay it pulses, then on the repeat interval.
        XCTAssertEqual(repeater.pulses(held: [0x27], now: 100.5), [0x27])
        XCTAssertTrue(repeater.pulses(held: [0x27], now: 100.55).isEmpty)
        XCTAssertEqual(repeater.pulses(held: [0x27], now: 100.7), [0x27])
        // WASD (held game movement), face keys and Return/Backspace
        // never repeat, however long they are held.
        XCTAssertTrue(repeater.pulses(held: [0x57, 0x4A, 0x0D, 0x08], now: 101).isEmpty)
        XCTAssertTrue(repeater.pulses(held: [0x57, 0x4A, 0x0D, 0x08], now: 105).isEmpty)
        // Release forgets the key: re-pressing restarts the initial delay.
        _ = repeater.pulses(held: [], now: 106)
        XCTAssertTrue(repeater.pulses(held: [0x27], now: 106.1).isEmpty)
        XCTAssertTrue(repeater.pulses(held: [0x27], now: 106.3).isEmpty)
        XCTAssertEqual(repeater.pulses(held: [0x27], now: 106.6), [0x27])
    }

    func testStreamingQueuePolicyBounds() {
        // Video overflow drops non-IDR only, and only past the limit.
        XCTAssertFalse(StreamingQueuePolicy.shouldDropVideoFrame(pending: 6, isIDR: false))
        XCTAssertTrue(StreamingQueuePolicy.shouldDropVideoFrame(pending: 7, isIDR: false))
        XCTAssertFalse(StreamingQueuePolicy.shouldDropVideoFrame(pending: 15, isIDR: true))
        // Backpressure waits only for a small backlog after frames flowed.
        XCTAssertTrue(StreamingQueuePolicy.shouldWaitForDisplayLayer(
            pending: 2, layerReady: false, submittedFrames: 10))
        XCTAssertFalse(StreamingQueuePolicy.shouldWaitForDisplayLayer(
            pending: 2, layerReady: true, submittedFrames: 10))
        XCTAssertFalse(StreamingQueuePolicy.shouldWaitForDisplayLayer(
            pending: 2, layerReady: false, submittedFrames: 0))
        XCTAssertFalse(StreamingQueuePolicy.shouldWaitForDisplayLayer(
            pending: 9, layerReady: false, submittedFrames: 10))
    }

    func testControllerArrivalIdentity() {
        // moonlight-ios arrival only recognises Xbox/PS; Nintendo
        // pads report UNKNOWN, never LI_CTYPE_NINTENDO.
        XCTAssertEqual(StreamingControllerState.controllerType(
            productCategory: "Nintendo Switch Pro Controller"), 0)
        XCTAssertEqual(StreamingControllerState.controllerType(
            productCategory: "Nintendo Switch Joy-Con (L/R)"), 0)
        XCTAssertEqual(StreamingControllerState.controllerType(
            productCategory: "Xbox One"), 1)
        XCTAssertEqual(StreamingControllerState.controllerType(
            productCategory: "DualSense"), 2)
        XCTAssertEqual(StreamingControllerState.controllerType(
            productCategory: "MFi"), 0)
        let state = StreamingControllerState()
        XCTAssertEqual(state.capabilities, 0x01)
        XCTAssertTrue(state.supportedButtonFlags
            & StreamingControllerState.Button.a != 0)
        XCTAssertEqual(
            StreamingControllerState.buttonNames(
                for: StreamingControllerState.Button.special
                    | StreamingControllerState.Button.misc),
            ["Home", "Share"])
    }
}
