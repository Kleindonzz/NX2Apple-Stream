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

    func testFailureCarriesReason() async {
        let transport = FakeTransport()
        transport.events = [.failed(.pairingRejected)]
        let core = StreamingCore(transport: transport, defaults: makeDefaults())
        core.addHost(address: "mac.local")
        core.startPairing()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.phase, .failed(.pairingRejected))
    }

    func testHostValidationMatchesPage() {
        XCTAssertTrue(StreamingCore.isValidHost("192.168.1.10"))
        XCTAssertTrue(StreamingCore.isValidHost("mac.local"))
        XCTAssertFalse(StreamingCore.isValidHost(""))
        XCTAssertFalse(StreamingCore.isValidHost("two words"))
    }
}
