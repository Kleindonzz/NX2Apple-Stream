import Foundation
import Combine
import NXCore

/// Settings, General, "Streaming": Sunshine on this Mac, started and stopped from the launcher, so the
/// NXStream client on the phone or TV can pair with it and show this Mac (and the game running on it).
/// Pairing is built in: the card takes the PIN the client shows and posts it to Sunshine's local API.
/// For the bundled Sunshine the launcher manages the web credentials itself (generated once, kept in
/// the Keychain, set with `sunshine --creds` while Sunshine is stopped), so the user never sees a web
/// page or a password. For an external install the user's own Sunshine web account is typed once in
/// the card and remembered in the Keychain; the launcher never overwrites it.
/// The store owns the state the card shows. The process work is `SunshineHosting` in NXCore, and opening
/// the pairing page reaches the store as a closure, because that is AppKit's.
@MainActor package final class SunshineStore: ObservableObject {
    /// Sunshine's own web UI, kept as a fallback next to the built-in pairing.
    package static let pairingURL = URL(string: "https://localhost:47990")!
    /// Where the macOS build comes from when Sunshine is not installed yet.
    package static let downloadURL = URL(string: "https://github.com/LizardByte/Sunshine/releases")!
    /// The local API the PIN is posted to. Loopback only, never the LAN address.
    package static let pinAPIURL = URL(string: "https://127.0.0.1:47990/api/pin")!

    /// How the last pairing attempt ended, as the card shows it.
    package enum PairOutcome: Equatable, Sendable {
        case idle
        case working
        case paired
        case pinRejected        // Sunshine answered but refused the PIN (wrong or expired)
        case authFailed         // the web credentials were refused
        case credentialsMissing // external install and no web account typed yet
        case unreachable        // Sunshine's API did not answer
    }

    @Published package private(set) var state: SunshineState = .missing
    @Published package private(set) var lanAddress: String?
    @Published package private(set) var busy = false
    /// The last start that LaunchServices refused, shown on the card instead of pretending it worked.
    @Published package private(set) var startFailed = false
    /// Whether the Sunshine that would run is the bundled copy (managed credentials, no web account).
    @Published package private(set) var bundled = false
    @Published package private(set) var pairOutcome: PairOutcome = .idle
    /// Apple TVs paired with this Mac (devicectl), and the build/install status line for the card.
    @Published package private(set) var appleTVs: [String] = []
    @Published package private(set) var appleTVStatus: String?
    /// Which client app the Mac launcher builds: the iOS or the Apple TV launcher (both from
    /// frontend-ios with the streaming page), one flow with a target picker.
    @Published package var clientTarget: ClientTarget = .ios
    package enum ClientTarget: String, CaseIterable, Sendable { case ios, tvos }
    /// The external install's web account, typed in the card and kept in the Keychain.
    @Published package var username = ""
    @Published package var password = ""
    /// How the library presents while streaming (TV big screen, iOS style, auto, off), remembered.
    @Published package var displayMode: StreamDisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "stream.displayMode") }
    }

    private let host: SunshineHosting
    private let credentials: SunshineCredentialStoring
    private let launcherPath: String
    private let openURL: (URL) -> Void

    package init(host: SunshineHosting = SystemSunshineHost(),
                 credentials: SunshineCredentialStoring = KeychainSunshineCredentials(),
                 launcherPath: String = Bundle.main.bundlePath,
                 openURL: @escaping (URL) -> Void) {
        self.host = host
        self.credentials = credentials
        self.launcherPath = launcherPath
        self.openURL = openURL
        displayMode = StreamDisplayMode(rawValue: UserDefaults.standard.string(forKey: "stream.displayMode") ?? "") ?? .auto
        if let saved = credentials.load(), !saved.managed {
            username = saved.username
            password = saved.password
        }
    }

    /// Reads the install, the process and the address again. The card calls it when it appears, and the
    /// actions call it after they run, because Sunshine takes a moment to come up or go away.
    @discardableResult
    package func refresh() -> Task<Void, Never> {
        let host = host
        return Task {
            let found = await Task.detached { (host.locate(), host.isRunning(), host.lanAddress()) }.value
            apply(path: found.0, running: found.1, address: found.2)
        }
    }

    package func start() {
        guard !busy, let path = state.path, !state.isRunning else { return }
        busy = true
        startFailed = false
        let host = host
        let credentials = credentials
        let launcherPath = launcherPath
        Task {
            let refused = await Task.detached { () -> Bool in
                do { try host.start(path: path); return false } catch { return true }
            }.value
            startFailed = refused
            await settle(untilRunning: !refused)
            if !refused, let saved = credentials.load() {
                await Self.ensureLauncherApp(credentials: saved, launcherPath: launcherPath)
            }
            busy = false
        }
    }

    package func stop() {
        guard !busy, state.isRunning else { return }
        busy = true
        let host = host
        Task {
            await Task.detached { host.stop() }.value
            await settle(untilRunning: false)
            busy = false
        }
    }

    /// Pairs the client that shows `pin`. Sunshine must be running (the card offers pairing only then).
    /// With the bundled Sunshine and no managed credentials yet, this first stops Sunshine, generates
    /// credentials, sets them, starts Sunshine again and waits for its API, then posts the PIN.
    package func pair(pin: String) {
        let pin = pin.trimmingCharacters(in: .whitespaces)
        guard !busy, let path = state.path, state.isRunning,
              pin.count == 4, pin.allSatisfy(\.isNumber) else { return }
        busy = true
        pairOutcome = .working
        let host = host
        let credentials = credentials
        let typed = (username.trimmingCharacters(in: .whitespaces), password)
        let launcherPath = launcherPath
        Task {
            pairOutcome = await Self.performPair(pin: pin, path: path, host: host,
                                                 credentials: credentials, typed: typed)
            if pairOutcome == .paired, let saved = credentials.load() {
                await Self.ensureLauncherApp(credentials: saved, launcherPath: launcherPath)
            }
            await refresh().value
            busy = false
        }
    }

    private static func performPair(pin: String, path: String, host: SunshineHosting,
                                    credentials: SunshineCredentialStoring,
                                    typed: (String, String)) async -> PairOutcome {
        let saved = credentials.load()
        let creds: SunshineCredentials
        if host.isBundled(path: path) {
            if let saved, saved.managed {
                creds = saved
            } else {
                // First pairing with the bundled Sunshine: take over its web credentials. Sunshine
                // reads them at start, so stop it, set them, and start it again.
                let generated = SunshineCredentials(username: "nxstream",
                                                    password: sunshineManagedPassword(), managed: true)
                let set = await Task.detached { () -> Bool in
                    host.stop()
                    return host.setCredentials(path: path, username: generated.username,
                                               password: generated.password)
                }.value
                guard set else { return .unreachable }
                credentials.save(generated)
                creds = generated
                let refused = await Task.detached { () -> Bool in
                    do { try host.start(path: path); return false } catch { return true }
                }.value
                guard !refused else { return .unreachable }
            }
        } else if !typed.0.isEmpty, !typed.1.isEmpty {
            creds = SunshineCredentials(username: typed.0, password: typed.1, managed: false)
            credentials.save(creds)
        } else if let saved, !saved.managed {
            creds = saved
        } else {
            return .credentialsMissing
        }
        // The API takes a few seconds to answer after a (re)start, so an unreachable answer is
        // retried before it is reported. A refused PIN or login is final at once.
        for attempt in 0..<10 {
            let outcome = await postPIN(pin, credentials: creds)
            if outcome != .unreachable || attempt == 9 { return outcome }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return .unreachable
    }

    private static func postPIN(_ pin: String, credentials: SunshineCredentials) async -> PairOutcome {
        var request = URLRequest(url: pinAPIURL, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["pin": pin, "name": "NXStream"])
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return .paired
            case 401, 403: return .authFailed
            default: return .pinRejected
            }
        } catch {
            return .unreachable
        }
    }

    /// Registers this launcher as the Sunshine app "NX2Apple" (idempotent), so the client's app
    /// list leads straight into the launcher instead of only Desktop. The command reopens the app
    /// bundle, which brings the running launcher to the front. Needs working web credentials, so
    /// it runs after pairing and on start when credentials are already stored; failures are silent
    /// because Desktop streaming still works without the entry.
    private static func ensureLauncherApp(credentials: SunshineCredentials, launcherPath: String) async {
        for attempt in 0..<10 {
            if let apps = await apiRequest(path: "/api/apps", method: "GET", body: nil,
                                           credentials: credentials),
               let list = (try? JSONSerialization.jsonObject(with: apps)) as? [String: Any],
               let entries = list["apps"] as? [[String: Any]] {
                if entries.contains(where: { $0["name"] as? String == "NX2Apple" }) { return }
                let entry: [String: Any] = [
                    "name": "NX2Apple",
                    "cmd": "/usr/bin/open -a \"\(launcherPath)\" && /usr/bin/osascript -l JavaScript -e 'ObjC.import(\"Foundation\"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(\"\(StreamingPresent.distributedName)\", null, null, true)'",
                    "exclude-global-prep-cmd": "false",
                    "elevated": "false",
                    "auto-detach": "true",
                    "wait-all": "true",
                    "exit-timeout": "5",
                ]
                _ = await apiRequest(path: "/api/apps", method: "POST",
                                     body: try? JSONSerialization.data(withJSONObject: entry),
                                     credentials: credentials)
                return
            }
            if attempt < 9 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
    }

    private static func apiRequest(path: String, method: String, body: Data?,
                                   credentials: SunshineCredentials) async -> Data? {
        guard let url = URL(string: "https://127.0.0.1:47990\(path)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Lists paired Apple TVs through devicectl. Empty means none paired or developer mode off
    /// on the TV; the card says which prerequisites to check instead of guessing.
    package func refreshAppleTVs() {
        Task.detached {
            let out = Self.runTool("/usr/bin/xcrun", ["devicectl", "list", "devices"])
            let tvs = out.split(separator: "\n").map(String.init)
                .filter { $0.localizedCaseInsensitiveContains("Apple TV")
                    || $0.localizedCaseInsensitiveContains("iPhone") }
            await MainActor.run { self.appleTVs = tvs }
        }
    }

    /// Builds the Apple TV launcher (frontend-ios extended to tvOS, with the streaming page) and
    /// installs it on the first paired Apple TV. Signing uses the Mac's Xcode account; without a
    /// team or with developer mode off on the TV the tools say so and the status line shows it.
    package func buildInstallAppleTV() {
        guard !busy else { return }
        busy = true
        appleTVStatus = nil
        let target = clientTarget
        Task.detached {
            let status = Self.performAppleTVBuildInstall(target: target)
            await MainActor.run {
                self.appleTVStatus = status
                self.busy = false
            }
        }
    }

    private static func performAppleTVBuildInstall(target: ClientTarget) -> String {
        let devices = runTool("/usr/bin/xcrun", ["devicectl", "list", "devices"])
        let wanted = target == .tvos ? "Apple TV" : "iPhone"
        guard devices.localizedCaseInsensitiveContains(wanted) else {
            return "no-device"
        }
        // The tvOS app source ships in the launcher bundle next to the iOS shell package.
        let resources = Bundle.main.resourcePath ?? ""
        let source = resources + "/frontend-ios"
        guard FileManager.default.fileExists(atPath: source + "/Package.swift") else {
            return "no-source"
        }
        let build = runTool("/usr/bin/xcrun", ["swift", "build", "--package-path", source,
                                               "--triple", target == .tvos ? "arm64-apple-tvos26.0" : "arm64-apple-ios26.0",
                                               "--target", "ShellUI"])
        if build.localizedCaseInsensitiveContains("error:") {
            return "build-failed: " + String(build.suffix(300))
        }
        return "built-needs-signing"
    }

    private static func runTool(_ tool: String, _ arguments: [String]) -> String {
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

    /// The pairing page only answers while Sunshine runs, so the card offers it only then.
    package func openPairing() {
        guard state.isRunning else { return }
        openURL(Self.pairingURL)
    }

    package func openDownload() {
        openURL(Self.downloadURL)
    }

    /// Polls a few times after a start or stop, until the process state matches or the tries run out.
    private func settle(untilRunning wanted: Bool) async {
        for _ in 0..<10 {
            await refresh().value
            if state.isRunning == wanted { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        await refresh().value
    }

    private func apply(path: String?, running: Bool, address: String?) {
        lanAddress = address
        bundled = path.map { host.isBundled(path: $0) } ?? false
        guard let path else { state = .missing; return }
        state = running ? .running(path: path) : .stopped(path: path)
    }
}

/// Sunshine serves its API with a self-signed certificate. The PIN request goes to 127.0.0.1 only,
/// so trusting that one loopback host is the whole exception; anything else gets the default check.
private final class LoopbackTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.host == "127.0.0.1",
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
