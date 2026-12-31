import Foundation

/// In-memory runtime log for the streaming page: every discovery, pairing and
/// connection stage with a timestamp, so a failed pairing can be read on the
/// phone itself instead of guessing from the error label. PINs, certificates
/// and credentials are never recorded. Capped ring buffer, thread-safe
/// (transport callbacks arrive off the main actor).
public enum StreamingLog {
    /// Lock-guarded storage. `@unchecked Sendable` is sound here: every
    /// access to `lines` happens under `lock`, so the shared mutable state
    /// the compiler flagged (`static var lines`) is never touched unsafely.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var lines: [String] = []
    }

    private static let storage = Storage()
    private static let capacity = 300

    public static func record(_ message: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "[\(stamp)] \(message)"
        storage.lock.withLock {
            storage.lines.append(line)
            if storage.lines.count > capacity {
                storage.lines.removeFirst(storage.lines.count - capacity)
            }
        }
        NSLog("[NX2Apple streaming] %@", message)
    }

    public static func snapshot() -> String {
        storage.lock.withLock { storage.lines.joined(separator: "\n") }
    }

    public static func clear() {
        storage.lock.withLock { storage.lines.removeAll() }
    }
}
