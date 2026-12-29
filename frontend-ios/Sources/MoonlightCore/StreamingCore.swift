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
    @Published public var selectedAddress: String? {
        didSet { defaults.set(selectedAddress, forKey: Self.lastHostKey) }
    }

    public var configuration = StreamingConfiguration()

    private let transport: MoonlightTransport
    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var discoveredNames: [String] = []

    private static let hostsKey = "streaming.hosts"
    private static let lastHostKey = "streaming.lastHost"
    private static let pairedHostsKey = "streaming.pairedHosts"

    public init(transport: MoonlightTransport = UnavailableMoonlightTransport(),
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
        savedHosts.remove(atOffsets: offsets)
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
        phase = host.isPaired ? .connecting : .pairing(pin: "")
        transport.pairAndConnect(host: host, configuration: configuration) { [weak self] event in
            Task { @MainActor in self?.handle(event, address: selectedAddress) }
        }
    }

    private func handle(_ event: StreamingTransportEvent, address: String) {
        switch event {
        case .pairingPin(let pin):
            phase = .pairing(pin: pin)
        case .paired:
            markPaired(address)
            phase = .connecting
        case .connecting:
            phase = .connecting
        case .reconnecting:
            phase = .reconnecting
        case .streaming:
            markPaired(address)
            phase = .inLibrary
        case .disconnected(let failure):
            phase = .disconnected(failure)
        case .failed(let failure):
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
        transport.disconnect()
        phase = .idle
    }

    public func disconnect() {
        transport.disconnect()
        phase = .idle
    }

    public func sendController(_ state: StreamingControllerState) {
        guard phase == .inLibrary else { return }
        transport.sendController(state)
    }
}
