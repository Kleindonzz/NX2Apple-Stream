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
}
