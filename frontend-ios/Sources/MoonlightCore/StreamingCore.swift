import Foundation
import Network
#if canImport(QuartzCore)
import QuartzCore
#endif
#if canImport(Combine)
import Combine
#endif

/// Drives the streaming page: Bonjour discovery, saved and paired hosts, and the
/// pair-and-connect state machine (zhou item 4 TODO(core) contract).
///
/// Persistence keeps the keys the page already used (`streaming.hosts`,
/// `streaming.lastHost`) and adds `streaming.pairedHosts`, all in UserDefaults, so
/// covering installs that keep Documents also keep the host list. Pairing certificates
/// belong in the Keychain with the transport, not here.
@MainActor
public final class StreamingCore: ObservableObject {
    @Published public private(set) var discovery: StreamingDiscovery = .searching
    @Published public private(set) var savedHosts: [StreamingHost] = []
    @Published public private(set) var phase: StreamingPhase = .idle
    /// Exit second-confirmation state for the streaming page (zhou 2).
    @Published public private(set) var exitState: StreamingExitState = .none
    /// Reconnect progress after an unexpected drop, real attempts only (zhou 2).
    @Published public private(set) var reconnectState = StreamingReconnectState()
    /// Manual exit vs unexpected drop, for distinct copy (zhou 2).
    @Published public private(set) var lastDisconnect: StreamingDisconnectKind?
    /// NX2Apple pick or fallback app list once the host reports its apps (kk 1).
    @Published public private(set) var appSelection: StreamingAppSelection?
    /// Latest authoritative server-info from the host (kk 3).
    @Published public private(set) var serverInfo: StreamingServerInfo?
    /// Runtime log lines for the streaming page (discovery/pairing stages).
    @Published public private(set) var runtimeLog = ""
    @Published public var selectedAddress: String? {
        didSet { defaults.set(selectedAddress, forKey: Self.lastHostKey) }
    }

    /// Moonlight settings, persisted; every change rebuilds the
    /// configuration the next connection uses.
    @Published public var settings: StreamingSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                defaults.set(data, forKey: Self.settingsKey)
            }
            let pin = configuration.pairingPin
            configuration = settings.configuration()
            configuration.pairingPin = pin
        }
    }

    public var configuration = StreamingConfiguration()

    private let transport: MoonlightTransport
    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var pinSession: PairingPINSession?
    private var pinTimeoutTask: Task<Void, Never>?
    private var discoveredNames: [String] = []
    /// Bonjour service name -> resolved IP. The service name is the Mac's
    /// display name (spaces/CJK), not a host: using it as address made
    /// URLComponents fail (invalidRequest) before any packet was sent.
    private var resolvedAddresses: [String: String] = [:]
    private var resolving: Set<String> = []

    private static let hostsKey = "streaming.hosts"
    private static let lastHostKey = "streaming.lastHost"
    private static let pairedHostsKey = "streaming.pairedHosts"
    private static let settingsKey = "streaming.settings"

    public init(transport: MoonlightTransport = LimelightTransport(),   // real server-info, pairing, applist/launch and decode/render/audio/input
                defaults: UserDefaults = .standard) {
        StreamingLog.install()   // full runtime log from process start to exit
        self.transport = transport
        self.defaults = defaults
        let loadedSettings = defaults.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(StreamingSettings.self, from: $0) }
            ?? StreamingSettings()
        self.settings = loadedSettings
        self.configuration = loadedSettings.configuration()
        let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        savedHosts = (defaults.stringArray(forKey: Self.hostsKey) ?? []).map {
            StreamingHost(address: $0, isPaired: paired.contains($0))
        }
        selectedAddress = defaults.string(forKey: Self.lastHostKey)
    }

    // MARK: - Discovery

    public func startDiscovery() {
        StreamingLog.record("discovery started (_nvstream._tcp)")
        refreshLog()
        stopDiscovery()
        discovery = discoveredNames.isEmpty ? .searching : .found(discoveredHosts)
        let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .failed(let error):
                    StreamingLog.record("discovery failed: \(error)")
                    self.refreshLog()
                    self.discovery = .failed(String(describing: error))
                case .cancelled: self.discovery = self.discoveredNames.isEmpty ? .none : .found(self.discoveredHosts)
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let services: [(String, NWEndpoint)] = results.compactMap { result in
                if case .service(let name, _, _, _) = result.endpoint { return (name, result.endpoint) }
                return nil
            }
            let names = services.map(\.0)
            Task { @MainActor in
                guard let self else { return }
                self.discoveredNames = Array(Set(names)).sorted()
                StreamingLog.record("discovery found: \(self.discoveredNames.isEmpty ? "(none)" : self.discoveredNames.joined(separator: ", "))")
                self.refreshLog()
                self.refreshOnlineFlags()
                self.discovery = self.discoveredNames.isEmpty ? .none : .found(self.discoveredHosts)
                for (name, endpoint) in services { self.resolve(name: name, endpoint: endpoint) }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stopDiscovery() {
        browser?.cancel()
        browser = nil
    }

    private var discoveredHosts: [StreamingHost] {
        let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        return discoveredNames.map { name in
            let address = resolvedAddresses[name] ?? name
            return StreamingHost(address: address, name: name,
                                 isPaired: paired.contains(address) || paired.contains(name),
                                 isOnline: true)
        }
    }

    /// Resolve a Bonjour service to its IP via a throwaway TCP connection
    /// (Sunshine HTTP port); the remote endpoint of the ready path is the
    /// address serverinfo/pairing must use.
    private func resolve(name: String, endpoint: NWEndpoint) {
        guard resolvedAddresses[name] == nil, !resolving.contains(name) else { return }
        resolving.insert(name)
        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                switch state {
                case .ready:
                    if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint {
                        let address = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                        self.resolvedAddresses[name] = address
                        StreamingLog.record("discovery resolved \(name) -> \(address)")
                        self.refreshLog()
                        self.discovery = .found(self.discoveredHosts)
                        if self.selectedAddress == name { self.selectedAddress = address }
                    }
                    self.resolving.remove(name)
                    connection.cancel()
                case .failed, .cancelled:
                    self.resolving.remove(name)
                    connection.cancel()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func refreshOnlineFlags() {
        let online = Set(discoveredNames)
        savedHosts = savedHosts.map { host in
            var host = host
            host.isOnline = online.contains(host.address)
            return host
        }
    }

    // MARK: - Saved hosts

    public func addHost(address raw: String) {
        let address = raw.trimmingCharacters(in: .whitespaces)
        guard Self.isValidHost(address) else { return }
        if !savedHosts.contains(where: { $0.address == address }) {
            let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
            savedHosts.append(StreamingHost(address: address, isPaired: paired.contains(address),
                                            isOnline: discoveredNames.contains(address)))
            persistSavedHosts()
        }
        selectedAddress = address
        phase = .idle
    }

    public func removeHosts(at offsets: IndexSet) {
        let removed = offsets.map { savedHosts[$0].address }
        // Manual descending removal: remove(atOffsets:) is a SwiftUI extension
        // and MoonlightCore must not import SwiftUI (Foundation only here).
        for index in offsets.sorted(by: >) {
            savedHosts.remove(at: index)
        }
        persistSavedHosts()
        if let selectedAddress, removed.contains(selectedAddress) {
            self.selectedAddress = nil
            phase = .idle
        }
    }

    public func select(address: String) {
        selectedAddress = address
        phase = .idle
    }

    private func persistSavedHosts() {
        defaults.set(savedHosts.map(\.address), forKey: Self.hostsKey)
    }

    public static func isValidHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(" "), host.count <= 253 else { return false }
        return host.allSatisfy { $0.isLetter || $0.isNumber || ".-_:".contains($0) }
    }

    // MARK: - Pair and connect

    /// Begin pairing (or straight connecting when already paired) with the selected host.
    /// Moves phase through pairing(pin) -> connecting -> inLibrary, or failed/coreUnavailable.
    public func startPairing() {
        guard let selectedAddress else { return }
        StreamingLog.record("pair/connect tapped for \(selectedAddress), phase=\(phase)")
        refreshLog()
        // One attempt at a time: a second tap while pairing/connecting must
        // not restart the exchange under the PIN the user is typing.
        switch phase {
        case .pairing, .connecting, .reconnecting, .inLibrary: return
        case .idle, .failed, .disconnected, .coreUnavailable: break
        }
        if !savedHosts.contains(where: { $0.address == selectedAddress }) {
            addHost(address: selectedAddress)
        }
        guard transport.isAvailable else {
            StreamingLog.record("transport unavailable (core not in this build)")
            refreshLog()
            phase = .coreUnavailable
            return
        }
        let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        let connectAddress = resolvedAddresses[selectedAddress] ?? selectedAddress
        let host = StreamingHost(address: connectAddress, name: selectedAddress, isPaired: paired.contains(selectedAddress),
                                 isOnline: discoveredNames.contains(selectedAddress))
        exitState = .none
        lastDisconnect = nil
        appSelection = nil
        if host.isPaired {
            pinSession = nil
            configuration.pairingPin = nil
            phase = .connecting
        } else {
            // Client generates the PIN (kk 2), but it is only shown once the
            // transport has actually dispatched getservercert and the host
            // holds a pending pairing for it (the .pairingPin event). Showing
            // it at tap time let the user type it on the Mac before Sunshine
            // had a pending request, and the Mac rejected a correct PIN.
            // The 120-second lifetime likewise starts at dispatch, not tap.
            if pinSession == nil { pinSession = PairingPINSession() }
            configuration.pairingPin = pinSession?.pin
            pinTimeoutTask?.cancel()
            phase = .connecting
        }
        transport.pairAndConnect(host: host, configuration: configuration) { [weak self] event in
            Task { @MainActor in self?.handle(event, address: selectedAddress) }
        }
    }

    /// The 120-second PIN lifetime runs from getservercert dispatch (when
    /// the PIN becomes typeable on the Mac), and regeneration hides the old
    /// PIN until the restarted exchange dispatches its getservercert.
    private func schedulePINTimeout(pin: String) {
        pinTimeoutTask?.cancel()
        guard let session = pinSession, session.pin == pin else { return }
        let timeout = session.timeoutSeconds
        pinTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self,
                  self.phase == .pairing(pin: pin),
                  var current = self.pinSession, current.pin == pin else { return }
            current.regenerate()
            self.pinSession = current
            self.configuration.pairingPin = current.pin
            self.phase = .connecting
            self.transport.pairingPinRegenerated(current.pin)
        }
    }

    /// Re-reads the log into the published property the page shows: the
    /// persisted file tail (whole story, previous sessions included) with
    /// its path, falling back to the in-memory buffer.
    public func refreshLog() {
        let tail = StreamingLog.fileTail()
        runtimeLog = tail.isEmpty ? StreamingLog.snapshot()
            : "log file: \(StreamingLog.filePath ?? "unavailable")\n" + tail
    }

    public func clearLog() {
        StreamingLog.clear()
        runtimeLog = ""
    }

    private func handle(_ event: StreamingTransportEvent, address: String) {
        StreamingLog.record("event \(event) from \(address)")
        defer { refreshLog() }
        switch event {
        case .serverInfo(let info):
            serverInfo = info
            configuration.apply(serverInfo: info)
            if let paired = info.isPaired, paired { markPaired(address) }
        case .appList(let apps):
            // Default NX2Apple straight into the library, otherwise the list.
            // Desktop is never auto-connected (kk 1).
            appSelection = StreamingAppSelection.select(from: apps)
            if case .fallbackList = appSelection {
                phase = .failed(.appNotFound)
            }
        case .pairingOutcome(let outcome):
            pinTimeoutTask?.cancel()
            if outcome == .paired {
                markPaired(address)
                pinSession = nil
                phase = .connecting
            } else if let failure = outcome.failure {
                // Any terminal pairing failure burns the PIN, not only an
                // explicit rejection: after authFailed/unreachable the host
                // may already have consumed or dropped it, and a retry must
                // never present the same PIN again.
                pinSession?.markRejected()
                phase = .failed(failure)
            }
        case .pairingPin(let pin):
            // Ignore a dispatch event that lands after cancel/failure.
            guard phase == .connecting || phase == .pairing(pin: pin) else { return }
            // getservercert is in flight and the host holds a pending
            // pairing: now the PIN is typeable and its lifetime starts.
            if pinSession?.pin != pin { pinSession = PairingPINSession(pin: pin) }
            configuration.pairingPin = pin
            phase = .pairing(pin: pin)
            schedulePINTimeout(pin: pin)
        case .paired:
            pinTimeoutTask?.cancel()
            pinSession = nil
            markPaired(address)
            phase = .connecting
        case .connecting:
            phase = .connecting
        case .reconnecting:
            phase = .reconnecting
        case .streaming:
            pinTimeoutTask?.cancel()
            reconnectState = StreamingReconnectState()
            markPaired(address)
            phase = .inLibrary
        case .disconnected(let failure):
            // Unexpected drop: offer reconnect with real progress (zhou 2).
            lastDisconnect = .unexpected(failure)
            reconnectState.isReconnecting = false
            phase = .disconnected(failure)
        case .failed(let failure):
            pinTimeoutTask?.cancel()
            // Burn the PIN on every terminal failure (see pairingOutcome).
            // After a successful pairing pinSession is already nil, so the
            // rendererUnavailable stop does not mint a spurious PIN.
            pinSession?.markRejected()
            phase = .failed(failure)
        }
    }

    private func markPaired(_ address: String) {
        var paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        paired.insert(address)
        defaults.set(Array(paired).sorted(), forKey: Self.pairedHostsKey)
        savedHosts = savedHosts.map { host in
            var host = host
            if host.address == address { host.isPaired = true }
            return host
        }
    }

    public func cancel() {
        pinTimeoutTask?.cancel()
        transport.disconnect()
        exitState = .none
        reconnectState = StreamingReconnectState()
        phase = .idle
    }

    /// Ask to leave the stream. While in the library this only arms the second
    /// confirmation (zhou 2), it does not disconnect yet.
    public func requestExit() {
        guard phase == .inLibrary else { disconnect(); return }
        exitState = .awaitingConfirmation
    }

    public func cancelExit() {
        exitState = .none
    }

    public func confirmExit() {
        exitState = .none
        disconnect()
    }

    /// Manual exit: back to the entry page, saved hosts kept, copy distinct
    /// from an unexpected drop and no reconnect offered (zhou 2).
    public func disconnect() {
        pinTimeoutTask?.cancel()
        transport.disconnect()
        exitState = .none
        reconnectState = StreamingReconnectState()
        lastDisconnect = .manualExit
        phase = .idle
    }

    /// App backgrounded (or inactive past the grace timer) while
    /// streaming/connecting: terminate the stream cleanly like
    /// moonlight-ios instead of letting the display link stall while
    /// the receive threads keep queueing frames (decode-queue
    /// overflow / Waiting-for-IDR spam, fatal signal in device logs).
    /// The host app session is NOT quit, so reconnect resumes it.
    public func disconnectForBackground(reason: String) {
        // Only a live stream: pairing/connecting must survive the
        // user switching away to type the PIN on the Mac.
        guard phase == .inLibrary else { return }
        StreamingLog.record("stream stopped: \(reason)")
        pinTimeoutTask?.cancel()
        transport.disconnect(quitHostApp: false)
        exitState = .none
        reconnectState = StreamingReconnectState()
        lastDisconnect = .unexpected(.streamDropped)
        phase = .disconnected(.streamDropped)
        refreshLog()
    }

    /// Reconnect after an unexpected drop. Progress is the real attempt count
    /// and phase stays connecting until the transport reports streaming.
    public func reconnect() {
        guard lastDisconnect?.offersReconnect == true, reconnectState.canRetry,
              selectedAddress != nil else { return }
        let kind = lastDisconnect
        let attempt = reconnectState.attempt + 1
        startPairing()
        // startPairing resets disconnect context, restore it for real progress.
        lastDisconnect = kind
        reconnectState.attempt = attempt
        reconnectState.isReconnecting = true
        if phase == .connecting || phase == .idle { phase = .reconnecting }
    }

    public func sendController(_ state: StreamingControllerState) {
        guard phase == .inLibrary else { return }
        transport.sendController(state)
    }

    /// Hardware decode surface for the streaming page while inLibrary.
    public var streamDisplayLayer: CALayer? { transport.streamDisplayLayer }
    public var streamStatsText: String { transport.streamStatsText }

    /// Normalized touch on the video area; false when the host has no
    /// touch events (page falls back to mouse position + button).
    @discardableResult
    public func sendTouch(eventType: UInt8, pointerId: UInt32,
                          x: Float, y: Float) -> Bool {
        guard phase == .inLibrary else { return false }
        return transport.sendTouch(eventType: eventType, pointerId: pointerId, x: x, y: y)
    }

    public func sendMousePosition(x: Int16, y: Int16,
                                  referenceWidth: Int16, referenceHeight: Int16) {
        guard phase == .inLibrary else { return }
        transport.sendMousePosition(x: x, y: y, referenceWidth: referenceWidth,
                                    referenceHeight: referenceHeight)
    }

    public func sendMouseButton(pressed: Bool) {
        guard phase == .inLibrary else { return }
        transport.sendMouseButton(pressed: pressed)
    }

    public func sendMouseMove(dx: Int16, dy: Int16) {
        guard phase == .inLibrary else { return }
        transport.sendMouseMove(dx: dx, dy: dy)
    }

    public func sendKeyboard(keyCode: Int16, pressed: Bool, modifiers: Int8 = 0) {
        guard phase == .inLibrary else { return }
        transport.sendKeyboard(keyCode: keyCode, pressed: pressed, modifiers: modifiers)
    }
}
