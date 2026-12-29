import Foundation
import Testing
import MoonlightCore
@testable import ShellUI

/// The streaming failure copy reads through the shell catalog (`ShellStrings`), not the
/// Mac launcher's `L10n` table, which this package cannot see.
@Suite struct StreamingFailureTextTests {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(ShellStrings.bundle.path(forResource: language, ofType: "lproj"), "\(language).lproj")
        return try #require(Bundle(path: path))
    }

    @Test func aFailureReadsInTheShellLanguage() throws {
        let zh = try bundle("zh-Hans")
        #expect(StreamingFailure.pairingUnavailable.localizedMessage(bundle: zh) != StreamingFailure.pairingUnavailable.message)
        #expect(StreamingFailure.hostUnreachable.localizedMessage(bundle: zh) != StreamingFailure.hostUnreachable.message)
        let en = try bundle("en")
        #expect(StreamingFailure.streamDropped.localizedMessage(bundle: en) == StreamingFailure.streamDropped.message)
    }

    @Test func aReasonWithoutACatalogEntryStaysAsItIs() throws {
        let zh = try bundle("zh-Hans")
        #expect(StreamingFailure.other("Sunshine said no").localizedMessage(bundle: zh) == "Sunshine said no")
    }
}
