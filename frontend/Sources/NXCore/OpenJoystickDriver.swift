import Foundation

/// OpenJoystickDriver (OJD) on this Mac: the free virtual-gamepad route
/// jianhui chose over the paid Virtual HID Broker. Creating a virtual HID
/// device needs the restricted entitlement
/// `com.apple.developer.hid.virtual.device`, which only OJD's own signed,
/// notarized app holds, so OJD is never bundled or re-signed here: the
/// launcher only detects it, guides the install, and writes the Sunshine
/// fork's config keys. The fork (dave-atx/sunshine-macos-gamepads,
/// GPL-3.0) drives OJD through `ojd virtual feed`, one process per pad.
package enum OpenJoystickDriverStatus: Equatable, Sendable {
    case notInstalled
    case installedNotRunning(version: String?)
    case running(version: String?)
    /// Installed and running, but `ojd diagnose` reported a problem
    /// (permissions, driver extension, ...). The detail is its output tail.
    case needsAttention(version: String?, detail: String)

    package var isUsable: Bool {
        if case .running = self { return true }
        return false
    }
    package var version: String? {
        switch self {
        case .notInstalled: return nil
        case .installedNotRunning(let v), .running(let v),
             .needsAttention(let v, _): return v
        }
    }
}

package enum OpenJoystickDriver {
    package static let appPath = "/Applications/OpenJoystickDriver.app"
    package static let cliPath = "/usr/local/bin/ojd"
    /// Official getting-started page (install + permissions), opened for
    /// the user when OJD is missing; we never download it ourselves.
    package static let installURL =
        URL(string: "https://openjoystickdriver.net/docs/getting-started/")!

    /// The `ojd` command to run: the installed CLI when present, else the
    /// binary inside the app (it acts as the CLI under that name).
    package static func commandPath(
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String? {
        if fileExists(cliPath) { return cliPath }
        let inside = appPath + "/Contents/MacOS/OpenJoystickDriver"
        return fileExists(inside) ? inside : nil
    }

    /// Pure status decision, so tests feed it facts. Diagnose output is
    /// only consulted when the app is running; a diagnose run that exits
    /// non-zero or mentions denied/missing permissions needs attention.
    package static func status(
        installed: Bool, running: Bool, version: String?,
        diagnoseExit: Int32?, diagnoseOutput: String
    ) -> OpenJoystickDriverStatus {
        guard installed else { return .notInstalled }
        guard running else { return .installedNotRunning(version: version) }
        let lower = diagnoseOutput.lowercased()
        let problem = diagnoseExit.map { $0 != 0 } ?? false
            || lower.contains("denied") || lower.contains("missing")
            || lower.contains("not registered") || lower.contains("failed")
        if problem {
            let tail = diagnoseOutput.split(separator: "\n").suffix(3)
                .joined(separator: "\n")
            return .needsAttention(version: version, detail: tail)
        }
        return .running(version: version)
    }

    /// Probe the real Mac. Runs `ojd diagnose` only when OJD is running,
    /// so a missing install costs two file checks and a pgrep.
    package static func probe() -> OpenJoystickDriverStatus {
        let fm = FileManager.default
        let installed = fm.fileExists(atPath: appPath + "/Contents/MacOS/OpenJoystickDriver")
        guard installed else { return .notInstalled }
        let version = (NSDictionary(contentsOfFile: appPath + "/Contents/Info.plist")?[
            "CFBundleShortVersionString"] as? String)
        let running = run("/usr/bin/pgrep", ["-x", "OpenJoystickDriver"]).exit == 0
        guard running, let command = commandPath() else {
            return status(installed: true, running: running, version: version,
                          diagnoseExit: nil, diagnoseOutput: "")
        }
        let diagnose = run(command, ["diagnose"])
        return status(installed: true, running: true, version: version,
                      diagnoseExit: diagnose.exit, diagnoseOutput: diagnose.output)
    }

    /// Merge the Sunshine fork's OJD keys into sunshine.conf, keeping
    /// every other line. Enabled only when OJD is usable, so an official
    /// Sunshine build (which does not know these keys) never sees them
    /// turned on, and removing OJD turns the backend back off.
    package static func confWithOJD(_ conf: String, enabled: Bool) -> String {
        let wanted: [(String, String)] = [
            ("controller", "enabled"),
            ("ojd_gamepads", enabled ? "enabled" : "disabled"),
            ("ojd_rumble", enabled ? "enabled" : "disabled"),
        ]
        var lines = conf.components(separatedBy: "\n")
        for (key, value) in wanted {
            if let index = lines.firstIndex(where: {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix(key + " ")
                    || $0.trimmingCharacters(in: .whitespaces).hasPrefix(key + "=")
            }) {
                lines[index] = "\(key) = \(value)"
            } else {
                if let last = lines.last, !last.isEmpty { lines.append("") }
                lines.append("\(key) = \(value)")
            }
        }
        if let last = lines.last, !last.isEmpty { lines.append("") }
        return lines.joined(separator: "\n")
    }

    private static func run(_ tool: String, _ arguments: [String])
        -> (exit: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
