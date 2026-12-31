import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Full runtime log for iOS/tvOS, from process start to exit: every
/// discovery, pairing, connection, controller and lifecycle event with a
/// timestamp, persisted to `Library/Caches/NX2Apple/runtime.log` (the
/// writable area on tvOS too) so a failure can be read whole after the app
/// closes instead of vanishing with the in-memory buffer. stdout/stderr
/// (NSLog, print, C fprintf) are tee'd into the same file while still
/// reaching their original destination (on iOS that is Documents/
/// shell-log.txt, which keeps working unchanged). Uncaught exceptions and
/// fatal signals leave a last line. PINs, certificates and credentials are
/// never recorded. The file rotates at 8 MB to `runtime.log.1`; the
/// in-memory ring (2000 lines) backs the streaming page's log view, and
/// clearing that view never erases the file (`clearAll` does, on request).
public enum StreamingLog {
    /// Lock-guarded storage. `@unchecked Sendable` is sound here: every
    /// access happens under `lock`.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var lines: [String] = []
        var installed = false
        var handle: FileHandle?
        var fileURL: URL?
        var bytesWritten: UInt64 = 0
        var observers: [NSObjectProtocol] = []
    }

    private static let storage = Storage()
    private static let capacity = 2000
    private static let maxFileBytes: UInt64 = 8 * 1024 * 1024

    /// Where the full log lives, for the UI to show/send.
    public static var filePath: String? {
        install()
        return storage.lock.withLock { storage.fileURL?.path }
    }

    /// Idempotent: opens the file, writes the session header, hooks
    /// lifecycle/exception/signal/stdout+stderr capture. Called from the
    /// streaming core and the tvOS app entry; first `record` also installs,
    /// so nothing recorded is ever memory-only.
    public static func install() {
        let first: Bool = storage.lock.withLock {
            if storage.installed { return false }
            storage.installed = true
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                openFileLocked()
            }
            return true
        }
        guard first else { return }
        // Tests construct cores/stores directly: no tee, no file writes.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        let info = Bundle.main.infoDictionary ?? [:]
        record("session start: \(info["CFBundleIdentifier"] as? String ?? "?") "
            + "\(info["CFBundleShortVersionString"] as? String ?? "?") "
            + "(\(info["CFBundleVersion"] as? String ?? "?")) "
            + "os=\(ProcessInfo.processInfo.operatingSystemVersionString) "
            + "pid=\(ProcessInfo.processInfo.processIdentifier) "
            + "log=\(storage.lock.withLock { storage.fileURL?.path ?? "unavailable" })")
        installLifecycleObservers()
        installExceptionHandler()
        installSignalHandlers()
        teeStandardStreams()
    }

    public static func record(_ message: String) {
        install()
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        append("[\(stamp)] \(message)\n")
    }

    public static func snapshot() -> String {
        storage.lock.withLock { storage.lines.joined(separator: "\n") }
    }

    /// Tail of the persisted file (this session and whatever preceded it in
    /// the same file), for sending the whole story after a relaunch.
    public static func fileTail(maxBytes: Int = 512 * 1024) -> String {
        install()
        guard let url = storage.lock.withLock({ storage.fileURL }),
              let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        var data = (try? handle.readToEnd()) ?? Data()
        if start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            // The cut lands mid-line (and possibly mid-character): drop the
            // partial first line instead of showing a garbled fragment.
            data = data[data.index(after: newline)...]
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Clears only the in-memory view; the file keeps everything.
    public static func clear() {
        storage.lock.withLock { storage.lines.removeAll() }
    }

    /// Erases the in-memory copy and truncates the log file, for capturing
    /// a fresh reproduction from an empty log. The rotated `runtime.log.1`
    /// is left alone. Callers confirm with the user first.
    public static func clearAll() {
        install()
        storage.lock.withLock {
            storage.lines.removeAll()
            if let handle = storage.handle {
                try? handle.truncate(atOffset: 0)
                try? handle.seek(toOffset: 0)
            }
            storage.bytesWritten = 0
        }
    }

    // MARK: - File

    private static func append(_ text: String) {
        storage.lock.withLock {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                storage.lines.append(String(line))
            }
            if storage.lines.count > capacity {
                storage.lines.removeFirst(storage.lines.count - capacity)
            }
            writeLocked(Data(text.utf8))
        }
    }

    private static func openFileLocked() {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let dir = caches.appendingPathComponent("NX2Apple", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("runtime.log")
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        storage.fileURL = url
        storage.handle = try? FileHandle(forWritingTo: url)
        storage.bytesWritten = (try? storage.handle?.seekToEnd()) ?? 0
        if storage.bytesWritten > maxFileBytes { rotateLocked() }
    }

    private static func writeLocked(_ data: Data) {
        guard let handle = storage.handle else { return }
        try? handle.write(contentsOf: data)
        storage.bytesWritten += UInt64(data.count)
        if storage.bytesWritten > maxFileBytes { rotateLocked() }
    }

    private static func rotateLocked() {
        guard let url = storage.fileURL else { return }
        try? storage.handle?.close()
        let rotated = url.appendingPathExtension("1")
        let fm = FileManager.default
        try? fm.removeItem(at: rotated)
        try? fm.moveItem(at: url, to: rotated)
        fm.createFile(atPath: url.path, contents: nil)
        storage.handle = try? FileHandle(forWritingTo: url)
        storage.bytesWritten = 0
    }

    // MARK: - Lifecycle, exceptions, signals

    private static func installLifecycleObservers() {
        // Notification names as strings: MoonlightCore stays UIKit-free and
        // the same names fire on iOS and tvOS.
        let events: [(String, String)] = [
            ("UIApplicationDidFinishLaunchingNotification", "did finish launching"),
            ("UIApplicationDidBecomeActiveNotification", "did become active"),
            ("UIApplicationWillResignActiveNotification", "will resign active"),
            ("UIApplicationDidEnterBackgroundNotification", "did enter background"),
            ("UIApplicationWillEnterForegroundNotification", "will enter foreground"),
            ("UIApplicationWillTerminateNotification", "will terminate"),
            ("UIApplicationDidReceiveMemoryWarningNotification", "memory warning"),
        ]
        for (name, label) in events {
            let observer = NotificationCenter.default.addObserver(
                forName: Notification.Name(name), object: nil, queue: nil) { _ in
                record("lifecycle: \(label)")
            }
            storage.lock.withLock { storage.observers.append(observer) }
        }
    }

    /// The handler that was installed before ours. Kept in a static, not
    /// captured: the uncaught-exception handler is a C function pointer,
    /// and a closure capturing context cannot form one (that error only
    /// surfaces at codegen, -parse/-typecheck pass).
    nonisolated(unsafe) private static var previousExceptionHandler: NSUncaughtExceptionHandler?

    private static func installExceptionHandler() {
        previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            StreamingLog.record("uncaught exception: \(exception.name.rawValue) "
                + "\(exception.reason ?? "")\n"
                + exception.callStackSymbols.joined(separator: "\n"))
            StreamingLog.previousExceptionHandler?(exception)
        }
    }

    /// Async-signal-safe last line: pre-opened fd, plain write(2), then the
    /// default handler runs so the crash still crashes (and reports).
    private static func installSignalHandlers() {
        #if canImport(Darwin)
        let fd = storage.lock.withLock { storage.handle?.fileDescriptor ?? -1 }
        guard fd >= 0 else { return }
        SignalSink.fd = fd
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE] {
            signal(sig) { received in
                let message = "fatal signal \(received)\n"
                message.withCString { _ = write(SignalSink.fd, $0, strlen($0)) }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
        #endif
    }

    private enum SignalSink {
        nonisolated(unsafe) static var fd: Int32 = -1
    }

    // MARK: - stdout/stderr tee

    /// Duplicates the original stdout/stderr, points both at a pipe, and a
    /// reader forwards every byte to the original destination and the log
    /// file. Later freopen (iOS game log.txt) replaces fd 2 and bypasses
    /// the tee on purpose: game output keeps its own file.
    private static func teeStandardStreams() {
        #if canImport(Darwin)
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return }
        let readEnd = fds[0], writeEnd = fds[1]
        let origOut = dup(STDOUT_FILENO)
        let origErr = dup(STDERR_FILENO)
        guard origOut >= 0, origErr >= 0 else { close(readEnd); close(writeEnd); return }
        dup2(writeEnd, STDOUT_FILENO)
        dup2(writeEnd, STDERR_FILENO)
        close(writeEnd)
        setvbuf(stdout, nil, _IOLBF, 0)
        setvbuf(stderr, nil, _IOLBF, 0)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = read(readEnd, &buffer, buffer.count)
                if count <= 0 { break }
                let data = Data(buffer[0..<count])
                _ = data.withUnsafeBytes { write(origErr, $0.baseAddress, count) }
                storage.lock.withLock { writeLocked(data) }
            }
        }
        #endif
    }
}
