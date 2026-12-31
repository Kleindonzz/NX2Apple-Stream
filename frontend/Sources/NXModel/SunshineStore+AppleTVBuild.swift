import Foundation
import NXCore

/// The tvOS launcher build/install for SunshineStore, split out of
/// SunshineStore.swift, which is over the source-size limit and may only
/// shrink. Every step and the full tool output go to the build log: live on
/// the build page (`appleTVBuildLog`, tail kept in memory) and whole in
/// `ClientBuild/tvos-build.log`, instead of only the truncated error tail
/// the status line used to show.
extension SunshineStore {
    nonisolated static func performAppleTVBuildInstall(
        deviceID: String?, team pickedTeam: String,
        log: @escaping @Sendable (String) -> Void) -> String {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .medium)
        log("== tvOS build \(stamp) device=\(deviceID ?? "none") ==")
        guard let deviceID,
              DeviceTools.pairedDevices().contains(where: { $0.id == deviceID && $0.platform == "tvOS" }) else {
            log("no paired Apple TV for device=\(deviceID ?? "none")")
            return "no-device"
        }
        let resources = Bundle.main.resourcePath ?? ""
        let source = resources + "/frontend-ios"
        log("source: \(source)")
        guard FileManager.default.fileExists(atPath: source + "/Package.swift") else {
            log("frontend-ios source missing in this bundle")
            return "no-source"
        }
        // Signing team: the one picked on the build page (shared with iOS installs
        // through the same defaults key), else the first team Xcode/the keychain knows.
        let picked = pickedTeam.isEmpty
            ? (UserDefaults.standard.string(forKey: "signingTeam") ?? "") : pickedTeam
        let team = picked.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
            ? picked : (DeviceTools.teams().first?.id ?? "")
        log("signing team: \(team.isEmpty ? "none" : team)")
        guard !team.isEmpty else { return "sign-failed: no Xcode signing team on this Mac" }
        guard let xcodegen = ["/opt/homebrew/bin/xcodegen", "/usr/local/bin/xcodegen",
                              resources + "/xcodegen"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { log("xcodegen not found"); return "sign-failed: xcodegen not found" }
        log("xcodegen: \(xcodegen)")

        // Work on a copy: the bundle copy is read-only/translocated, and the
        // Moonlight deps fetch + SwiftPM build write into the package.
        let fm = FileManager.default
        let work = NSHomeDirectory() + "/Library/Application Support/NX2Apple/ClientBuild"
        let pkg = work + "/frontend-ios"
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        log("$ rsync -a --delete --exclude .build \(source)/ \(pkg)/")
        _ = runToolLogged("/usr/bin/rsync", ["-a", "--delete", "--exclude", ".build",
                                             source + "/", pkg + "/"], log: log)
        guard fm.fileExists(atPath: pkg + "/Package.swift") else {
            return "build-failed: could not copy frontend-ios"
        }
        log("$ python3 \(pkg)/tools/fetch_moonlight_deps.py")
        let deps = runToolLogged("/usr/bin/python3", [pkg + "/tools/fetch_moonlight_deps.py"], log: log)
        if deps.localizedCaseInsensitiveContains("error") && !fm.fileExists(
            atPath: pkg + "/Vendor/OpenSSL/libcrypto.xcframework") {
            return "build-failed: " + String(deps.suffix(300))
        }
        // Minimal app project around the shell package (the DmShellTV target
        // of Shell/project-shell.yml, without the iOS game frameworks: no
        // game is built and no game data is transferred).
        let appName = "DmShellTV"
        let yml = """
        name: \(appName)
        options:
          deploymentTarget:
            tvOS: "26.0"
        packages:
          ShellUI:
            path: \(pkg)
        targets:
          \(appName):
            type: application
            platform: tvOS
            sources:
              - path: \(pkg)/Shell/AppTV
            dependencies:
              - package: ShellUI
                product: ShellUI
              - package: ShellUI
                product: MoonlightCore
            info:
              path: Info.plist
              properties:
                CFBundleDisplayName: NX2Apple
                NSLocalNetworkUsageDescription: "Finds the Mac running NX2Apple streaming on this Wi-Fi."
                NSBonjourServices: [_nvstream._tcp]
                UIUserInterfaceStyle: Dark
            settings:
              PRODUCT_BUNDLE_IDENTIFIER: org.nxnative.shell.tv
              PRODUCT_NAME: \(appName)
              MARKETING_VERSION: "1.0"
              CURRENT_PROJECT_VERSION: "1.0"
              DEVELOPMENT_TEAM: \(team)
              CODE_SIGN_STYLE: Automatic
              TARGETED_DEVICE_FAMILY: "3"
              SWIFT_VERSION: "5.0"
        schemes:
          \(appName):
            build:
              targets:
                \(appName): all
            run:
              config: Release
        """
        do { try yml.write(toFile: work + "/project.yml", atomically: true, encoding: .utf8) }
        catch { return "build-failed: could not write project.yml" }
        log("$ \(xcodegen) generate --spec \(work)/project.yml --project \(work)")
        let gen = runToolLogged(xcodegen, ["generate", "--spec", work + "/project.yml",
                                           "--project", work], log: log)
        guard fm.fileExists(atPath: work + "/\(appName).xcodeproj/project.pbxproj") else {
            return "build-failed: " + String(gen.suffix(300))
        }
        // Sign with the Xcode team and let Xcode provision the device, the
        // same flags the iOS shell install uses (ShellInstall.buildCommand).
        func build(bundleID: String) -> String {
            log("$ xcrun xcodebuild -project \(work)/\(appName).xcodeproj -scheme \(appName) "
                + "-configuration Release -destination id=\(deviceID) "
                + "DEVELOPMENT_TEAM=\(team) PRODUCT_BUNDLE_IDENTIFIER=\(bundleID) build")
            let out = runToolLogged("/usr/bin/xcrun", ["xcodebuild", "-project", work + "/\(appName).xcodeproj",
                                       "-scheme", appName, "-configuration", "Release",
                                       "-destination", "id=\(deviceID)",
                                       "-derivedDataPath", work + "/dd",
                                       "-allowProvisioningUpdates",
                                       "-allowProvisioningDeviceRegistration",
                                       "DEVELOPMENT_TEAM=\(team)",
                                       "PRODUCT_BUNDLE_IDENTIFIER=\(bundleID)", "build"], log: log)
            return out
        }
        var bundleID = "org.nxnative.shell.tv"
        var output = build(bundleID: bundleID)
        if output.localizedCaseInsensitiveContains("error:") {
            // Identifier registered to another team: retry under this team's
            // variant, as the iOS install does.
            log("xcodebuild reported errors, retrying with team bundle id variant")
            let variant = "org.nxnative.shell.\(team.lowercased()).tv"
            let retry = build(bundleID: variant)
            if !retry.localizedCaseInsensitiveContains("error:") {
                bundleID = variant; output = retry
            }
        }
        if output.localizedCaseInsensitiveContains("error:") {
            let tail = output.split(separator: "\n").filter {
                $0.localizedCaseInsensitiveContains("error:")
            }.suffix(3).joined(separator: "\n")
            return "sign-failed: " + String(tail.suffix(300))
        }
        let app = work + "/dd/Build/Products/Release-appletvos/\(appName).app"
        guard fm.fileExists(atPath: app) else {
            return "sign-failed: signed app not found at \(app)"
        }
        log("$ xcrun devicectl device install app --device \(deviceID) \(app)")
        let install = runToolLogged("/usr/bin/xcrun", ShellInstall.installCommand(
            xcrun: "xcrun", device: deviceID, app: app).dropFirst().map { $0 }, log: log)
        if install.localizedCaseInsensitiveContains("error") {
            return "install-failed: " + String(install.suffix(300))
        }
        return "installed"
    }

    nonisolated static func runTool(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Like `runTool`, but forwards output to the build log as it arrives, so
    /// the page shows xcodebuild progress live instead of after it exits.
    /// Still returns the whole output for the status checks.
    nonisolated static func runToolLogged(_ tool: String, _ arguments: [String],
                                          log: @escaping @Sendable (String) -> Void) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let box = AppleTVBuildOutputBox()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            box.append(data)
            log(String(decoding: data, as: UTF8.self))
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            log("could not run \(tool): \(error.localizedDescription)")
            return ""
        }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        if !rest.isEmpty {
            box.append(rest)
            log(String(decoding: rest, as: UTF8.self))
        }
        return box.text
    }
}

/// Thread-safe build-log sink: appends every chunk to the log file (created
/// fresh per build) and forwards it to the store for the live page view.
final class AppleTVBuildLogSink: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle?
    private let onChunk: @Sendable (String) -> Void

    init(path: String, onChunk: @escaping @Sendable (String) -> Void) {
        self.onChunk = onChunk
        let fm = FileManager.default
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        _ = fm.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
    }

    func append(_ chunk: String) {
        let text = chunk.hasSuffix("\n") ? chunk : chunk + "\n"
        lock.lock()
        handle?.write(Data(text.utf8))
        lock.unlock()
        onChunk(text)
    }
}

/// Lock-guarded output accumulator for `runToolLogged`'s pipe handler.
private final class AppleTVBuildOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.lock(); data += chunk; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}
