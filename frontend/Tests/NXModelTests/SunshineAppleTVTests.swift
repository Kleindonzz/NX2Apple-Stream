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
}
