import Foundation
import Darwin

// LAN streaming host management (NXStream): the launcher does not stream by itself. It starts and stops Sunshine
// (https://github.com/LizardByte/Sunshine) as a separate app, so the streaming core stays Sunshine's and the
// Moonlight-protocol client on the phone/TV (NXStream) pairs with it. Releases bundle Sunshine.app in the
// launcher's Resources (frontend/tools/bundle_sunshine.sh, pinned and checksummed, GPL-3.0 license alongside),
// and a bundled copy wins over the user's own install in Applications. Pairing happens in Settings: the
// launcher posts the client's PIN to Sunshine's local API, with credentials it manages itself for the bundled
// copy (SunshineCredentials) or the user's own web account for an external install. Desktop streaming works
// with Sunshine's own default app list; a per-game list (`SunshineApps`) is prepared here but not wired up yet.

/// Where Sunshine stands, as the Settings card shows it.
package enum SunshineState: Equatable, Sendable {
    case missing            // no Sunshine.app in any candidate place
    case stopped(path: String)
    case running(path: String)

    package var path: String? {
        switch self {
        case .missing: return nil
        case .stopped(let path), .running(let path): return path
        }
    }
    package var isRunning: Bool { if case .running = self { return true }; return false }
}

/// The Sunshine operations the store needs. A test passes in a fake.
package protocol SunshineHosting: Sendable {
    /// The Sunshine.app that would be started, or nil when none is installed.
    func locate() -> String?
    /// Whether a Sunshine process is alive right now.
    func isRunning() -> Bool
    /// Starts Sunshine.app through LaunchServices, so macOS attributes its screen-recording and
    /// local-network permissions to Sunshine itself. Throws when the launch is refused.
    func start(path: String) throws
    /// Ends every Sunshine process. No process is not an error.
    func stop()
    /// This Mac's LAN IPv4 address, for adding the host by hand in the client. Nil when offline.
    func lanAddress() -> String?
    /// Whether this Sunshine.app is the one bundled in the launcher's Resources. Only then may the
    /// launcher set its web credentials itself; an external install keeps the user's own account.
    func isBundled(path: String) -> Bool
    /// Sets Sunshine's web username and password (`sunshine --creds`). Sunshine must not be running:
    /// it reads its credentials at start. False when the command fails.
    func setCredentials(path: String, username: String, password: String) -> Bool
}

package struct SystemSunshineHost: SunshineHosting {
    /// `Contents/Resources` of the launcher bundle, where releases put the bundled Sunshine.app.
    /// The binary is not committed to the repository; bundle_sunshine.sh fetches it at build time.
    let bundleResources: String?
    let home: String

    package init(bundleResources: String? = Bundle.main.resourcePath, home: String = NSHomeDirectory()) {
        self.bundleResources = bundleResources
        self.home = home
    }

    /// In order: a bundled copy wins, then the system and the user's Applications folder.
    package var candidates: [String] {
        var paths: [String] = []
        if let bundleResources { paths.append(bundleResources + "/Sunshine.app") }
        paths.append("/Applications/Sunshine.app")
        paths.append(home + "/Applications/Sunshine.app")
        return paths
    }

    package func locate() -> String? {
        candidates.first { FileManager.default.fileExists(atPath: $0 + "/Contents/MacOS/Sunshine") }
    }

    package func isRunning() -> Bool {
        run("/usr/bin/pgrep", ["-x", "Sunshine"]) == 0
    }

    package func start(path: String) throws {
        let status = run("/usr/bin/open", ["-a", path])
        guard status == 0 else { throw SunshineFailure.launchRefused(status) }
    }

    package func stop() {
        _ = run("/usr/bin/pkill", ["-x", "Sunshine"])   // 1 means none was running: the wanted end state
    }

    package func lanAddress() -> String? {
        Self.pickLANAddress(from: Self.ipv4Interfaces())
    }

    package func isBundled(path: String) -> Bool {
        guard let bundleResources else { return false }
        return path.hasPrefix(bundleResources + "/")
    }

    package func setCredentials(path: String, username: String, password: String) -> Bool {
        run(path + "/Contents/MacOS/Sunshine", ["--creds", username, password]) == 0
    }

    private func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Every up IPv4 interface as (name, address), loopback included; the picker decides.
    static func ipv4Interfaces() -> [(name: String, address: String)] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [(String, String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            result.append((String(cString: entry.pointee.ifa_name), String(cString: host)))
        }
        return result
    }

    /// The address a TV on the same network can reach: a private IPv4 on a physical interface (en*),
    /// never loopback or link-local. Pure, so a test feeds it a list.
    package static func pickLANAddress(from interfaces: [(name: String, address: String)]) -> String? {
        func isPrivate(_ address: String) -> Bool {
            let parts = address.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { return false }
            switch parts[0] {
            case 10, 192: return parts[0] == 10 || parts[1] == 168
            case 172: return (16...31).contains(parts[1])
            default: return false
            }
        }
        let usable = interfaces.filter { isPrivate($0.address) }
        return (usable.first { $0.name.hasPrefix("en") } ?? usable.first)?.address
    }
}

/// Posted (distributed) by the Sunshine app command when a client starts the "NX2Apple" app, so the
/// launcher comes to the front on its library page, full screen: the stream shows the game library.
package enum StreamingPresent {
    package static let distributedName = "com.nx2apple.streaming.present"
    package static let notification = Notification.Name(distributedName)
}

/// How the library presents while streaming. Auto uses the TV layout when a client opens the
/// launcher (the client type is not visible to the host yet); the setting can force either layout
/// or turn the overlay off.
package enum StreamDisplayMode: String, CaseIterable, Sendable {
    case auto, tv, ios, off
}

package enum SunshineFailure: Error, Equatable {
    case launchRefused(Int32)
}

/// Sunshine's app list (`apps.json` in its config folder), reserved for the per-game list: one entry per
/// built game, started by the command the launcher would run itself. Not written anywhere yet; Desktop
/// streaming uses Sunshine's default list. Pure formatting, tested as text.
package enum SunshineApps {
    package struct Game: Equatable, Sendable {
        package let name: String
        package let command: String
        package init(name: String, command: String) { self.name = name; self.command = command }
    }

    package static func json(games: [Game]) -> Data {
        let apps: [[String: Any]] = games.map {
            ["name": $0.name, "cmd": $0.command, "exclude-global-prep-cmd": "false", "elevated": "false"]
        }
        let root: [String: Any] = ["env": [String: String](), "apps": apps]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
