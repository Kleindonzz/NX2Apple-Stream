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
    /// The Sunshine.app the running process belongs to, when it can be told. A bundled copy and an
    /// external install share a bundle identifier, so "running" alone does not say which one it is.
    func runningPath() -> String?
    /// Starts Sunshine.app through LaunchServices, so macOS attributes its screen-recording and
    /// local-network permissions to Sunshine itself. Throws when the launch is refused.
    func start(path: String) throws
    /// The copy start() will actually launch for this path. Logged by
    /// the store: device logs showed the nested bundle path while the
    /// process ran translocated, so which copy launched (stable copy
    /// vs nested fallback, whose TCC identity is the ad-hoc launcher
    /// and whose screen-recording grant dies every rebuild, capturing
    /// black) was invisible.
    func launchPath(for path: String) -> String
    /// Ends every Sunshine process, escalating to SIGKILL when SIGTERM is
    /// ignored or its shutdown hangs. True when no Sunshine process remains
    /// (none running counts); false means it is still alive and callers must
    /// not write credentials or pretend it stopped.
    @discardableResult func stop() -> Bool
    /// This Mac's LAN IPv4 address, for adding the host by hand in the client. Nil when offline.
    func lanAddress() -> String?
    /// Whether this Sunshine.app is the one bundled in the launcher's Resources. Only then may the
    /// launcher set its web credentials itself; an external install keeps the user's own account.
    func isBundled(path: String) -> Bool
    /// Sets Sunshine's web username and password (`sunshine --creds`). Sunshine must not be running:
    /// it reads its credentials at start. False when the command fails.
    func setCredentials(path: String, username: String, password: String) -> Bool
}

package extension SunshineHosting {
    func launchPath(for path: String) -> String { path }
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
        paths.append(installedSunshine)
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

    package func runningPath() -> String? {
        Self.parseRunningPath(from: runCapturing("/usr/bin/pgrep", ["-fl", "Sunshine"]))
    }

    /// `pgrep -fl` lines are "<pid> <full command>". The app path is everything up to the
    /// ".app" whose executable is Sunshine. Pure, so a test feeds it lines.
    package static func parseRunningPath(from output: String) -> String? {
        for line in output.split(separator: "\n") {
            guard let marker = line.range(of: ".app/Contents/MacOS/Sunshine") else { continue }
            let head = line[..<marker.lowerBound]
            guard let space = head.firstIndex(of: " ") else { continue }
            return String(head[head.index(after: space)...]) + ".app"
        }
        return nil
    }

    /// The bundled Sunshine gets its own HOME, so its config, state, credentials and app list
    /// live apart from an external install's ~/.config/sunshine. Without this the two copies
    /// share one config folder: taking over the bundled copy's web credentials with --creds
    /// would overwrite the account the user set on their own Sunshine, and its app list (the
    /// Desktop/Steam entries) would be the external one's.
    package var bundledHome: String {
        home + "/Library/Application Support/NX2Apple/SunshineHome"
    }

    /// Where the bundled Sunshine is copied before it is launched. A Sunshine.app nested
    /// inside the launcher bundle is charged to the launcher by TCC (the screen-recording
    /// prompt names NX2Apple-DEV.app, not Sunshine), and the launcher is ad-hoc signed, so
    /// its identity changes with every build and the grant never sticks: stopping and
    /// starting Sunshine popped the permission dialog again every time. Cases that embed
    /// a streaming host (Solinear, OpenXMB) keep Sunshine as its own app for the same
    /// reason. Launching a copy from a stable place outside the bundle makes Sunshine its
    /// own responsible process: the prompt names Sunshine.app once, the grant keys on its
    /// official signature, and launcher rebuilds do not invalidate it.
    package var installedSunshine: String {
        home + "/Library/Application Support/NX2Apple/Sunshine.app"
    }

    /// The copy to launch for a bundled Sunshine, refreshed when the bundled version
    /// changes. Falls back to the nested copy when the copy cannot be made, so streaming
    /// still starts (with the old prompt behaviour) instead of failing outright.
    package func launchPath(for path: String) -> String {
        guard isBundled(path: path), path != installedSunshine else { return path }
        if Self.copyIsCurrent(source: path, installed: installedSunshine) {
            stripQuarantine(installedSunshine)
            return installedSunshine
        }
        let fm = FileManager.default
        let parent = (installedSunshine as NSString).deletingLastPathComponent
        let staging = parent + "/.Sunshine.app.staging"
        try? fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: staging)
        guard run("/usr/bin/ditto", [path, staging]) == 0 else { return path }
        try? fm.removeItem(atPath: installedSunshine)
        do {
            try fm.moveItem(atPath: staging, toPath: installedSunshine)
            stripQuarantine(installedSunshine)
            return installedSunshine
        } catch {
            try? fm.removeItem(atPath: staging)
            return path
        }
    }

    /// Whether the installed copy already is the bundled build, by version and executable
    /// size. Pure apart from reading the two bundles' Info.plists.
    package static func copyIsCurrent(source: String, installed: String) -> Bool {
        func stamp(_ app: String) -> String? {
            guard let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
                  let version = plist["CFBundleShortVersionString"] as? String else { return nil }
            let build = plist["CFBundleVersion"] as? String ?? ""
            let size = (try? FileManager.default.attributesOfItem(
                atPath: app + "/Contents/MacOS/Sunshine"))?[.size] as? NSNumber
            return version + "|" + build + "|" + (size?.stringValue ?? "?")
        }
        guard let sourceStamp = stamp(source), let installedStamp = stamp(installed) else {
            return false
        }
        return sourceStamp == installedStamp
    }

    /// The copy inherits the launcher bundle's quarantine flag, and a
    /// quarantined app is translocated to a random /private/var path at
    /// launch, which broke bundled detection (and the stable TCC identity
    /// the copy exists for). Clear it so the copy launches from its place.
    private func stripQuarantine(_ app: String) {
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app])
    }

    package func start(path: String) throws {
        let status: Int32
        if isBundled(path: path) {
            prepareBundledHome()
            status = run("/usr/bin/open", ["--env", "HOME=\(bundledHome)", "-a", launchPath(for: path)])
        } else {
            status = run("/usr/bin/open", ["-a", path])
        }
        guard status == 0 else { throw SunshineFailure.launchRefused(status) }
    }

    @discardableResult
    package func stop() -> Bool {
        // Device log 2026-12-31: stop tapped three times, the process stayed
        // running every refresh. One SIGTERM was all stop() ever sent, and a
        // Sunshine hung in session/encoder teardown (or ignoring TERM) never
        // exits on it. Escalate: TERM, give graceful shutdown a few seconds,
        // then KILL, and only report stopped once pgrep agrees.
        guard isRunning() else { return true }
        _ = run("/usr/bin/pkill", ["-TERM", "-x", "Sunshine"])
        if waitUntilStopped(seconds: 3) { return true }
        _ = run("/usr/bin/pkill", ["-KILL", "-x", "Sunshine"])
        return waitUntilStopped(seconds: 2)
    }

    private func waitUntilStopped(seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isRunning() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return !isRunning()
    }

    package func lanAddress() -> String? {
        Self.pickLANAddress(from: Self.ipv4Interfaces())
    }

    package func isBundled(path: String) -> Bool {
        // Also a Sunshine inside another launcher copy (a duplicate NX2Apple22.app in
        // Applications, the DEV file name): it was started by that copy with the same
        // isolated HOME and managed credentials, so treating it as an external install
        // looked up the wrong Keychain slot and silently skipped registration and the
        // paired-client list. The layout is the tell, not this bundle's exact path.
        if path == installedSunshine { return true }
        if path.hasSuffix("/Contents/Resources/Sunshine.app") { return true }
        // App Translocation: a quarantined copy is launched from a random
        // /private/var/folders/.../AppTranslocation/.../Sunshine.app path
        // (the device screenshot showed exactly that). Judging it external
        // made the card ask for a web account and pairing used empty
        // credentials, so the PIN was refused and the paired list unreadable.
        if path.contains("/AppTranslocation/"), path.hasSuffix("/Sunshine.app") { return true }
        guard let bundleResources else { return false }
        return path.hasPrefix(bundleResources + "/")
    }

    package func setCredentials(path: String, username: String, password: String) -> Bool {
        // Never while Sunshine is running: it read its account at start, so
        // --creds then only rewrites the state file under it ("New
        // credentials have been created" in the device log) and the running
        // host keeps refusing the account the launcher now believes in,
        // which is how the paired list stayed unreadable. Callers stop
        // first and check stop() actually worked.
        guard !isRunning() else { return false }
        // Only the bundled copy is ever set this way, and it runs with its own HOME (see start),
        // so --creds writes the bundled copy's state file, never the external install's account.
        if isBundled(path: path) {
            try? FileManager.default.createDirectory(atPath: bundledHome + "/.config/sunshine",
                                                     withIntermediateDirectories: true)
        }
        let environment = isBundled(path: path) ? ["HOME": bundledHome] : nil
        // Same copy start() launches, so --creds and the running host are one build.
        let binary = isBundled(path: path) ? launchPath(for: path) : path
        let ok = run(binary + "/Contents/MacOS/Sunshine", ["--creds", username, password],
                     environment: environment) == 0
        // --creds rewrites the state file and can stringify
        // root.named_devices; repair types (and re-pin the server id)
        // before the next start reads it (Solinear).
        if ok, isBundled(path: path) { prepareBundledHome() }
        return ok
    }

    /// Bundled Sunshine config folder (its isolated HOME's
    /// ~/.config/sunshine).
    package var bundledConfigDir: String {
        bundledHome + "/.config/sunshine"
    }

    /// Solinear host preparation, bundled copy only: pin the server
    /// uniqueid in the state file so it cannot drift (a drifted id
    /// makes paired clients refuse to reconnect), repair
    /// named_devices types --creds stringified, and write the
    /// global prep commands (caffeinate anti-sleep + hot corners off
    /// during a stream, restored after) into sunshine.conf.
    package func prepareBundledHome() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: bundledConfigDir,
                                withIntermediateDirectories: true)
        let statePath = bundledConfigDir + "/sunshine_state.json"
        let pinPath = bundledConfigDir + "/nx2apple-pinned-server-id.txt"
        let pinned = (try? String(contentsOfFile: pinPath, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stateData = fm.contents(atPath: statePath)
        let (repaired, serverId) = Self.repairedState(
            data: stateData, pinnedId: (pinned?.isEmpty == false) ? pinned : nil)
        if let repaired {
            try? repaired.write(to: URL(fileURLWithPath: statePath),
                                options: .atomic)
        }
        if let serverId, pinned != serverId {
            try? serverId.write(toFile: pinPath, atomically: true,
                                encoding: .utf8)
        }
        // Prep script + conf merge.
        let scriptPath = bundledConfigDir + "/nx2apple-prep.sh"
        try? Self.prepScript.write(toFile: scriptPath, atomically: true,
                                   encoding: .utf8)
        _ = run("/bin/chmod", ["755", scriptPath])
        let confPath = bundledConfigDir + "/sunshine.conf"
        let existing = (try? String(contentsOfFile: confPath,
                                    encoding: .utf8)) ?? ""
        let withPrep = Self.confWithPrepCommands(existing, scriptPath: scriptPath) ?? existing
        // OpenJoystickDriver backend (free virtual gamepads): only turned
        // on when OJD is installed and running, so the official Sunshine
        // build never sees the fork's keys enabled without the driver.
        let ojd = OpenJoystickDriver.probe()
        let merged = OpenJoystickDriver.confWithOJD(withPrep, enabled: ojd.isUsable)
        if merged != existing {
            try? merged.write(toFile: confPath, atomically: true,
                              encoding: .utf8)
        }
    }

    /// Pure state repair (Solinear pin_server_id + named_devices
    /// type fix). Returns the JSON to write (nil when nothing needs
    /// writing) and the server id now in effect. A pinned id wins
    /// over a drifted/missing state id; with neither, a fresh UUID
    /// is minted and pinned. named_devices arriving as a JSON string
    /// (or an array of JSON strings, or enabled as "true") is
    /// restored to real JSON types; unparseable entries drop rather
    /// than break Sunshine's state load.
    package static func repairedState(
        data: Data?, pinnedId: String?
    ) -> (data: Data?, serverId: String?) {
        var root: [String: Any] = [:]
        var changed = false
        if let data,
           let object = try? JSONSerialization.jsonObject(with: data),
           let dictionary = object as? [String: Any] {
            root = dictionary
        } else if data != nil {
            changed = true   // unreadable state: rebuild minimal root
        }
        var inner = root["root"] as? [String: Any] ?? [:]
        if root["root"] == nil { changed = true }

        let stateId = (inner["uniqueid"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let serverId: String
        if let pinnedId, !pinnedId.isEmpty {
            serverId = pinnedId
            if stateId != pinnedId {
                inner["uniqueid"] = pinnedId
                changed = true
            }
        } else if let stateId, !stateId.isEmpty {
            serverId = stateId
        } else {
            serverId = UUID().uuidString
            inner["uniqueid"] = serverId
            changed = true
        }

        if let devices = inner["named_devices"] {
            let repaired = repairedNamedDevices(devices)
            if !jsonEqual(repaired, devices) {
                inner["named_devices"] = repaired
                changed = true
            }
        }
        guard changed else { return (nil, serverId) }
        root["root"] = inner
        let out = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        return (out, serverId)
    }

    private static func repairedNamedDevices(_ value: Any) -> [[String: Any]] {
        var entries: [Any] = []
        if let array = value as? [Any] {
            entries = array
        } else if let string = value as? String,
                  let data = string.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data),
                  let array = parsed as? [Any] {
            entries = array
        }
        return entries.compactMap { entry in
            var device: [String: Any]?
            if let dictionary = entry as? [String: Any] {
                device = dictionary
            } else if let string = entry as? String,
                      let data = string.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data),
                      let dictionary = parsed as? [String: Any] {
                device = dictionary
            }
            guard var device else { return nil }
            if let enabled = device["enabled"] as? String {
                device["enabled"] = (enabled.lowercased() == "true")
            }
            return device
        }
    }

    private static func jsonEqual(_ lhs: Any, _ rhs: Any) -> Bool {
        guard JSONSerialization.isValidJSONObject([lhs]),
              JSONSerialization.isValidJSONObject([rhs]),
              let a = try? JSONSerialization.data(
                withJSONObject: [lhs], options: [.sortedKeys]),
              let b = try? JSONSerialization.data(
                withJSONObject: [rhs], options: [.sortedKeys]) else {
            return false
        }
        return a == b
    }

    /// Merge our global_prep_cmd entry into sunshine.conf, keeping
    /// every other line and any user prep commands. Nil when the
    /// existing value cannot be parsed (leave the file alone).
    package static func confWithPrepCommands(
        _ conf: String, scriptPath: String
    ) -> String? {
        let ours: [String: Any] = [
            "do": "\(scriptPath) do",
            "undo": "\(scriptPath) undo",
            "elevated": false,
        ]
        var lines = conf.components(separatedBy: "\n")
        var found = false
        for index in lines.indices {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("global_prep_cmd") else { continue }
            found = true
            guard let equals = line.firstIndex(of: "=") else { return nil }
            let value = String(line[line.index(after: equals)...])
                .trimmingCharacters(in: .whitespaces)
            var commands: [[String: Any]] = []
            if !value.isEmpty, value != "[]" {
                guard let data = value.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data),
                      let array = parsed as? [[String: Any]] else {
                    return nil
                }
                commands = array.filter {
                    !(($0["do"] as? String)?.contains("nx2apple-prep") ?? false)
                }
            }
            commands.append(ours)
            guard let data = try? JSONSerialization.data(
                withJSONObject: commands, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            lines[index] = "global_prep_cmd = \(json)"
        }
        if !found {
            guard let data = try? JSONSerialization.data(
                withJSONObject: [ours], options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            if let last = lines.last, !last.isEmpty { lines.append("") }
            lines.append("global_prep_cmd = \(json)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Prep commands run by Sunshine around every app launch
    /// (Solinear Mac conf): keep the Mac awake and disable hot
    /// corners while streaming, restore both after. Hot-corner
    /// values are saved before first change and restored verbatim.
    package static let prepScript = """
        #!/bin/sh
        # NX2Apple streaming prep (Solinear-style): anti-sleep + hot corners.
        DIR="$(cd "$(dirname "$0")" && pwd)"
        PID_FILE="$DIR/nx2apple-caffeinate.pid"
        CORNERS_FILE="$DIR/nx2apple-hot-corners.txt"
        case "$1" in
          do)
            if [ ! -f "$PID_FILE" ] || ! kill -0 "$(cat "$PID_FILE" 2>/dev/null)" 2>/dev/null; then
              nohup /usr/bin/caffeinate -dimsu -t 43200 >/dev/null 2>&1 &
              echo $! > "$PID_FILE"
            fi
            if [ ! -f "$CORNERS_FILE" ]; then
              for key in wvous-tl-corner wvous-tr-corner wvous-bl-corner wvous-br-corner wvous-tl-modifier wvous-tr-modifier wvous-bl-modifier wvous-br-modifier; do
                echo "$key $(defaults read com.apple.dock $key 2>/dev/null || echo 0)" >> "$CORNERS_FILE"
              done
            fi
            for key in wvous-tl-corner wvous-tr-corner wvous-bl-corner wvous-br-corner; do
              defaults write com.apple.dock $key -int 0
            done
            killall Dock 2>/dev/null
            ;;
          undo)
            if [ -f "$PID_FILE" ]; then
              kill "$(cat "$PID_FILE")" 2>/dev/null
              rm -f "$PID_FILE"
            fi
            if [ -f "$CORNERS_FILE" ]; then
              while read -r key value; do
                defaults write com.apple.dock "$key" -int "$value"
              done < "$CORNERS_FILE"
              rm -f "$CORNERS_FILE"
              killall Dock 2>/dev/null
            fi
            ;;
        esac
        exit 0
        """

    private func run(_ tool: String, _ arguments: [String],
                     environment: [String: String]? = nil) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func runCapturing(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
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
    /// Posted locally when the client session ends, so a window that went
    /// full screen for the stream leaves full screen again.
    package static let endedNotification = Notification.Name("com.nx2apple.streaming.ended")
    /// Posted locally on every session poll while a client is streaming, so
    /// the launcher stays front and full screen even when no fresh-launch
    /// edge fires: a resume (the app command never runs again) after a
    /// disconnect the poll never saw end (Sunshine stayed BUSY, or the
    /// client reconnected inside one poll interval) otherwise presented
    /// nothing on the second connection. The handler no-ops while the
    /// window is already front and full screen.
    package static let ensureNotification = Notification.Name("com.nx2apple.streaming.ensure")
    /// Posted locally when a game starts while a client streams: the
    /// launcher must yield the front (leave full screen, stop ensuring)
    /// so the streamed pad's keyboard fallback reaches the game window,
    /// not the launcher library behind/over it (device report: pad
    /// controlled the launcher, never the game).
    package static let gameLaunchedNotification = Notification.Name("com.nx2apple.streaming.gameLaunched")
    /// Posted locally when that game exits: ensure may present the
    /// library again for the still-streaming client.
    package static let gameEndedNotification = Notification.Name("com.nx2apple.streaming.gameEnded")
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

    /// The command the "NX2Apple" Sunshine app runs: reopen the launcher bundle (bringing the
    /// running launcher to the front) and post the distributed notification that switches it to
    /// the library, full screen, so the stream shows the game library.
    package static func launcherCommand(launcherPath: String) -> String {
        let quoted = "'" + launcherPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        // Posted twice, a second apart: when the launcher was not running, open returns
        // before its distributed-notification observer exists and the first post is lost,
        // which left the stream on the Mac desktop. The handler is idempotent.
        let post = "/usr/bin/osascript -l JavaScript -e "
            + "'ObjC.import(\"Foundation\"); $.NSDistributedNotificationCenter.defaultCenter"
            + ".postNotificationNameObjectUserInfoDeliverImmediately"
            + "(\"\(StreamingPresent.distributedName)\", null, null, true)'"
        return "/usr/bin/open -a \(quoted) && \(post); /bin/sleep 1; \(post)"
    }

    /// What to POST to /api/apps so the client's list holds an up-to-date "NX2Apple" entry, or
    /// nil when it already does. Sunshine's saveApp requires the index: -1 adds a new app, the
    /// current index updates one in place. Without it the save is refused, which is how a paired
    /// client ended up seeing only Desktop/Steam. An entry left by an older launcher location
    /// is updated, not left pointing at a bundle that may no longer exist.
    package static func registration(existing: [[String: Any]],
                                     launcherPath: String) -> [String: Any]? {
        let command = launcherCommand(launcherPath: launcherPath)
        if let index = existing.firstIndex(where: { $0["name"] as? String == "NX2Apple" }) {
            if existing[index]["cmd"] as? String == command { return nil }
            return entry(command: command, index: index)
        }
        return entry(command: command, index: -1)
    }

    private static func entry(command: String, index: Int) -> [String: Any] {
        [
            "name": "NX2Apple",
            "cmd": command,
            "index": index,
            "exclude-global-prep-cmd": false,
            "elevated": false,
            "auto-detach": true,
            "wait-all": true,
            "exit-timeout": 5,
        ]
    }
}

/// Real-state interface for the streaming UI (NXLauncher). The card reads these from
/// `SunshineStore`'s published properties and never touches Sunshine internals, its API or
/// its config files itself.

/// One macOS permission the streaming host needs, as far as the launcher can tell.
/// Sunshine runs as its own app, so its TCC grants (screen recording, local network) belong
/// to Sunshine's bundle and cannot be queried from the launcher process: those read
/// detected from Sunshine's own log and API (see `fromLog`), never guessed.
package enum SunshinePermission: Equatable, Sendable {
    case granted
    case denied
    case unknown
}

package struct SunshinePermissions: Equatable, Sendable {
    package let screenRecording: SunshinePermission
    package let localNetwork: SunshinePermission
    package let systemAudio: SunshinePermission
    package let accessibility: SunshinePermission
    package init(screenRecording: SunshinePermission = .unknown,
                 localNetwork: SunshinePermission = .unknown,
                 systemAudio: SunshinePermission = .unknown,
                 accessibility: SunshinePermission = .unknown) {
        self.screenRecording = screenRecording
        self.localNetwork = localNetwork
        self.systemAudio = systemAudio
        self.accessibility = accessibility
    }

    /// Real detection from Sunshine's own log plus its API answering.
    /// macOS offers no passive status API for another app's Local Network or
    /// System Audio Recording grants (Sunshine's own Web UI says the same and
    /// marks them "handled when used"), and TCC grants belong to Sunshine's
    /// bundle, so the launcher reads what Sunshine itself reported at its
    /// latest start: "No screen capture permission!" is a denial, a start
    /// that reached encoder testing / ready with no denial is a grant, and
    /// the API answering on loopback while a client could discover the host
    /// proves the local-network side works. Ported in spirit from
    /// OpenXMB/Solinear host control (GPL-3.0): ask the host, show per-item.
    package static func fromLog(_ log: String, running: Bool,
                                apiReachable: Bool) -> SunshinePermissions {
        // Only the latest start counts; older denials must not stick.
        let segment = log.components(separatedBy: "Sunshine version:").last ?? log
        let lower = segment.lowercased()
        let screenDenied = lower.contains("no screen capture permission")
            || lower.contains("screen recording permission")
                && (lower.contains("denied") || lower.contains("not granted"))
        let audioDenied = (lower.contains("system audio") || lower.contains("audio capture"))
            && (lower.contains("denied") || lower.contains("permission"))
            && !lower.contains("audio capture initialized")
        // Encoder testing alone proves nothing about capture: Sunshine
        // runs it at startup even when platform init failed on capture
        // permission. Granted needs a display detected and an encoder
        // found in the same start segment, with no denial line.
        let ready = (lower.contains("detected display")
                || lower.contains("available display devices")
                || lower.contains("configuring selected display"))
            && (lower.contains("found h.264 encoder")
                || lower.contains("found hevc encoder")
                || lower.contains("found encoder"))
        let screen: SunshinePermission = screenDenied ? .denied
            : (running && ready ? .granted : .unknown)
        let audio: SunshinePermission = audioDenied ? .denied
            : (running && ready && !screenDenied ? .granted : .unknown)
        let network: SunshinePermission = apiReachable ? .granted
            : (running ? .unknown : .unknown)
        return SunshinePermissions(screenRecording: screen,
                                   localNetwork: network,
                                   systemAudio: audio)
    }

    package func withLocalNetwork(_ value: SunshinePermission) -> SunshinePermissions {
        SunshinePermissions(screenRecording: screenRecording, localNetwork: value,
                            systemAudio: systemAudio, accessibility: accessibility)
    }
}

/// One client paired with Sunshine, from GET /api/clients/list (`named_certs`).
package struct SunshinePairedClient: Equatable, Identifiable, Sendable {
    package let id: String          // Sunshine's uuid for the client certificate
    package let name: String
    package let enabled: Bool
    package let fingerprint: String
    package init(id: String, name: String, enabled: Bool, fingerprint: String) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.fingerprint = fingerprint
    }

    /// Parses the /api/clients/list body. Pure, so a test feeds it JSON text.
    package static func list(from data: Data) -> [SunshinePairedClient] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let certs = root["named_certs"] as? [[String: Any]] else { return [] }
        return certs.compactMap { cert in
            guard let id = cert["uuid"] as? String else { return nil }
            return SunshinePairedClient(id: id,
                                        name: cert["name"] as? String ?? "",
                                        enabled: cert["enabled"] as? Bool ?? true,
                                        fingerprint: cert["fingerprint"] as? String ?? "")
        }
    }

    /// Older pairings of a device that paired again (same name, any case, a
    /// " (2)" suffix dropped): their certificates are no longer used, so they
    /// only pile up. The list is oldest first; the newest one stays.
    /// Ported from Solinear (v7ren/solinear, GPL-3.0) `stale_duplicates`
    /// in app/src-tauri/src/apollo.rs, translated Rust -> Swift.
    package static func staleDuplicates(in clients: [SunshinePairedClient]) -> [SunshinePairedClient] {
        func base(_ client: SunshinePairedClient) -> String {
            let name = client.name.trimmingCharacters(in: .whitespaces).lowercased()
            if let open = name.range(of: " (", options: .backwards),
               name.hasSuffix(")"),
               Int(name[open.upperBound..<name.index(before: name.endIndex)]) != nil {
                return String(name[..<open.lowerBound])
            }
            return name
        }
        return clients.enumerated().compactMap { index, client in
            clients[(index + 1)...].contains { base($0) == base(client) } ? client : nil
        }
    }
}

/// One pairing request waiting for PIN approval, from GET /api/pin (`pairings`).
/// Sunshine holds one per client that started the Moonlight pairing exchange and
/// has not finished it, so retries and abandoned attempts leave several behind.
package struct SunshinePendingPairing: Equatable, Sendable {
    package let id: String
    package let name: String
    package let address: String
    package init(id: String, name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }

    /// Parses the /api/pin body. Pure, so a test feeds it JSON text.
    package static func list(from data: Data) -> [SunshinePendingPairing] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pairings = root["pairings"] as? [[String: Any]] else { return [] }
        return pairings.compactMap { pairing in
            guard let id = pairing["id"] as? String, !id.isEmpty else { return nil }
            return SunshinePendingPairing(id: id,
                                          name: pairing["name"] as? String ?? "",
                                          address: pairing["address"] as? String ?? "")
        }
    }

    /// Address with an IPv6-mapped prefix stripped, so the same client
    /// matches however Sunshine reports it. Ported from Solinear
    /// (v7ren/solinear, GPL-3.0) `pick_pairing` in apollo.rs.
    package var normalizedAddress: String {
        address.hasPrefix("::ffff:") ? String(address.dropFirst("::ffff:".count)) : address
    }

    /// Which pending request a PIN typed on this Mac belongs to. The launcher's own
    /// clients report NX2Apple-iPhone / NX2Apple-AppleTV, and the newest such request
    /// is the one whose PIN is on screen now: applying the PIN to the first entry
    /// instead put it on a stale session from an earlier attempt, Sunshine answered
    /// status false, and the phone reported its credentials refused. A single pending
    /// request of any name is unambiguous (a stock Moonlight client). Several
    /// foreign requests with no launcher client among them are not guessed at.
    package static func select(from pairings: [SunshinePendingPairing]) -> SunshinePendingPairing? {
        let own = pairings.filter { $0.name == "NX2Apple-iPhone" || $0.name == "NX2Apple-AppleTV" }
        if let newest = own.last { return newest }
        return pairings.count == 1 ? pairings.first : nil
    }
}

/// When the launcher may take over the bundled Sunshine's account to make
/// the paired list readable again. Pure, so a test feeds it the cases.
/// Only a real auth refusal counts: a transient unreachable API (Sunshine
/// still starting, a slow answer) must not stop and restart the host, which
/// is what turned a readable list into an unreadable one on device. Never
/// during a live session, and at most once a minute, so a host that still
/// refuses after a takeover is retried later instead of never (the old
/// once-per-launch flag) or on every refresh.
package enum SunshineTakeover {
    package static func shouldAttempt(authFailed: Bool, streaming: Bool,
                                      secondsSinceLastAttempt: Double?) -> Bool {
        guard authFailed, !streaming else { return false }
        guard let secondsSinceLastAttempt else { return true }
        return secondsSinceLastAttempt >= 60
    }
}

/// Whether a client is streaming right now, from Sunshine's GameStream
/// `/serverinfo` (state/currentgame), polled on loopback by the store:
/// running with no session reads `available`, a live session `streaming`,
/// stopped or missing `offline`.
package enum SunshineSessionState: Equatable, Sendable {
    case offline
    case available
    case streaming
    case unknown
}

/// The session fields of Sunshine's `/serverinfo` XML. Pure parsing, so a
/// test feeds it the real shape a client log showed (state
/// SUNSHINE_SERVER_BUSY, currentgame the launched app id).
package struct SunshineServerInfo: Equatable, Sendable {
    package let state: String?
    package let currentGame: String?
    package init(state: String?, currentGame: String?) {
        self.state = state
        self.currentGame = currentGame
    }
    /// A client session is live: Sunshine says busy, or an app is current.
    /// Either alone counts, so a build that reports only one still presents.
    package var isStreaming: Bool {
        if state?.uppercased().contains("BUSY") == true { return true }
        if let currentGame, !currentGame.isEmpty, currentGame != "0" { return true }
        return false
    }
    /// Whether `lsof -nP -iTCP:48010 -sTCP:ESTABLISHED` output shows a
    /// client on Sunshine's RTSP port. serverinfo alone cannot tell a live
    /// stream from the BUSY resume state Sunshine keeps after a client
    /// disconnects without quitting the app session, so the store pairs
    /// the two: BUSY with the RTSP connection gone is a disconnect.
    package static func hasEstablishedClient(lsofOutput: String) -> Bool {
        // The local end must be the RTSP port: lsof -iTCP:48010 also lists
        // an outbound connection to a remote host's 48010, and a loopback
        // peer (either family) is not a streaming client. Either counted
        // as connected forever, so a disconnect was never seen.
        lsofOutput.split(separator: "\n").contains {
            $0.contains("ESTABLISHED") && $0.contains(":48010->")
                && !$0.contains("->127.") && !$0.contains("->[::1]")
        }
    }
    package static func parse(_ data: Data) -> SunshineServerInfo? {
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("<root") || text.contains("<state>") else { return nil }
        func field(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
            else { return nil }
            let value = text[open.upperBound..<close.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return SunshineServerInfo(state: field("state"), currentGame: field("currentgame"))
    }
}
