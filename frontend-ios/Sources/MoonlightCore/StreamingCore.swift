import Foundation
import Network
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
    @Published public var selectedAddress: String? {
        didSet { defaults.set(selectedAddress, forKey: Self.lastHostKey) }
    }

    public var configuration = StreamingConfiguration()

    private let transport: MoonlightTransport
    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var pinSession: PairingPINSession?
    private var pinTimeoutTask: Task<Void, Never>?
    private var discoveredNames: [String] = []

    private static let hostsKey = "streaming.hosts"
    private static let lastHostKey = "streaming.lastHost"
    private static let pairedHostsKey = "streaming.pairedHosts"

    public init(transport: MoonlightTransport = LimelightTransport(),   // real server-info and pairing exchange; stops at rendererUnavailable until applist/video land
                defaults: UserDefaults = .standard) {
        self.transport = transport
        self.defaults = defaults
        let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        savedHosts = (defaults.stringArray(forKey: Self.hostsKey) ?? []).map {
            StreamingHost(address: $0, isPaired: paired.contains($0))
        }
        selectedAddress = defaults.string(forKey: Self.lastHostKey)
    }

    // MARK: - Discovery

    public func startDiscovery() {
        stopDiscovery()
        discovery = discoveredNames.isEmpty ? .searching : .found(discoveredHosts)
        let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .failed(let error): self.discovery = .failed(String(describing: error))
                case .cancelled: self.discovery = self.discoveredNames.isEmpty ? .none : .found(self.discoveredHosts)
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }
            Task { @MainActor in
                guard let self else { return }
                self.discoveredNames = Array(Set(names)).sorted()
                self.refreshOnlineFlags()
                self.discovery = self.discoveredNames.isEmpty ? .none : .found(self.discoveredHosts)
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
        return discoveredNames.map {
            StreamingHost(address: $0, isPaired: paired.contains($0), isOnline: true)
        }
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
        if !savedHosts.contains(where: { $0.address == selectedAddress }) {
            addHost(address: selectedAddress)
        }
        guard transport.isAvailable else {
            phase = .coreUnavailable
            return
        }
        let paired = Set(defaults.stringArray(forKey: Self.pairedHostsKey) ?? [])
        let host = StreamingHost(address: selectedAddress, isPaired: paired.contains(selectedAddress),
                                 isOnline: discoveredNames.contains(selectedAddress))
        exitState = .none
        lastDisconnect = nil
        appSelection = nil
        if host.isPaired {
            pinSession = nil
            configuration.pairingPin = nil
            phase = .connecting
        } else {
            // Client generates the PIN and holds the waiting state (kk 2). A
            // rejected PIN is never retried: markRejected already minted a new one.
            if pinSession == nil { pinSession = PairingPINSession() }
            configuration.pairingPin = pinSession?.pin
            phase = .pairing(pin: pinSession?.pin ?? "")
            schedulePINTimeout(address: selectedAddress)
        }
        transport.pairAndConnect(host: host, configuration: configuration) { [weak self] event in
            Task { @MainActor in self?.handle(event, address: selectedAddress) }
        }
    }

    private func schedulePINTimeout(address: String) {
        pinTimeoutTask?.cancel()
        guard let session = pinSession else { return }
        let timeout = session.timeoutSeconds
        pinTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self,
                  case .pairing = self.phase, var current = self.pinSession else { return }
            current.regenerate()
            self.pinSession = current
            self.configuration.pairingPin = current.pin
            self.phase = .pairing(pin: current.pin)
            self.transport.pairingPinRegenerated(current.pin)
            self.schedulePINTimeout(address: address)
        }
    }

    private func handle(_ event: StreamingTransportEvent, address: String) {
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
                if outcome == .pinRejected { pinSession?.markRejected() }
                phase = .failed(failure)
            }
        case .pairingPin(let pin):
            phase = .pairing(pin: pin)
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
            if failure == .pairingRejected { pinSession?.markRejected() }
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

    /// Reconnect after an unexpected drop. Progress is the real attempt count
    /// and phase stays connecting until the transport reports streaming.
    public func reconnect() {
        guard lastDisconnect?.offersReconnect == true, reconnectState.canRetry,
              selectedAddress != nil else { return }
        let kind = lastDisconnect
        let attempt = reconnectState.attempt + 1
        phase = .connecting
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
}
