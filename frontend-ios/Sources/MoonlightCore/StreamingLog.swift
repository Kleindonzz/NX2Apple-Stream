import Foundation

/// In-memory runtime log for the streaming page: every discovery, pairing and
/// connection stage with a timestamp, so a failed pairing can be read on the
/// phone itself instead of guessing from the error label. PINs, certificates
/// and credentials are never recorded. Capped ring buffer, thread-safe
/// (transport callbacks arrive off the main actor).
public enum StreamingLog {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let capacity = 300

    public static func record(_ message: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "[\(stamp)] \(message)"
        lock.withLock {
            lines.append(line)
            if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
        }
        NSLog("[NX2Apple streaming] %@", message)
    }

    public static func snapshot() -> String {
        lock.withLock { lines.joined(separator: "\n") }
    }

    public static func clear() {
        lock.withLock { lines.removeAll() }
    }
}
