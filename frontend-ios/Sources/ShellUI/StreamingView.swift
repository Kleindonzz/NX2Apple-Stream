import SwiftUI
import Network

/// Streaming page: find or add the Mac running NX2Apple-Stream, pair with it, then connect
/// straight into its launcher library. Discovery uses Bonjour for the Moonlight/Sunshine
/// service (_nvstream._tcp); hosts can also be added by address and are remembered.
///
/// Interface states (zhou, item 4): host discovery (searching / found / none), saved hosts,
/// pairing (PIN shown here, typed on the Mac), connecting, connected into the library, and
/// failure with a retry. The state machine below is the UI contract for the Moonlight core.
///
/// Not yet wired: the Moonlight protocol itself (pairing handshake, RTSP, video decode and
/// rendering) lives in NXStream's Limelight/moonlight-common code (GPL-3.0). Bringing it into
/// frontend-ios makes the whole iOS/tvOS app GPL-3.0 when distributed; until that integration
/// lands, connecting ends in the explicit core-unavailable state instead of pretending to
/// stream. Use NXStream meanwhile: it auto-opens the NX2Apple launcher app on the Mac.
/// TODO(core): drive `phase` from the Moonlight client (discovering/pairing with the real PIN/
/// connecting/streaming/disconnected with a reason) and mark paired hosts from its host list.
public struct StreamingView: View {
    /// Where the selected host is in the pair-and-connect flow.
    private enum Phase: Equatable {
        case idle            // a host is selected, nothing started
        case pairing         // PIN on screen, waiting for the Mac to accept it
        case connecting      // paired, opening the stream into the library
        case inLibrary       // streaming the Mac launcher library
        case failed(String)  // reason shown to the player, retry offered
        case coreUnavailable // Moonlight core not integrated yet (current reality)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var savedHosts: [String] = UserDefaults.standard.stringArray(forKey: "streaming.hosts") ?? []
    @State private var discovered: [String] = []
    @State private var searching = true
    @State private var newHost = ""
    @State private var selected: String? = UserDefaults.standard.string(forKey: "streaming.lastHost")
    @State private var phase: Phase = .idle
    private let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: nil), using: .tcp)

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                discoverySection
                if !savedHosts.isEmpty { savedSection }
                manualSection
                if let selected { connectionSection(selected) }
            }
            .navigationTitle(ShellStrings.text("Streaming"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ShellStrings.text("Close")) { dismiss() }
                }
            }
        }
        .onAppear { startDiscovery() }
        .onDisappear { browser.cancel() }
    }

    // MARK: - Host discovery

    private var discoverySection: some View {
        Section {
            if discovered.isEmpty {
                HStack(spacing: 10) {
                    if searching { ProgressView() }
                    Text(ShellStrings.text("No Mac found yet. Make sure streaming is on in NX2Apple on the Mac and both devices share the same network, or add the address below."))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(discovered, id: \.self) { host in
                hostRow(host, badge: ShellStrings.text("Found on this network"))
            }
        } header: {
            HStack {
                Text(ShellStrings.text("Mac hosts"))
                if searching && !discovered.isEmpty { ProgressView().controlSize(.small) }
            }
        }
    }

    private var savedSection: some View {
        Section(ShellStrings.text("Saved hosts")) {
            ForEach(savedHosts, id: \.self) { host in
                hostRow(host, badge: discovered.contains(host)
                        ? ShellStrings.text("Online")
                        : ShellStrings.text("Not seen on this network"))
            }
            .onDelete(perform: removeHosts)
        }
    }

    private var manualSection: some View {
        Section(ShellStrings.text("Add by address")) {
            HStack {
                TextField(ShellStrings.text("Mac address on this network, like 192.168.1.10"), text: $newHost)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                Button(ShellStrings.text("Add")) { addHost() }
                    .disabled(!isValidHost(newHost))
            }
            if !newHost.isEmpty && !isValidHost(newHost) {
                Text(ShellStrings.text("That does not look like an address or host name."))
                    .foregroundStyle(.orange)
            }
        }
    }

    private func hostRow(_ host: String, badge: String) -> some View {
        Button {
            selected = host
            phase = .idle
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                VStack(alignment: .leading, spacing: 2) {
                    Text(host)
                    Text(badge).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected == host {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(host)
        .accessibilityValue(badge)
    }

    // MARK: - Pair and connect

    private func connectionSection(_ host: String) -> some View {
        Section(ShellStrings.text("Connect")) {
            stepsRow
            phaseContent(host)
        }
    }

    /// Discover, pair, connect, library: the four steps, lit up to the current phase.
    private var stepsRow: some View {
        HStack(spacing: 6) {
            step(ShellStrings.text("Find"), done: true, active: phase == .idle)
            stepDivider
            step(ShellStrings.text("Pair"), done: isPastPairing, active: phase == .pairing)
            stepDivider
            step(ShellStrings.text("Connect"), done: phase == .inLibrary, active: phase == .connecting)
            stepDivider
            step(ShellStrings.text("Library"), done: false, active: phase == .inLibrary)
        }
        .font(.caption)
    }

    private var isPastPairing: Bool { phase == .connecting || phase == .inLibrary }

    private func step(_ title: String, done: Bool, active: Bool) -> some View {
        Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(done ? .green : (active ? .primary : .secondary))
            .fontWeight(active ? .semibold : .regular)
    }

    private var stepDivider: some View {
        Rectangle().fill(Color.secondary.opacity(0.35)).frame(height: 1)
    }

    @ViewBuilder
    private func phaseContent(_ host: String) -> some View {
        switch phase {
        case .idle:
            Text(ShellStrings.text("Pairing shows a PIN here. Type it on the Mac under Settings, Streaming, and the stream opens straight into the launcher library."))
                .foregroundStyle(.secondary)
            Button(ShellStrings.text("Pair and open the library")) { startPairing(host) }
        case .pairing:
            // TODO(core): replace the placeholder PIN with the one the Moonlight client generates.
            VStack(spacing: 8) {
                Text(ShellStrings.text("Type this PIN on the Mac"))
                    .foregroundStyle(.secondary)
                Text("----")
                    .font(.system(.largeTitle, design: .monospaced).bold())
                    .accessibilityLabel(ShellStrings.text("PIN not available yet"))
                HStack(spacing: 8) {
                    ProgressView()
                    Text(ShellStrings.text("Waiting for the Mac to accept the PIN"))
                }
            }
            .frame(maxWidth: .infinity)
            Button(ShellStrings.text("Cancel"), role: .cancel) { phase = .idle }
        case .connecting:
            HStack(spacing: 8) {
                ProgressView()
                Text(ShellStrings.text("Connecting to the Mac library"))
            }
            Button(ShellStrings.text("Cancel"), role: .cancel) { phase = .idle }
        case .inLibrary:
            Label(ShellStrings.text("Streaming the Mac library"), systemImage: "tv.and.mediabox")
                .foregroundStyle(.green)
            Button(ShellStrings.text("Disconnect"), role: .destructive) { phase = .idle }
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button(ShellStrings.text("Try again")) { startPairing(host) }
        case .coreUnavailable:
            Label(ShellStrings.text("The Moonlight core is not inside this launcher yet, so pairing cannot start here."), systemImage: "wrench.and.screwdriver")
                .foregroundStyle(.orange)
            Text(ShellStrings.text("Use NXStream for now. It pairs with the same Mac and opens straight into the launcher library."))
                .foregroundStyle(.secondary)
            Button(ShellStrings.text("Back")) { phase = .idle }
        }
    }

    private func startPairing(_ host: String) {
        UserDefaults.standard.set(host, forKey: "streaming.lastHost")
        if !savedHosts.contains(host) {
            savedHosts.append(host)
            UserDefaults.standard.set(savedHosts, forKey: "streaming.hosts")
        }
        // TODO(core): begin Moonlight pairing here and move through .pairing (real PIN),
        // .connecting and .inLibrary, or .failed with the client's reason.
        phase = .coreUnavailable
    }

    // MARK: - Hosts

    private func isValidHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(" "), host.count <= 253 else { return false }
        return host.allSatisfy { $0.isLetter || $0.isNumber || ".-_:".contains($0) }
    }

    private func addHost() {
        let host = newHost.trimmingCharacters(in: .whitespaces)
        guard isValidHost(host) else { return }
        if !savedHosts.contains(host) {
            savedHosts.append(host)
            UserDefaults.standard.set(savedHosts, forKey: "streaming.hosts")
        }
        newHost = ""
        selected = host
        phase = .idle
    }

    private func removeHosts(at offsets: IndexSet) {
        let removed = offsets.map { savedHosts[$0] }
        savedHosts.remove(atOffsets: offsets)
        UserDefaults.standard.set(savedHosts, forKey: "streaming.hosts")
        if let selected, removed.contains(selected) {
            self.selected = nil
            phase = .idle
        }
    }

    private func startDiscovery() {
        browser.stateUpdateHandler = { state in
            DispatchQueue.main.async {
                switch state {
                case .ready, .setup: searching = true
                case .failed, .cancelled: searching = false
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }
            DispatchQueue.main.async { discovered = Array(Set(names)).sorted() }
        }
        browser.start(queue: .main)
    }
}
