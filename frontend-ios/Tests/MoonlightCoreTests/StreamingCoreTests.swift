import Foundation
import XCTest
@testable import MoonlightCore

private final class FakeTransport: MoonlightTransport {
    var isAvailable = true
    var events: [StreamingTransportEvent] = []
    func pairAndConnect(host: StreamingHost, configuration: StreamingConfiguration,
                        events: @escaping @Sendable (StreamingTransportEvent) -> Void) {
        for event in self.events { events(event) }
    }
    func disconnect() {}
    func sendController(_ state: StreamingControllerState) {}
}

@MainActor
final class StreamingCoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "StreamingCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testUnavailableTransportLandsInCoreUnavailable() {
        let core = StreamingCore(transport: UnavailableMoonlightTransport(), defaults: makeDefaults())
        core.addHost(address: "192.168.1.10")
        core.startPairing()
        XCTAssertEqual(core.phase, .coreUnavailable)
    }

    func testPairingFlowReachesLibraryAndMarksPaired() async {
        let transport = FakeTransport()
        transport.events = [.pairingPin("1234"), .paired(serverId: "abc"), .streaming]
        let defaults = makeDefaults()
        let core = StreamingCore(transport: transport, defaults: defaults)
        core.addHost(address: "192.168.1.10")
        core.startPairing()
        // Events hop through a MainActor task; let them land.
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.phase, .inLibrary)
        XCTAssertEqual(core.savedHosts.first?.isPaired, true)
        XCTAssertEqual(defaults.stringArray(forKey: "streaming.pairedHosts"), ["192.168.1.10"])
        XCTAssertEqual(defaults.string(forKey: "streaming.lastHost"), "192.168.1.10")
    }

    func testPINShownOnlyWhenTransportDispatchesGetServerCert() async {
        // No pairingPin event yet: the PIN must not be typeable (phase
        // stays connecting) until the host holds a pending pairing.
        let transport = FakeTransport()
        let core = StreamingCore(transport: transport, defaults: makeDefaults())
        core.addHost(address: "192.168.1.10")
        core.startPairing()
        XCTAssertEqual(core.phase, .connecting)
        // A second tap while connecting does not restart the attempt.
        core.startPairing()
        XCTAssertEqual(core.phase, .connecting)
        transport.events = [.pairingPin("4321")]
        // Drive the dispatch event through a fresh attempt on a new core
        // whose transport reports it, mirroring LimelightTransport.
        let core2 = StreamingCore(transport: transport, defaults: makeDefaults())
        core2.addHost(address: "192.168.1.10")
        core2.startPairing()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core2.phase, .pairing(pin: "4321"))
    }

    func testFailureCarriesReason() async {
        let transport = FakeTransport()
        transport.events = [.failed(.pairingRejected)]
        let core = StreamingCore(transport: transport, defaults: makeDefaults())
        core.addHost(address: "mac.local")
        core.startPairing()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.phase, .failed(.pairingRejected))
    }

    func testAppSelectionDefaultsToNX2AppleAndNeverDesktop() {
        XCTAssertEqual(StreamingAppSelection.select(from: ["Desktop", "NX2Apple"]),
                       .library(appName: "NX2Apple"))
        XCTAssertEqual(StreamingAppSelection.select(from: ["Desktop", "Steam"]),
                       .fallbackList(apps: ["Desktop", "Steam"]))
    }

    func testPINRegenerationNeverReusesAndRejectionMintsNew() {
        var pins = ["1111", "1111", "2222", "3333"]
        let next = { pins.removeFirst() }
        var session = PairingPINSession(generate: next)
        XCTAssertEqual(session.pin, "1111")
        session.regenerate(generate: next)
        XCTAssertEqual(session.pin, "2222")
        session.markRejected(generate: next)
        XCTAssertEqual(session.rejectedPIN, "2222")
        XCTAssertEqual(session.pin, "3333")
    }

    func testPairingOutcomeFailureMapping() {
        XCTAssertNil(PairingOutcome.paired.failure)
        XCTAssertEqual(PairingOutcome.pinRejected.failure, .pairingRejected)
        XCTAssertEqual(PairingOutcome.authFailed.failure, .authFailed)
        XCTAssertEqual(PairingOutcome.credentialsMissing.failure, .credentialsMissing)
        XCTAssertEqual(PairingOutcome.unreachable.failure, .hostUnreachable)
    }

    func testPlatformPresetsAndCodecFallback() {
        let phone = StreamingConfiguration(platform: .iPhone)
        XCTAssertEqual(phone.width, 1920); XCTAssertEqual(phone.bitRateKbps, 20_000)
        var tv = StreamingConfiguration(platform: .appleTV)
        XCTAssertEqual(tv.width, 3840); XCTAssertEqual(tv.height, 2160)
        XCTAssertEqual(tv.bitRateKbps, 40_000)
        tv.bitRateKbps = 30_000
        XCTAssertEqual(tv.bitRateKbps, 30_000)
        tv.apply(serverInfo: StreamingServerInfo(supportsHEVC: false))
        XCTAssertEqual(tv.codec, .h264)
    }

    func testExitConfirmationAndManualDisconnectCopy() async {
        let transport = FakeTransport()
        transport.events = [.streaming]
        let core = StreamingCore(transport: transport, defaults: makeDefaults())
        core.addHost(address: "192.168.1.10")
        core.startPairing()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.phase, .inLibrary)
        core.requestExit()
        XCTAssertEqual(core.exitState, .awaitingConfirmation)
        XCTAssertEqual(core.phase, .inLibrary)
        core.cancelExit()
        XCTAssertEqual(core.exitState, .none)
        core.requestExit()
        core.confirmExit()
        XCTAssertEqual(core.phase, .idle)
        XCTAssertEqual(core.lastDisconnect, .manualExit)
        XCTAssertEqual(core.lastDisconnect?.offersReconnect, false)
        XCTAssertEqual(core.savedHosts.count, 1)
    }

    func testUnexpectedDropOffersReconnectWithProgress() async {
        let transport = FakeTransport()
        transport.events = [.streaming, .disconnected(.streamDropped)]
        let core = StreamingCore(transport: transport, defaults: makeDefaults())
        core.addHost(address: "192.168.1.10")
        core.startPairing()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.phase, .disconnected(.streamDropped))
        XCTAssertEqual(core.lastDisconnect?.offersReconnect, true)
        transport.events = []
        core.reconnect()
        XCTAssertEqual(core.reconnectState.attempt, 1)
        XCTAssertTrue(core.reconnectState.isReconnecting)
        XCTAssertNotEqual(core.phase, .inLibrary)
    }

    func testTVBuildStateSeparatesSigningAndFailure() {
        XCTAssertEqual(TVBuildState.installing.step, .installing)
        XCTAssertEqual(TVBuildState.failed(step: .signing, reason: "no team").failureReason, "no team")
        XCTAssertTrue(TVBuildState.failed(step: .installing, reason: "x").offersRetry)
        XCTAssertNil(TVBuildState.unknown.step)
        XCTAssertEqual(TVSigningState.unknown.rawValue, "unknown")
    }

    func testHostValidationMatchesPage() {
        XCTAssertTrue(StreamingCore.isValidHost("192.168.1.10"))
        XCTAssertTrue(StreamingCore.isValidHost("mac.local"))
        XCTAssertFalse(StreamingCore.isValidHost(""))
        XCTAssertFalse(StreamingCore.isValidHost("two words"))
    }

    func testHTTPRequestSeamMatchesHttpManagerPaths() {
        let client = MoonlightHTTPClient(hostAddress: "192.168.1.10", uniqueId: "uid1")
        XCTAssertEqual(client.httpServerInfoRequest()?.url?.absoluteString,
                       "http://192.168.1.10:47989/serverinfo")
        XCTAssertEqual(client.serverInfoRequest()?.url?.absoluteString,
                       "https://192.168.1.10:47984/serverinfo?uniqueid=uid1")
        XCTAssertEqual(client.appListRequest()?.url?.path, "/applist")
        XCTAssertEqual(client.quitRequest()?.url?.path, "/cancel")
        var launchConfig = StreamingConfiguration(platform: .iPhone)
        launchConfig.remoteControllersBitmap = 1
        let launch = client.launchRequest(verb: "launch", appId: "7",
                                          configuration: launchConfig,
                                          riKeyHex: "ab", riKeyId: 3)
        XCTAssertTrue(launch?.url?.absoluteString.contains("mode=1920x1080x60") == true)
        // moonlight-ios launch gamepad pre-allocation parameters.
        XCTAssertTrue(launch?.url?.absoluteString.contains("remoteControllersBitmap=1") == true)
        XCTAssertTrue(launch?.url?.absoluteString.contains("gcmap=1") == true)
        XCTAssertTrue(launch?.url?.absoluteString.contains("gcpersist=1") == true)
        let resume = client.launchRequest(verb: "resume", appId: "7",
                                          configuration: launchConfig,
                                          riKeyHex: "ab", riKeyId: 3)
        XCTAssertTrue(resume?.url?.absoluteString.contains("remoteControllersBitmap=1") == true)
        XCTAssertNil(client.launchRequest(verb: "bogus", appId: "7",
                                          configuration: StreamingConfiguration(platform: .iPhone),
                                          riKeyHex: "ab", riKeyId: 3))
    }

    func testServerInfoAndAppListXMLParsing() {
        let infoXML = """
        <root status_code="200"><hostname>Mac</hostname><appversion>7.1.431.0</appversion><state>SUNSHINE_SERVER_FREE</state><uniqueid>abc</uniqueid>        <HttpsPort>47984</HttpsPort><PairStatus>1</PairStatus>        <ServerCodecModeSupport>257</ServerCodecModeSupport></root>
        """
        let info = MoonlightXML.parseServerInfo(Data(infoXML.utf8))
        XCTAssertEqual(info?.hostName, "Mac")
        XCTAssertEqual(info?.isPaired, true)
        XCTAssertEqual(info?.supportsHEVC, true)
        XCTAssertEqual(info?.appVersion, "7.1.431.0")
        XCTAssertEqual(info?.state, "SUNSHINE_SERVER_FREE")
        let appsXML = """
        <root><App><AppTitle>Desktop</AppTitle><ID>1</ID></App>        <App><AppTitle>NX2Apple</AppTitle><ID>2</ID></App></root>
        """
        XCTAssertEqual(MoonlightXML.parseAppList(Data(appsXML.utf8)).map(\.title),
                       ["Desktop", "NX2Apple"])
    }

    func testRemoveHostsDeletesOffsetsAndClearsSelection() {
        let defaults = makeDefaults()
        let core = StreamingCore(transport: UnavailableMoonlightTransport(), defaults: defaults)
        core.addHost(address: "192.168.1.10")
        core.addHost(address: "mac.local")
        core.addHost(address: "192.168.1.20")
        core.select(address: "mac.local")
        core.removeHosts(at: IndexSet([0, 1]))
        XCTAssertEqual(core.savedHosts.map(\.address), ["192.168.1.20"])
        XCTAssertEqual(defaults.stringArray(forKey: "streaming.hosts"), ["192.168.1.20"])
        XCTAssertNil(core.selectedAddress)
        XCTAssertEqual(core.phase, .idle)
    }

    func testLimelightTransportLinkedInAndHonestAboutPairing() {
        let transport = LimelightTransport(uniqueId: "uid1",
                                           store: InMemoryPairingCredentialStore())
        XCTAssertTrue(transport.isAvailable)   // Moonlight is in the build; pairing runs the real exchange on iOS/tvOS
        XCTAssertEqual(transport.unavailableFailure, .pairingUnavailable)
        XCTAssertEqual(transport.uniqueId, "uid1")
        XCTAssertEqual(StreamingFailure.pairingUnavailable.localizationKey,
                       "ios.ui.streamingFailedPairingUnavailable")
    }
}
