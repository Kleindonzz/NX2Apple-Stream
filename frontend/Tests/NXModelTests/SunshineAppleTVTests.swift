import XCTest
@testable import NXModel

/// Apple TV list from devicectl JSON: tvOS only, device names intact.
final class SunshineAppleTVTests: XCTestCase {
    func testParseAppleTVsFiltersPlatformAndKeepsNames() {
        let json = """
        {"result": {"devices": [
          {"identifier": "TV-1", "hardwareProperties": {"udid": "TV-1", "platform": "tvOS"},
           "deviceProperties": {"name": "客厅 Apple TV"}},
          {"identifier": "PH-1", "hardwareProperties": {"udid": "PH-1", "platform": "iOS"},
           "deviceProperties": {"name": "iPhone"}},
          {"identifier": "TV-2", "hardwareProperties": {"udid": "TV-2", "platform": "tvOS"},
           "deviceProperties": {"name": ""}}
        ]}}
        """
        let tvs = SunshineStore.parseAppleTVs(Data(json.utf8))
        XCTAssertEqual(tvs.map(\.id), ["TV-1", "TV-2"])
        XCTAssertEqual(tvs.first?.name, "客厅 Apple TV")
        XCTAssertEqual(tvs.last?.name, "Apple TV")
        XCTAssertTrue(SunshineStore.parseAppleTVs(Data()).isEmpty)
    }

    /// Only the identifier-registered-elsewhere failure may retry under
    /// the team-variant bundle id; a compile error must not.
    func testBundleIDConflictClassification() {
        XCTAssertTrue(SunshineStore.isBundleIDConflict(
            "error: Failed Registering Bundle Identifier: The app identifier \"org.nxnative.shell.tv\" is not available."))
        XCTAssertTrue(SunshineStore.isBundleIDConflict(
            "error: Provisioning profile \"iOS Team Provisioning Profile\" doesn't include the currently selected device. App ID mismatch"))
        XCTAssertFalse(SunshineStore.isBundleIDConflict(
            "StreamingView.swift:10:5: error: cannot find 'foo' in scope"))
        XCTAssertFalse(SunshineStore.isBundleIDConflict(
            "error: Signing for \"DmShellTV\" requires a development team."))
        XCTAssertFalse(SunshineStore.isBundleIDConflict("** BUILD SUCCEEDED **"))
    }

    func testErrorTailPicksLastErrorLines() {
        let output = "note: building\nerror: first\nwarning: x\nerror: second\n"
        XCTAssertEqual(SunshineStore.errorTail(output), "error: first\nerror: second")
        XCTAssertEqual(SunshineStore.errorTail("no errors here"), "no errors here")
    }
}
