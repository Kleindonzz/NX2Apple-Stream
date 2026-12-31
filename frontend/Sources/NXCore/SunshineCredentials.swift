import Foundation
import Security

/// The Sunshine web credentials the launcher pairs with, kept in the Keychain (service
/// "com.nx2apple.sunshine"). Two kinds: managed credentials the launcher generated itself for the
/// bundled Sunshine (it set them with `sunshine --creds`, so pairing needs no web page and no
/// typing), and the user's own Sunshine web account for an external install, typed once in
/// Settings and remembered here. The managed flag says which kind is stored, so the launcher
/// never overwrites a web account the user set themselves on an external install.
package struct SunshineCredentials: Equatable, Sendable {
    package let username: String
    package let password: String
    /// True when the launcher generated these for the bundled Sunshine.
    package let managed: Bool
    package init(username: String, password: String, managed: Bool) {
        self.username = username
        self.password = password
        self.managed = managed
    }

    /// The default web account (user's rule): username and password are both
    /// "sunshine". The bundled copy is set to this with `sunshine --creds`
    /// before every start, and the external-install fields are prefilled
    /// with it, so pairing never waits on a generated password nobody knows.
    package static let defaultUsername = "sunshine"
    package static let defaultPassword = "sunshine"
    package static var defaultManaged: SunshineCredentials {
        SunshineCredentials(username: defaultUsername, password: defaultPassword, managed: true)
    }
}

package protocol SunshineCredentialStoring: Sendable {
    /// The stored credentials of one kind: managed (bundled Sunshine) or the user's own
    /// (external install). The kinds live in separate slots, so saving one never evicts the
    /// other and pairing with an external install cannot lose the managed password.
    func load(managed: Bool) -> SunshineCredentials?
    func save(_ credentials: SunshineCredentials)
}

package struct KeychainSunshineCredentials: SunshineCredentialStoring {
    package static let service = "com.nx2apple.sunshine"
    package init() {}

    package func load(managed: Bool) -> SunshineCredentials? {
        let prefix = managed ? "managed" : "external"
        if let username = read(account: "\(prefix).username"),
           let password = read(account: "\(prefix).password"),
           !username.isEmpty, !password.isEmpty {
            return SunshineCredentials(username: username, password: password, managed: managed)
        }
        // Migration: earlier builds kept one slot (username/password/managed). It is read for
        // the kind it says it is, and the next save writes the split slot.
        guard let username = read(account: "username"), let password = read(account: "password"),
              !username.isEmpty, !password.isEmpty,
              (read(account: "managed") == "1") == managed else { return nil }
        return SunshineCredentials(username: username, password: password, managed: managed)
    }

    package func save(_ credentials: SunshineCredentials) {
        let prefix = credentials.managed ? "managed" : "external"
        write(account: "\(prefix).username", value: credentials.username)
        write(account: "\(prefix).password", value: credentials.password)
    }

    private func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func write(account: String, value: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemUpdate(match as CFDictionary, attributes as CFDictionary) == errSecSuccess { return }
        var add = match
        add.merge(attributes) { _, new in new }
        if SecItemAdd(add as CFDictionary, nil) == errSecDuplicateItem {
            // An item this build cannot update (its ACL names an older signature, as ad-hoc
            // signed builds change signature every build) would otherwise keep the stale value
            // forever: replace it instead of silently keeping the old password.
            SecItemDelete(match as CFDictionary)
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// A fresh managed password: 24 characters from a shell- and JSON-safe alphabet, drawn from the
/// system random source. It is only ever typed by the launcher itself (Keychain to API header).
package func sunshineManagedPassword() -> String {
    let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
    var generator = SystemRandomNumberGenerator()
    return String((0..<24).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] })
}
