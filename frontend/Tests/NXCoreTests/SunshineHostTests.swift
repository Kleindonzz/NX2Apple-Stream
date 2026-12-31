import XCTest
@testable import NXCore

/// The pure parts of the Sunshine host: which address the card shows, where Sunshine.app is looked for,
/// and the reserved per-game app list. Starting and stopping the real app is not tested here.
final class SunshineHostTests: XCTestCase {
    func testPickLANAddressPrefersAPrivateAddressOnAPhysicalInterface() {
        let interfaces: [(name: String, address: String)] = [
            ("lo0", "127.0.0.1"),
            ("utun3", "10.8.0.2"),
            ("en0", "192.168.1.20"),
            ("en1", "169.254.4.5"),
        ]
        XCTAssertEqual(SystemSunshineHost.pickLANAddress(from: interfaces), "192.168.1.20")
    }

    func testPickLANAddressFallsBackAndRefusesPublicOrLinkLocal() {
        XCTAssertEqual(SystemSunshineHost.pickLANAddress(from: [("utun3", "172.20.1.2")]), "172.20.1.2")
        XCTAssertNil(SystemSunshineHost.pickLANAddress(from: [("en0", "203.0.113.7"), ("en1", "169.254.4.5")]))
        XCTAssertNil(SystemSunshineHost.pickLANAddress(from: []))
    }

    func testCandidatesPutABundledCopyFirst() {
        let host = SystemSunshineHost(bundleResources: "/App.app/Contents/Resources", home: "/Users/test")
        XCTAssertEqual(host.candidates, [
            "/App.app/Contents/Resources/Sunshine.app",
            "/Users/test/Library/Application Support/NX2Apple/Sunshine.app",
            "/Applications/Sunshine.app",
            "/Users/test/Applications/Sunshine.app",
        ])
        XCTAssertEqual(SystemSunshineHost(bundleResources: nil, home: "/Users/test").candidates.count, 3)
    }

    func testParseRunningPathTellsBundledFromExternal() {
        let bundled = "123 /Applications/NX2Apple.app/Contents/Resources/Sunshine.app/Contents/MacOS/Sunshine"
        XCTAssertEqual(SystemSunshineHost.parseRunningPath(from: bundled),
                       "/Applications/NX2Apple.app/Contents/Resources/Sunshine.app")
        let external = "456 /Applications/Sunshine.app/Contents/MacOS/Sunshine --some-flag"
        XCTAssertEqual(SystemSunshineHost.parseRunningPath(from: external), "/Applications/Sunshine.app")
        XCTAssertNil(SystemSunshineHost.parseRunningPath(from: ""))
    }

    func testRegistrationAddsWithIndexMinusOneAndUpdatesStaleCommand() {
        let desktop: [String: Any] = ["name": "Desktop", "cmd": ""]
        let added = SunshineApps.registration(existing: [desktop], launcherPath: "/Applications/NX2Apple.app")
        XCTAssertEqual(added?["index"] as? Int, -1)
        XCTAssertEqual(added?["name"] as? String, "NX2Apple")

        let stale: [String: Any] = ["name": "NX2Apple", "cmd": "/usr/bin/open -a \"/Old/NX2Apple.app\""]
        let updated = SunshineApps.registration(existing: [desktop, stale],
                                                launcherPath: "/Applications/NX2Apple.app")
        XCTAssertEqual(updated?["index"] as? Int, 1)
        XCTAssertTrue((updated?["cmd"] as? String ?? "").contains("/Applications/NX2Apple.app"))

        let current: [String: Any] = [
            "name": "NX2Apple",
            "cmd": SunshineApps.launcherCommand(launcherPath: "/Applications/NX2Apple.app"),
        ]
        XCTAssertNil(SunshineApps.registration(existing: [current],
                                               launcherPath: "/Applications/NX2Apple.app"))
    }

    func testBundledCopyInAnotherLauncherCopyCountsAsBundled() {
        let host = SystemSunshineHost(bundleResources: "/Applications/NX2Apple DEV.app/Contents/Resources",
                                      home: "/Users/test")
        XCTAssertTrue(host.isBundled(path: "/Applications/NX2Apple DEV.app/Contents/Resources/Sunshine.app"))
        XCTAssertTrue(host.isBundled(path: "/Applications/NX2Apple22.app/Contents/Resources/Sunshine.app"))
        XCTAssertFalse(host.isBundled(path: "/Applications/Sunshine.app"))
    }

    func testTranslocatedSunshineCountsAsBundled() {
        // Device screenshot: the running copy's path was /private/var/...,
        // App Translocation of the quarantined copy, and judging it external
        // made pairing use empty web credentials.
        let host = SystemSunshineHost(bundleResources: nil, home: "/Users/test")
        XCTAssertTrue(host.isBundled(
            path: "/private/var/folders/ab/T/AppTranslocation/1234/d/Sunshine.app"))
        XCTAssertFalse(host.isBundled(path: "/Applications/Sunshine.app"))
    }

    func testDefaultCredentialsAreSunshineSunshine() {
        XCTAssertEqual(SunshineCredentials.defaultManaged.username, "sunshine")
        XCTAssertEqual(SunshineCredentials.defaultManaged.password, "sunshine")
        XCTAssertTrue(SunshineCredentials.defaultManaged.managed)
    }

    func testInstalledSunshineCopyCountsAsBundledAndExternalDoesNot() {
        let host = SystemSunshineHost(bundleResources: "/Applications/NX2Apple DEV.app/Contents/Resources",
                                      home: "/Users/test")
        XCTAssertEqual(host.installedSunshine,
                       "/Users/test/Library/Application Support/NX2Apple/Sunshine.app")
        XCTAssertTrue(host.isBundled(path: host.installedSunshine))
        // An external install is launched in place, never copied over the managed one.
        XCTAssertEqual(host.launchPath(for: "/Applications/Sunshine.app"), "/Applications/Sunshine.app")
        XCTAssertEqual(host.launchPath(for: host.installedSunshine), host.installedSunshine)
        XCTAssertFalse(SystemSunshineHost.copyIsCurrent(source: "/nope/Sunshine.app",
                                                       installed: host.installedSunshine))
    }

    func testLauncherCommandRepostsPresentNotification() {
        let command = SunshineApps.launcherCommand(launcherPath: "/Applications/NX2Apple DEV.app")
        XCTAssertEqual(command.components(separatedBy: "com.nx2apple.streaming.present").count - 1, 2)
        XCTAssertTrue(command.contains("/bin/sleep 1"))
    }

    func testPairedClientListParsesNamedCerts() {
        let json = Data("""
        {"named_certs":[{"name":"iPhone","uuid":"abc","enabled":true,"fingerprint":"AA:BB"}],
         "status":true}
        """.utf8)
        let clients = SunshinePairedClient.list(from: json)
        XCTAssertEqual(clients.count, 1)
        XCTAssertEqual(clients.first?.id, "abc")
        XCTAssertEqual(clients.first?.name, "iPhone")
        XCTAssertEqual(clients.first?.enabled, true)
        XCTAssertTrue(SunshinePairedClient.list(from: Data("{}".utf8)).isEmpty)
    }

    func testStaleDuplicatesKeepsNewestSameName() {
        let clients = [
            SunshinePairedClient(id: "1", name: "NXStream", enabled: true, fingerprint: ""),
            SunshinePairedClient(id: "2", name: "nxstream (2)", enabled: true, fingerprint: ""),
            SunshinePairedClient(id: "3", name: "NX2Apple-iPhone", enabled: true, fingerprint: ""),
        ]
        XCTAssertEqual(SunshinePairedClient.staleDuplicates(in: clients).map(\.id), ["1"])
        XCTAssertEqual(SunshinePendingPairing(id: "x", name: "", address: "::ffff:192.168.1.10").normalizedAddress,
                       "192.168.1.10")
    }

    func testAppsJSONListsEachGameWithItsCommand() throws {
        let data = SunshineApps.json(games: [.init(name: "Example", command: "open /Games/Example.app")])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let apps = try XCTUnwrap(root["apps"] as? [[String: Any]])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps[0]["name"] as? String, "Example")
        XCTAssertEqual(apps[0]["cmd"] as? String, "open /Games/Example.app")
    }

    func testPendingPairingSelectsNewestLauncherClientNotFirstStale() {
        let json = Data("""
        {"pairings":[
          {"id":"stale","name":"NXStream","address":"192.168.1.9"},
          {"id":"old","name":"NX2Apple-iPhone","address":"192.168.1.10"},
          {"id":"new","name":"NX2Apple-iPhone","address":"192.168.1.10"}]}
        """.utf8)
        let pending = SunshinePendingPairing.list(from: json)
        XCTAssertEqual(pending.count, 3)
        XCTAssertEqual(SunshinePendingPairing.select(from: pending)?.id, "new")
        // A single foreign client is unambiguous, several are not guessed at.
        XCTAssertEqual(SunshinePendingPairing.select(from: [pending[0]])?.id, "stale")
        XCTAssertNil(SunshinePendingPairing.select(from: [pending[0], pending[0]]))
        XCTAssertNil(SunshinePendingPairing.select(from: []))
    }

    func testTakeoverOnlyOnAuthRefusalWithCooldownAndNeverWhileStreaming() {
        // Device log 2026-12-31: the paired list went unreadable and stop
        // never worked. A transient unreachable API must not stop a healthy
        // host, a live session must not be killed to fix the list, and a
        // failed takeover retries after a minute instead of never.
        XCTAssertTrue(SunshineTakeover.shouldAttempt(authFailed: true, streaming: false,
                                                     secondsSinceLastAttempt: nil))
        XCTAssertFalse(SunshineTakeover.shouldAttempt(authFailed: false, streaming: false,
                                                      secondsSinceLastAttempt: nil))
        XCTAssertFalse(SunshineTakeover.shouldAttempt(authFailed: true, streaming: true,
                                                      secondsSinceLastAttempt: nil))
        XCTAssertFalse(SunshineTakeover.shouldAttempt(authFailed: true, streaming: false,
                                                      secondsSinceLastAttempt: 30))
        XCTAssertTrue(SunshineTakeover.shouldAttempt(authFailed: true, streaming: false,
                                                     secondsSinceLastAttempt: 61))
    }

    func testServerInfoBusyOrCurrentGameMeansStreaming() {
        // The real shape from the phone log: busy with the launched app current.
        let busy = SunshineServerInfo.parse(Data(
            "<root status_code=\"200\"><state>SUNSHINE_SERVER_BUSY</state><currentgame>1368390007</currentgame></root>".utf8))
        XCTAssertEqual(busy?.state, "SUNSHINE_SERVER_BUSY")
        XCTAssertEqual(busy?.currentGame, "1368390007")
        XCTAssertEqual(busy?.isStreaming, true)
        let free = SunshineServerInfo.parse(Data(
            "<root status_code=\"200\"><state>SUNSHINE_SERVER_FREE</state><currentgame>0</currentgame></root>".utf8))
        XCTAssertEqual(free?.isStreaming, false)
        // Either signal alone counts; garbage is not a session.
        XCTAssertTrue(SunshineServerInfo(state: "SUNSHINE_SERVER_BUSY", currentGame: "0").isStreaming)
        XCTAssertTrue(SunshineServerInfo(state: nil, currentGame: "42").isStreaming)
        XCTAssertFalse(SunshineServerInfo(state: "SUNSHINE_SERVER_FREE", currentGame: nil).isStreaming)
        XCTAssertNil(SunshineServerInfo.parse(Data("not xml".utf8)))
    }

    func testEstablishedClientFromLsof() {
        // BUSY alone is the resume residue after a disconnect; an established
        // RTSP connection to a LAN client is the live-stream signal.
        XCTAssertTrue(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "sunshine 123 user 10u IPv4 0x0 0t0 TCP 192.168.10.178:48010->192.168.10.50:51000 (ESTABLISHED)"))
        XCTAssertFalse(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "sunshine 123 user 10u IPv4 0x0 0t0 TCP *:48010 (LISTEN)"))
        XCTAssertFalse(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "sunshine 123 user 10u IPv4 0x0 0t0 TCP 127.0.0.1:48010->127.0.0.1:51000 (ESTABLISHED)"))
        XCTAssertFalse(SunshineServerInfo.hasEstablishedClient(lsofOutput: ""))
        // IPv6 LAN client counts; IPv6 loopback and an outbound connection
        // to a remote 48010 do not.
        XCTAssertTrue(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "sunshine 123 user 10u IPv6 0x0 0t0 TCP [fe80::1]:48010->[fe80::2]:51000 (ESTABLISHED)"))
        XCTAssertFalse(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "sunshine 123 user 10u IPv6 0x0 0t0 TCP [::1]:48010->[::1]:51000 (ESTABLISHED)"))
        XCTAssertFalse(SunshineServerInfo.hasEstablishedClient(lsofOutput:
            "moonlight 124 user 10u IPv4 0x0 0t0 TCP 192.168.10.178:51000->192.168.10.50:48010 (ESTABLISHED)"))
    }

    func testRepairedStatePinsServerIdAndFixesNamedDevices() throws {
        // Drifted id: pinned wins, stringified named_devices restored.
        let drifted = Data(#"{"root":{"uniqueid":"DRIFTED","named_devices":"[{\"name\":\"NX2Apple-iPhone\",\"uuid\":\"u1\",\"enabled\":\"true\"}]"}}"#.utf8)
        let (data, serverId) = SystemSunshineHost.repairedState(
            data: drifted, pinnedId: "PINNED-ID")
        XCTAssertEqual(serverId, "PINNED-ID")
        let object = try JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any]
        let root = object?["root"] as? [String: Any]
        XCTAssertEqual(root?["uniqueid"] as? String, "PINNED-ID")
        let devices = root?["named_devices"] as? [[String: Any]]
        XCTAssertEqual(devices?.first?["name"] as? String, "NX2Apple-iPhone")
        XCTAssertEqual(devices?.first?["enabled"] as? Bool, true)
        // Healthy state with matching pin: nothing to write.
        let healthy = Data(#"{"root":{"uniqueid":"PINNED-ID","named_devices":[]}}"#.utf8)
        XCTAssertNil(SystemSunshineHost.repairedState(
            data: healthy, pinnedId: "PINNED-ID").data)
        // No state, no pin: mint and report a fresh id.
        let fresh = SystemSunshineHost.repairedState(data: nil, pinnedId: nil)
        XCTAssertNotNil(fresh.data)
        XCTAssertFalse(fresh.serverId?.isEmpty ?? true)
        // Existing id, no pin yet: keep it (caller records the pin).
        let existing = Data(#"{"root":{"uniqueid":"KEEP-ME"}}"#.utf8)
        XCTAssertEqual(SystemSunshineHost.repairedState(
            data: existing, pinnedId: nil).serverId, "KEEP-ME")
    }

    func testConfWithPrepCommandsMergesAndPreserves() throws {
        let merged = try XCTUnwrap(SystemSunshineHost.confWithPrepCommands(
            "sunshine_name = NX2Apple\n", scriptPath: "/tmp/nx2apple-prep.sh"))
        XCTAssertTrue(merged.contains("sunshine_name = NX2Apple"))
        XCTAssertTrue(merged.contains("global_prep_cmd ="))
        XCTAssertTrue(merged.contains("nx2apple-prep.sh do"))
        // Re-merge replaces our entry instead of stacking duplicates,
        // and keeps a user prep command.
        let user = #"global_prep_cmd = [{"do":"echo hi","undo":"echo bye","elevated":false}]"# + "\n"
        let once = try XCTUnwrap(SystemSunshineHost.confWithPrepCommands(
            user, scriptPath: "/tmp/nx2apple-prep.sh"))
        let twice = try XCTUnwrap(SystemSunshineHost.confWithPrepCommands(
            once, scriptPath: "/tmp/nx2apple-prep.sh"))
        XCTAssertEqual(once, twice)
        XCTAssertTrue(twice.contains("echo hi"))
        XCTAssertEqual(twice.components(separatedBy: "nx2apple-prep.sh do").count, 2)
        // Unparseable existing value: leave the file alone.
        XCTAssertNil(SystemSunshineHost.confWithPrepCommands(
            "global_prep_cmd = not-json\n", scriptPath: "/tmp/nx2apple-prep.sh"))
    }

    func testOpenJoystickDriverStatusAndConf() {
        XCTAssertEqual(OpenJoystickDriver.status(
            installed: false, running: false, version: nil,
            diagnoseExit: nil, diagnoseOutput: ""), .notInstalled)
        XCTAssertEqual(OpenJoystickDriver.status(
            installed: true, running: false, version: "0.9.3",
            diagnoseExit: nil, diagnoseOutput: ""),
            .installedNotRunning(version: "0.9.3"))
        XCTAssertTrue(OpenJoystickDriver.status(
            installed: true, running: true, version: "0.9.3",
            diagnoseExit: 0, diagnoseOutput: "all checks passed").isUsable)
        if case .needsAttention = OpenJoystickDriver.status(
            installed: true, running: true, version: nil,
            diagnoseExit: 1, diagnoseOutput: "Input Monitoring denied") {
        } else { XCTFail("denied diagnose must need attention") }
        let on = OpenJoystickDriver.confWithOJD(
            "sunshine_name = NX2Apple\nojd_gamepads = disabled\n", enabled: true)
        XCTAssertTrue(on.contains("sunshine_name = NX2Apple"))
        XCTAssertTrue(on.contains("controller = enabled"))
        XCTAssertTrue(on.contains("ojd_gamepads = enabled"))
        XCTAssertTrue(on.contains("ojd_rumble = enabled"))
        XCTAssertEqual(on.components(separatedBy: "ojd_gamepads").count, 2)
        let off = OpenJoystickDriver.confWithOJD(on, enabled: false)
        XCTAssertTrue(off.contains("ojd_gamepads = disabled"))
        XCTAssertEqual(OpenJoystickDriver.commandPath { $0 == "/usr/local/bin/ojd" },
                       "/usr/local/bin/ojd")
        XCTAssertNil(OpenJoystickDriver.commandPath { _ in false })
    }
}
