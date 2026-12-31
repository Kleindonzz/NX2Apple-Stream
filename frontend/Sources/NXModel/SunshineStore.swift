import Foundation
import Combine
import NXCore

/// Settings, General, "Streaming": Sunshine on this Mac, started and stopped from the launcher, so the
/// NXStream client on the phone or TV can pair with it and show this Mac (and the game running on it).
/// Pairing is built in: the card takes the PIN the client shows and posts it to Sunshine's local API.
/// For the bundled Sunshine the launcher manages the web credentials itself (the default account
/// sunshine/sunshine, set with `sunshine --creds` while Sunshine is stopped), so the user never sees a web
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
        case noPendingPairing   // no client was waiting for a PIN (not started, or already timed out)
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
    /// Real-state interface for the streaming UI: permissions (Sunshine's own TCC grants,
    /// not queryable from here, so unknown), the paired clients Sunshine reports, and the
    /// session state as far as it can be told. The card observes these; it does not call
    /// Sunshine's API itself.
    @Published package private(set) var permissions = SunshinePermissions()
    @Published package private(set) var pairedClients: [SunshinePairedClient] = []
    /// The paired-client list could not be read (no usable credentials, or Sunshine's API
    /// refused): shown as unavailable, never as "none paired" while a client is paired.
    @Published package private(set) var pairedClientsUnavailable = false
    /// The paired client being removed, and whether the last removal failed.
    @Published package private(set) var removingClientID: String?
    @Published package private(set) var removeClientFailed = false
    @Published package private(set) var sessionState: SunshineSessionState = .offline
    /// Runtime log for the streaming card: launcher-side events (start/stop,
    /// PIN pairing outcome, paired-list reads) plus the tail of Sunshine's
    /// own log, so a pairing failure can be read in Settings directly.
    @Published package private(set) var runtimeLog = ""
    private var logEvents: [String] = []
    /// One paired Apple TV from devicectl's JSON: stable id plus the device's own name
    /// (the plain-text table garbles non-ASCII names and mixes in iPhones).
    package struct AppleTVDevice: Equatable, Sendable, Identifiable {
        package let id: String
        package let name: String
        package init(id: String, name: String) { self.id = id; self.name = name }
    }
    /// Apple TVs paired with this Mac (devicectl, platform tvOS only), the paired iPhones and
    /// iPads for the iOS client target, and the build/install status line for the card.
    @Published package private(set) var appleTVs: [AppleDevice] = []
    @Published package private(set) var iosDevices: [AppleDevice] = []
    @Published package private(set) var appleTVStatus: String?
    /// Which client app the Mac launcher builds: the iOS or the Apple TV launcher (both from
    /// frontend-ios with the streaming page), one flow with a target picker.
    @Published package var clientTarget: ClientTarget = .ios
    package enum ClientTarget: String, CaseIterable, Sendable { case ios, tvos }
    /// The external install's web account, typed in the card and kept in the Keychain.
    @Published package var username = SunshineCredentials.defaultUsername
    @Published package var password = SunshineCredentials.defaultPassword
    /// How the library presents while streaming (TV big screen, iOS style, auto, off), remembered.
    @Published package var displayMode: StreamDisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "stream.displayMode") }
    }

    private let host: SunshineHosting
    private let credentials: SunshineCredentialStoring
    private let launcherPath: String
    private let openURL: (URL) -> Void
    /// The running Sunshine (path and account) the launcher app entry was last registered with,
    /// so refresh does not re-register on every card appearance. Cleared when Sunshine stops,
    /// so a restart registers again.
    private var registeredKey: String?
    private var lastTakeoverAttempt: Date?
    private var pairedListRefreshInFlight = false

    package init(host: SunshineHosting = SystemSunshineHost(),
                 credentials: SunshineCredentialStoring = KeychainSunshineCredentials(),
                 launcherPath: String = Bundle.main.bundlePath,
                 openURL: @escaping (URL) -> Void) {
        self.host = host
        self.credentials = credentials
        self.launcherPath = launcherPath
        self.openURL = openURL
        displayMode = StreamDisplayMode(rawValue: UserDefaults.standard.string(forKey: "stream.displayMode") ?? "") ?? .auto
        if let saved = credentials.load(managed: false) {
            username = saved.username
            password = saved.password
        }
        // Register the launcher entry at launch too, not only when Settings is opened:
        // a client can connect before anyone visits the streaming card.
        _ = refresh()
        startSessionPolling()
    }

    /// Reads the install, the process and the address again. The card calls it when it appears, and the
    /// actions call it after they run, because Sunshine takes a moment to come up or go away.
    package func recordLog(_ message: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        logEvents.append("[\(stamp)] \(message)")
        if logEvents.count > 200 { logEvents.removeFirst(logEvents.count - 200) }
        rebuildRuntimeLog(sunshineTail: nil)
    }

    package func clearLog() {
        logEvents.removeAll()
        rebuildRuntimeLog(sunshineTail: nil)
    }

    private func rebuildRuntimeLog(sunshineTail: String?) {
        var parts = ["== Launcher events =="]
        parts += logEvents.isEmpty ? ["(none yet)"] : logEvents
        if let sunshineTail {
            let tailLines = sunshineTail.split(separator: "\n").suffix(120)
            parts += ["", "== Sunshine log (tail) =="]
            parts += tailLines.isEmpty ? ["(no Sunshine log found)"] : tailLines.map(String.init)
        }
        runtimeLog = parts.joined(separator: "\n")
    }

    /// Re-reads Sunshine's log tail into the runtime log the card shows.
    package func refreshRuntimeLog() {
        Task {
            let tail = await Task.detached { Self.sunshineLogTail() }.value
            rebuildRuntimeLog(sunshineTail: tail)
        }
    }

    @discardableResult
    package func refresh() -> Task<Void, Never> {
        let host = host
        return Task {
            let found = await Task.detached {
                (host.locate(), host.isRunning(), host.lanAddress(), host.runningPath())
            }.value
            // The running copy is the one that counts: an external Sunshine already running
            // must not be reported (or paired with) as the bundled copy just because a bundled
            // copy exists. They share a bundle identifier, so starting one while the other
            // runs only activates the running one.
            let path = found.1 ? (found.3 ?? found.0) : found.0
            apply(path: path, running: found.1, address: found.2)
            permissions = await Task.detached {
                SunshinePermissions.fromLog(Self.sunshineLogTail(), running: found.1,
                                            apiReachable: false)
            }.value
            recordLog("refresh: state=\(state) bundled=\(bundled) lan=\(lanAddress ?? "nil") paired=\(pairedClients.count) pairedUnavailable=\(pairedClientsUnavailable)")
            refreshRuntimeLog()
            registerLauncherAppIfNeeded()
        }
    }

    /// Registers the "NX2Apple" app entry whenever Sunshine is found running with stored
    /// credentials of the matching kind. Registration used to run only from start() and after
    /// pairing in the card, so a Sunshine that was already running (started by hand, or paired
    /// through its web page) never got the entry and the client saw only Desktop/Steam.
    /// Tail of Sunshine's log (bundled copy's isolated HOME first, then the
    /// external install's), the source for real permission detection.
    private nonisolated static func sunshineLogTail() -> String {
        let home = NSHomeDirectory()
        let candidates = [
            home + "/Library/Application Support/NX2Apple/SunshineHome/.config/sunshine/sunshine.log",
            home + "/.config/sunshine/sunshine.log",
        ]
        for path in candidates {
            if let handle = FileHandle(forReadingAtPath: path) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                try? handle.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
                if let data = try? handle.readToEnd(), !data.isEmpty {
                    return String(decoding: data, as: UTF8.self)
                }
            }
        }
        return ""
    }

    private func registerLauncherAppIfNeeded() {
        guard state.isRunning, let path = state.path else {
            registeredKey = nil
            pairedClients = []
            pairedClientsUnavailable = false
            return
        }
        let candidates = credentialCandidates(for: path)
        let host = host
        let credentials = credentials
        if !pairedListRefreshInFlight {
            pairedListRefreshInFlight = true
            Task {
                defer { pairedListRefreshInFlight = false }
                // The running copy may have been started by another launcher copy
                // (translocated /private/var path in the screenshot) or by hand, so
                // the slot isBundled picks is not always the account Sunshine
                // actually holds: try managed and external credentials both
                // before calling the list unavailable (OpenXMB/Solinear keep the
                // host account with the host, not with one launcher copy).
                var found: (SunshineCredentials, Data)?
                var sawAuthFailed = false
                for saved in candidates {
                    switch await Self.apiRequestResult(path: "/api/clients/list", method: "GET",
                                                       body: nil, credentials: saved) {
                    case .ok(let data): found = (saved, data)
                    case .authFailed: sawAuthFailed = true
                    case .unreachable: break
                    }
                    if found != nil { break }
                }
                let sinceLast = lastTakeoverAttempt.map { Date().timeIntervalSince($0) }
                if found == nil, host.isBundled(path: path),
                   SunshineTakeover.shouldAttempt(authFailed: sawAuthFailed,
                                                  streaming: sessionState == .streaming,
                                                  secondsSinceLastAttempt: sinceLast) {
                    // Every stored account was refused by the bundled host:
                    // take it over, as pairing does, then read the list with
                    // the fresh managed credentials. A merely unreachable
                    // API never gets here, so a slow start no longer stops a
                    // healthy host; a failed takeover retries in a minute.
                    lastTakeoverAttempt = Date()
                    recordLog("paired list auth refused by every stored account: taking over bundled Sunshine")
                    if let generated = await Self.takeOverBundled(path: path, host: host,
                                                                  credentials: credentials) {
                        recordLog("takeover restarted Sunshine, reading paired list again")
                        if let data = await Self.apiRequest(path: "/api/clients/list", method: "GET",
                                                            body: nil, credentials: generated) {
                            found = (generated, data)
                        }
                    } else {
                        recordLog("takeover failed: Sunshine did not stop or did not restart")
                    }
                }
                if let found {
                    pairedClients = SunshinePairedClient.list(from: found.1)
                    pairedClientsUnavailable = false
                    permissions = permissions.withLocalNetwork(.granted)
                } else {
                    pairedClientsUnavailable = true
                }
            }
        }
        guard let saved = candidates.first else { return }
        let key = path + "|" + saved.username + "|" + launcherPath
        guard registeredKey != key else { return }
        registeredKey = key
        let launcherPath = launcherPath
        Task {
            // A failed registration must not stay marked done: clear the key so the
            // next refresh retries instead of waiting for a Sunshine restart.
            if await !Self.ensureLauncherApp(credentials: saved, launcherPath: launcherPath),
               registeredKey == key {
                registeredKey = nil
            }
        }
    }

    /// The credentials that match the running copy: managed for a bundled Sunshine
    /// (including one inside another launcher copy), else the typed web account,
    /// else the saved external account.
    private func storedCredentials(for path: String) -> SunshineCredentials? {
        // The bundled copy always runs on the default account: start() sets
        // it before launch and an auth refusal re-sets it, so a stale
        // generated password in the Keychain must not shadow it.
        if host.isBundled(path: path) { return .defaultManaged }
        let user = username.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty, !password.isEmpty {
            return SunshineCredentials(username: user, password: password, managed: false)
        }
        return credentials.load(managed: false)
    }

    /// Every account that could match the running Sunshine, preferred slot first.
    private func credentialCandidates(for path: String) -> [SunshineCredentials] {
        var out: [SunshineCredentials] = []
        if let preferred = storedCredentials(for: path) { out.append(preferred) }
        for managed in [true, false] {
            if let saved = credentials.load(managed: managed),
               !out.contains(where: { $0.username == saved.username && $0.password == saved.password }) {
                out.append(saved)
            }
        }
        return out
    }

    package func start() {
        guard !busy, let path = state.path, !state.isRunning else { return }
        busy = true
        startFailed = false
        let host = host
        let launcherPath = launcherPath
        Task {
            let outcome = await Task.detached { () -> (refused: Bool, credentialsSet: Bool?) in
                // Default account sunshine/sunshine, set while stopped so a
                // copy still holding an older generated password migrates
                // before the phone ever shows a PIN. setCredentials refuses
                // while a Sunshine is already running, so a race with
                // another launcher copy cannot rewrite the account under it.
                var credentialsSet: Bool?
                if host.isBundled(path: path) {
                    credentialsSet = host.setCredentials(
                        path: path,
                        username: SunshineCredentials.defaultUsername,
                        password: SunshineCredentials.defaultPassword)
                }
                do { try host.start(path: path); return (false, credentialsSet) }
                catch { return (true, credentialsSet) }
            }.value
            let refused = outcome.refused
            if host.isBundled(path: path) { credentials.save(.defaultManaged) }
            startFailed = refused
            recordLog("start Sunshine path=\(path) refused=\(refused) credentialsSet=\(outcome.credentialsSet.map(String.init(describing:)) ?? "n/a")")
            await settle(untilRunning: !refused)
            if !refused {
                if let saved = storedCredentials(for: path) {
                    await Self.ensureLauncherApp(credentials: saved, launcherPath: launcherPath)
                }
            }
            busy = false
        }
    }

    package func stop() {
        guard !busy, state.isRunning else { return }
        busy = true
        let host = host
        Task {
            let stopped = await Task.detached { host.stop() }.value
            recordLog("stop Sunshine stopped=\(stopped)")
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
            recordLog("PIN pairing submitted (bundled=\(bundled))")
            pairOutcome = await Self.performPair(pin: pin, path: path, host: host,
                                                 credentials: credentials, typed: typed)
            recordLog("PIN pairing outcome: \(pairOutcome)")
            if pairOutcome == .paired,
               let saved = storedCredentials(for: path) {
                await Self.cleanupStaleDuplicates(credentials: saved)
                await Self.ensureLauncherApp(credentials: saved, launcherPath: launcherPath)
            }
            await refresh().value
            busy = false
        }
    }

    private static func performPair(pin: String, path: String, host: SunshineHosting,
                                    credentials: SunshineCredentialStoring,
                                    typed: (String, String)) async -> PairOutcome {
        let bundled = host.isBundled(path: path)
        var creds: SunshineCredentials
        if bundled {
            creds = .defaultManaged
        } else if !typed.0.isEmpty, !typed.1.isEmpty {
            creds = SunshineCredentials(username: typed.0, password: typed.1, managed: false)
            credentials.save(creds)
        } else if let saved = credentials.load(managed: false) {
            creds = saved
        } else {
            return .credentialsMissing
        }
        var outcome = await postPINWithRetries(pin, credentials: creds)
        if outcome == .authFailed, bundled {
            // The stored managed password no longer matches Sunshine (its config was reset, or
            // the Keychain item outlived the state it belonged to). Regenerate once and retry
            // the same PIN instead of failing every pairing from now on.
            if let generated = await takeOverBundled(path: path, host: host,
                                                     credentials: credentials) {
                creds = generated
                outcome = await postPINWithRetries(pin, credentials: creds)
            }
        }
        return outcome
    }

    /// Generates managed credentials for the bundled Sunshine, sets them while it is stopped
    /// (it reads them at start), saves them in the managed Keychain slot and starts it again.
    /// The bundled copy runs with its own HOME, so this never touches an external install's
    /// account or config.
    private static func takeOverBundled(path: String, host: SunshineHosting,
                                        credentials: SunshineCredentialStoring) async -> SunshineCredentials? {
        let generated = SunshineCredentials.defaultManaged
        let set = await Task.detached { () -> Bool in
            // Credentials are only written once the old process is really
            // gone. Writing them under a still-running host (stop used to
            // send one SIGTERM and not check) left the running host on its
            // old account while the launcher believed the new one, and the
            // paired list stayed unreadable with no retry.
            guard host.stop() else { return false }
            return host.setCredentials(path: path, username: generated.username,
                                       password: generated.password)
        }.value
        guard set else { return nil }
        credentials.save(generated)
        let refused = await Task.detached { () -> Bool in
            do { try host.start(path: path); return false } catch { return true }
        }.value
        return refused ? nil : generated
    }

    private static func postPINWithRetries(_ pin: String,
                                           credentials: SunshineCredentials) async -> PairOutcome {
        // The API takes a few seconds to answer after a (re)start, so an unreachable answer is
        // retried before it is reported. A refused PIN or login is final at once.
        for attempt in 0..<10 {
            let outcome = await postPIN(pin, credentials: credentials)
            if outcome != .unreachable || attempt == 9 { return outcome }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return .unreachable
    }

    private static func postPIN(_ pin: String, credentials: SunshineCredentials) async -> PairOutcome {
        // Current Sunshine wants the pending pairing request named: GET /api/pin lists them.
        // The client shows its PIN before its pairing session necessarily reaches Sunshine
        // (it fetches server-info and loads its identity first), so wait for the session to
        // appear instead of refusing at once, and pick this launcher's newest session, not
        // whatever stale attempt happens to be first. Older builds answer 404 on the GET
        // and take the PIN alone, so never seeing a list falls back to that.
        var body: [String: Any] = ["pin": pin, "name": "NXStream"]
        var sawPendingList = false
        var selected: SunshinePendingPairing?
        var pendingList: [SunshinePendingPairing] = []
        for attempt in 0..<20 {
            if let pending = await apiRequest(path: "/api/pin", method: "GET", body: nil,
                                              credentials: credentials) {
                sawPendingList = true
                pendingList = SunshinePendingPairing.list(from: pending)
                if let pick = SunshinePendingPairing.select(from: pendingList) {
                    selected = pick
                    break
                }
            }
            if attempt < 19 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        if let selected {
            body["pairing_id"] = selected.id
            if !selected.name.isEmpty { body["name"] = selected.name }
            // Cancel the launcher clients' other pending sessions: Sunshine
            // holds each for five minutes, and a stale one is what a later
            // PIN used to land on. Only our own clients' sessions, never a
            // foreign Moonlight client's.
            for stale in pendingList where stale.id != selected.id
                && (stale.name == "NX2Apple-iPhone" || stale.name == "NX2Apple-AppleTV"
                    || (!selected.normalizedAddress.isEmpty
                        && stale.normalizedAddress == selected.normalizedAddress)) {
                _ = await apiRequest(path: "/api/pin", method: "DELETE",
                                     body: try? JSONSerialization.data(
                                        withJSONObject: ["pairing_id": stale.id]),
                                     credentials: credentials)
            }
        } else if sawPendingList {
            return .noPendingPairing   // Sunshine answered: nobody is waiting for this PIN
        }
        // Sunshine holds the POST open until the Moonlight handshake finishes or its
        // ping_timeout passes, so the request must outlast that, not cut it at 30s.
        var request = URLRequest(url: pinAPIURL, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200:
                // A wrong or expired PIN is also a 200, with {"status": false}: the body
                // decides, not the status code.
                if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let status = json["status"] {
                    if let flag = status as? Bool { return flag ? .paired : .pinRejected }
                    if let text = status as? String { return text == "true" ? .paired : .pinRejected }
                }
                return .paired
            case 401, 403: return .authFailed
            default: return .pinRejected
            }
        } catch {
            return .unreachable
        }
    }

    /// Drops older same-name pairings after a device pairs again, so the
    /// paired list does not pile up dead certificates (the three NXStream
    /// entries). Ported from Solinear (v7ren/solinear, GPL-3.0)
    /// `stale_duplicates` + unpair loop in apollo.rs. Best effort.
    private static func cleanupStaleDuplicates(credentials: SunshineCredentials) async {
        guard let data = await apiRequest(path: "/api/clients/list", method: "GET",
                                          body: nil, credentials: credentials) else { return }
        for stale in SunshinePairedClient.staleDuplicates(in: SunshinePairedClient.list(from: data)) {
            _ = await apiRequest(path: "/api/clients/unpair", method: "POST",
                                 body: try? JSONSerialization.data(withJSONObject: ["uuid": stale.id]),
                                 credentials: credentials)
        }
    }

    /// Registers this launcher as the Sunshine app "NX2Apple" (idempotent), so the client's app
    /// list leads straight into the launcher instead of only Desktop. Needs working web
    /// credentials, so it runs when Sunshine is found running and after pairing. The save is
    /// verified by its response: a refused save is retried, not silently dropped.
    @discardableResult
    private static func ensureLauncherApp(credentials: SunshineCredentials,
                                          launcherPath: String) async -> Bool {
        for attempt in 0..<10 {
            if let apps = await apiRequest(path: "/api/apps", method: "GET", body: nil,
                                           credentials: credentials),
               let list = (try? JSONSerialization.jsonObject(with: apps)) as? [String: Any],
               let entries = list["apps"] as? [[String: Any]] {
                guard let entry = SunshineApps.registration(existing: entries,
                                                            launcherPath: launcherPath) else {
                    return true   // already registered with the current command
                }
                if await apiRequest(path: "/api/apps", method: "POST",
                                    body: try? JSONSerialization.data(withJSONObject: entry),
                                    credentials: credentials) != nil,
                   let after = await apiRequest(path: "/api/apps", method: "GET", body: nil,
                                                credentials: credentials),
                   let list = (try? JSONSerialization.jsonObject(with: after)) as? [String: Any],
                   let entries = list["apps"] as? [[String: Any]],
                   SunshineApps.registration(existing: entries, launcherPath: launcherPath) == nil {
                    return true   // verified in Sunshine's own list, not just a 200
                }
            }
            if attempt < 9 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        return false
    }

    /// Lists paired devices through devicectl's JSON output, split by platform, so the Apple TV
    /// page offers Apple TVs only and names come through as structured fields instead of raw
    /// table lines. Empty means none paired or developer mode off on the TV; the card says
    /// which prerequisites to check instead of guessing.
    package func refreshAppleTVs() {
        Task.detached {
            let devices = DeviceTools.pairedDevices()
            await MainActor.run {
                self.appleTVs = devices.filter { $0.platform == "tvOS" }
                self.iosDevices = devices.filter { $0.platform == "iOS" }
            }
        }
    }

    /// Apple TVs only, from devicectl JSON (platform tvOS), names as the device reports
    /// them. iPhones and other platforms never enter the Apple TV list.
    package nonisolated static func parseAppleTVs(_ data: Data) -> [AppleTVDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else { return [] }
        return devices.compactMap { device in
            let hw = device["hardwareProperties"] as? [String: Any] ?? [:]
            let props = device["deviceProperties"] as? [String: Any] ?? [:]
            let platform = (hw["platform"] as? String ?? "").lowercased()
            let deviceType = (hw["deviceType"] as? String ?? "").lowercased()
            guard platform.contains("tvos") || deviceType.contains("appletv") || deviceType.contains("apple tv")
            else { return nil }
            let id = (hw["udid"] as? String) ?? (device["identifier"] as? String) ?? ""
            let name = (props["name"] as? String) ?? ""
            guard !id.isEmpty else { return nil }
            return AppleTVDevice(id: id, name: name.isEmpty ? "Apple TV" : name)
        }
    }

    /// Builds the launcher for the chosen client target and installs it on the device the page
    /// selected (`deviceID`); only when none was picked does it fall back to the first device
    /// of the target's list. Signing uses the Mac's Xcode account; without a team or with
    /// developer mode off on the TV the tools say so and the status line shows it.
    package func buildInstallAppleTV(deviceID selectedDeviceID: String? = nil) {
        guard !busy else { return }
        busy = true
        appleTVStatus = nil
        let target = clientTarget
        // The page's selection wins; only fall back to the first device when none was picked.
        let deviceID = selectedDeviceID ?? (target == .tvos ? appleTVs.first?.id : iosDevices.first?.id)
        Task.detached {
            let status = Self.performAppleTVBuildInstall(target: target, deviceID: deviceID)
            await MainActor.run {
                self.appleTVStatus = status
                self.busy = false
            }
        }
    }

    private nonisolated static func performAppleTVBuildInstall(target: ClientTarget, deviceID: String?) -> String {
        let platform = target == .tvos ? "tvOS" : "iOS"
        guard let deviceID,
              DeviceTools.pairedDevices().contains(where: { $0.id == deviceID && $0.platform == platform }) else {
            return "no-device"
        }
        let resources = Bundle.main.resourcePath ?? ""
        let source = resources + "/frontend-ios"
        guard FileManager.default.fileExists(atPath: source + "/Package.swift") else {
            return "no-source"
        }
        // Signing team: the one picked for iOS installs, else the first team
        // Xcode/the keychain knows (DeviceTools.teams, as the install card).
        let picked = UserDefaults.standard.string(forKey: "signingTeam") ?? ""
        let team = picked.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
            ? picked : (DeviceTools.teams().first?.id ?? "")
        guard !team.isEmpty else { return "sign-failed: no Xcode signing team on this Mac" }
        guard let xcodegen = ["/opt/homebrew/bin/xcodegen", "/usr/local/bin/xcodegen",
                              resources + "/xcodegen"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { return "sign-failed: xcodegen not found" }

        // Work on a copy: the bundle copy is read-only/translocated, and the
        // Moonlight deps fetch + SwiftPM build write into the package.
        let fm = FileManager.default
        let work = NSHomeDirectory() + "/Library/Application Support/NX2Apple/ClientBuild"
        let pkg = work + "/frontend-ios"
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        _ = runTool("/usr/bin/rsync", ["-a", "--delete", "--exclude", ".build",
                                       source + "/", pkg + "/"])
        guard fm.fileExists(atPath: pkg + "/Package.swift") else {
            return "build-failed: could not copy frontend-ios"
        }
        let deps = runTool("/usr/bin/python3", [pkg + "/tools/fetch_moonlight_deps.py"])
        if deps.localizedCaseInsensitiveContains("error") && !fm.fileExists(
            atPath: pkg + "/Vendor/OpenSSL/libcrypto.xcframework") {
            return "build-failed: " + String(deps.suffix(300))
        }
        // Minimal app project around the shell package (the DmShellTV target
        // of Shell/project-shell.yml, without the iOS game frameworks: no
        // game is built and no game data is transferred).
        let isTV = target == .tvos
        let appName = isTV ? "DmShellTV" : "DmShell"
        let yml = """
        name: \(appName)
        options:
          deploymentTarget:
            \(isTV ? "tvOS" : "iOS"): "26.0"
        packages:
          ShellUI:
            path: \(pkg)
        targets:
          \(appName):
            type: application
            platform: \(isTV ? "tvOS" : "iOS")
            sources:
              - path: \(pkg)/Shell/\(isTV ? "AppTV" : "App")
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
              PRODUCT_BUNDLE_IDENTIFIER: org.nxnative.shell\(isTV ? ".tv" : "")
              PRODUCT_NAME: \(appName)
              MARKETING_VERSION: "1.0"
              CURRENT_PROJECT_VERSION: "1.0"
              DEVELOPMENT_TEAM: \(team)
              CODE_SIGN_STYLE: Automatic
              TARGETED_DEVICE_FAMILY: "\(isTV ? "3" : "1,2")"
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
        let gen = runTool(xcodegen, ["generate", "--spec", work + "/project.yml",
                                     "--project", work])
        guard fm.fileExists(atPath: work + "/\(appName).xcodeproj/project.pbxproj") else {
            return "build-failed: " + String(gen.suffix(300))
        }
        // Sign with the Xcode team and let Xcode provision the device, the
        // same flags the iOS shell install uses (ShellInstall.buildCommand).
        func build(bundleID: String) -> String {
            runTool("/usr/bin/xcrun", ["xcodebuild", "-project", work + "/\(appName).xcodeproj",
                                       "-scheme", appName, "-configuration", "Release",
                                       "-destination", "id=\(deviceID)",
                                       "-derivedDataPath", work + "/dd",
                                       "-allowProvisioningUpdates",
                                       "-allowProvisioningDeviceRegistration",
                                       "DEVELOPMENT_TEAM=\(team)",
                                       "PRODUCT_BUNDLE_IDENTIFIER=\(bundleID)", "build"])
        }
        var bundleID = "org.nxnative.shell" + (isTV ? ".tv" : "")
        var output = build(bundleID: bundleID)
        if output.localizedCaseInsensitiveContains("error:") {
            // Identifier registered to another team: retry under this team's
            // variant, as the iOS install does.
            let variant = "org.nxnative.shell.\(team.lowercased())" + (isTV ? ".tv" : "")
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
        let app = work + "/dd/Build/Products/Release-\(isTV ? "appletvos" : "iphoneos")/\(appName).app"
        guard fm.fileExists(atPath: app) else {
            return "sign-failed: signed app not found at \(app)"
        }
        let install = runTool("/usr/bin/xcrun", ShellInstall.installCommand(
            xcrun: "xcrun", device: deviceID, app: app).dropFirst().map { $0 })
        if install.localizedCaseInsensitiveContains("error") {
            return "install-failed: " + String(install.suffix(300))
        }
        return "installed"
    }

    private nonisolated static func runTool(_ tool: String, _ arguments: [String]) -> String {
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
    /// Removes one paired client (POST /api/clients/unpair) and reloads the list.
    package func removePairedClient(_ client: SunshinePairedClient) {
        guard removingClientID == nil, state.isRunning, let path = state.path,
              let saved = storedCredentials(for: path) else { removeClientFailed = true; return }
        removingClientID = client.id
        removeClientFailed = false
        Task {
            let body = try? JSONSerialization.data(withJSONObject: ["uuid": client.id])
            let ok = await Self.apiRequest(path: "/api/clients/unpair", method: "POST",
                                           body: body, credentials: saved) != nil
            if ok {
                if let data = await Self.apiRequest(path: "/api/clients/list", method: "GET",
                                                    body: nil, credentials: saved) {
                    pairedClients = SunshinePairedClient.list(from: data)
                    pairedClientsUnavailable = false
                }
            } else {
                removeClientFailed = true
            }
            removingClientID = nil
        }
    }

    package func openPermissionSettings() {
        openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    package func openPairing() {
        guard state.isRunning else { return }
        openURL(Self.pairingURL)
    }

    package func openDownload() {
        openURL(Self.downloadURL)
    }

    /// Watches for a client session while Sunshine runs. The Sunshine app
    /// command posts StreamingPresent only on a fresh launch of the
    /// "NX2Apple" entry; a resume (or any other app) never runs it, so the
    /// launcher stayed windowed behind the stream. Polling /serverinfo on
    /// loopback catches every session start: on the transition to
    /// streaming the launcher presents itself (library, full screen)
    /// exactly as the app command would. Session end only updates the
    /// state and log, and posts StreamingPresent.endedNotification so a
    /// window that entered full screen for the stream exits it again.
    private func startSessionPolling() {
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollSessionOnce()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func pollSessionOnce() async {
        guard state.isRunning else { return }
        guard let info = await Self.fetchServerInfo() else { return }
        if info.isStreaming {
            guard sessionState != .streaming else { return }
            sessionState = .streaming
            recordLog("streaming session started (state=\(info.state ?? "nil") currentgame=\(info.currentGame ?? "nil")): presenting launcher full screen")
            NotificationCenter.default.post(name: StreamingPresent.notification, object: nil)
        } else if sessionState == .streaming {
            sessionState = .available
            recordLog("streaming session ended: leaving full screen")
            NotificationCenter.default.post(name: StreamingPresent.endedNotification, object: nil)
        }
    }

    /// GameStream serverinfo over loopback HTTP (the pairing port, no
    /// credentials): state/currentgame say whether a client is streaming.
    private static func fetchServerInfo() async -> SunshineServerInfo? {
        guard let url = URL(string: "http://127.0.0.1:47989/serverinfo?uniqueid=nx2apple-launcher")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return SunshineServerInfo.parse(data)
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
        // A refresh during a live session must not flip streaming back to
        // available: the poll owns that transition, and flipping would
        // re-present (full screen) on every card refresh.
        sessionState = running ? (sessionState == .streaming ? .streaming : .available) : .offline
        guard let path else { state = .missing; return }
        state = running ? .running(path: path) : .stopped(path: path)
    }
}
