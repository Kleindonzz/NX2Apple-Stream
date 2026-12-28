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
            "/Applications/Sunshine.app",
            "/Users/test/Applications/Sunshine.app",
        ])
        XCTAssertEqual(SystemSunshineHost(bundleResources: nil, home: "/Users/test").candidates.count, 2)
    }

    func testAppsJSONListsEachGameWithItsCommand() throws {
        let data = SunshineApps.json(games: [.init(name: "Example", command: "open /Games/Example.app")])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let apps = try XCTUnwrap(root["apps"] as? [[String: Any]])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps[0]["name"] as? String, "Example")
        XCTAssertEqual(apps[0]["cmd"] as? String, "open /Games/Example.app")
    }
}
