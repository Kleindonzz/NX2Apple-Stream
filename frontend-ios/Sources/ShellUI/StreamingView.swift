import SwiftUI
import MoonlightCore

/// Streaming page: find or add the Mac running NX2Apple-Stream, pair with it, then connect
/// straight into its launcher library. Discovery uses Bonjour for the Moonlight/Sunshine
/// service (_nvstream._tcp); hosts can also be added by address and are remembered.
///
/// Interface states (zhou, item 4): host discovery (searching / found / none), saved hosts,
/// pairing (PIN shown here, typed on the Mac), connecting, connected into the library, and
/// failure with a retry. The state machine below is the UI contract for the Moonlight core.
///
/// The Moonlight protocol lives in the Limelight/moonlight-common code (GPL-3.0), which
/// makes the whole iOS/tvOS app GPL-3.0 when distributed. Streaming is built into this
/// launcher; there is no separate client to open. The Moonlight core (MoonlightCore)
/// drives discovery, pairing with the real PIN, connecting, streaming and
/// disconnected-with-reason, and marks paired hosts in its host list. Pairing is wired;
/// until applist/launch and the video renderer land, a paired host stops at the explicit
/// renderer-unavailable failure instead of pretending to stream.
public struct StreamingView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var core = StreamingCore()
    @State private var newHost = ""
    @State private var showLog = false

    public init() {}

    private var phase: StreamingPhase { core.phase }
    private var discovered: [StreamingHost] {
        if case .found(let hosts) = core.discovery { return hosts }
        return []
    }
    private var searching: Bool { core.discovery == .searching }
    private var selected: String? { core.selectedAddress }

    public var body: some View {
        NavigationStack {
            List {
                logButtonSection
                discoverySection
                if !core.savedHosts.isEmpty { savedSection }
                manualSection
                if let selected { connectionSection(selected) }
                logSection
            }
            .navigationTitle(ShellStrings.text("Streaming"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ShellStrings.text("Close")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        core.refreshLog()
                        showLog = true
                    } label: {
                        Label(ShellStrings.text("Runtime log"), systemImage: "doc.text.magnifyingglass")
                    }
                    .accessibilityLabel(ShellStrings.text("Runtime log"))
                }
            }
            .sheet(isPresented: $showLog) {
                NavigationStack {
                    List { logSection }
                        .navigationTitle(ShellStrings.text("Runtime log"))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ShellStrings.text("Close")) { showLog = false }
                            }
                        }
                }
                .onAppear { core.refreshLog() }
            }
        }
        .onAppear { core.startDiscovery(); core.refreshLog() }
        .onDisappear { core.stopDiscovery() }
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
            ForEach(discovered) { host in
                hostRow(host, badge: host.isPaired
                        ? ShellStrings.text("Paired")
                        : ShellStrings.text("Found on this network"))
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
            ForEach(core.savedHosts) { host in
                hostRow(host, badge: host.isPaired
                        ? ShellStrings.text("Paired")
                        : (host.isOnline
                            ? ShellStrings.text("Online")
                            : ShellStrings.text("Not seen on this network")))
            }
            .onDelete { core.removeHosts(at: $0) }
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
                    .disabled(!StreamingCore.isValidHost(newHost))
            }
            if !newHost.isEmpty && !StreamingCore.isValidHost(newHost) {
                Text(ShellStrings.text("That does not look like an address or host name."))
                    .foregroundStyle(.orange)
            }
        }
    }

    private func hostRow(_ host: StreamingHost, badge: String) -> some View {
        Button {
            core.select(address: host.address)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name)
                    Text(badge).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected == host.address {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(host.name)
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
            step(ShellStrings.text("Pair"), done: isPastPairing, active: isPairing)
            stepDivider
            step(ShellStrings.text("Connect"), done: phase == .inLibrary, active: phase == .connecting)
            stepDivider
            step(ShellStrings.text("Library"), done: false, active: phase == .inLibrary)
        }
        .font(.caption)
    }

    private var isPastPairing: Bool { phase == .connecting || phase == .inLibrary }
    private var isPairing: Bool { if case .pairing = phase { return true }; return false }

    private func step(_ title: String, done: Bool, active: Bool) -> some View {
        // One horizontal line per step, shrinking a little before it wraps: without this the
        // flexible dividers squeeze the labels into vertical text on a narrow phone.
        Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(done ? .green : (active ? .primary : .secondary))
            .fontWeight(active ? .semibold : .regular)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
    }

    private var stepDivider: some View {
        Rectangle().fill(Color.secondary.opacity(0.35))
            .frame(minWidth: 8, maxWidth: .infinity)
            .frame(height: 1)
    }

    @ViewBuilder
    private func phaseContent(_ host: String) -> some View {
        switch phase {
        case .idle:
            Text(ShellStrings.text("Pairing shows a PIN here. Type it on the Mac under Settings, Streaming, and the stream opens straight into the launcher library."))
                .foregroundStyle(.secondary)
            Button(ShellStrings.text("Pair and open the library")) { core.startPairing() }
        case .pairing(let pin):
            VStack(spacing: 8) {
                Text(ShellStrings.text("Type this PIN on the Mac"))
                    .foregroundStyle(.secondary)
                Text(pin.isEmpty ? "----" : pin)
                    .font(.system(.largeTitle, design: .monospaced).bold())
                    .accessibilityLabel(pin.isEmpty ? ShellStrings.text("PIN not available yet") : pin)
                HStack(spacing: 8) {
                    ProgressView()
                    Text(ShellStrings.text("Waiting for the Mac to accept the PIN"))
                }
            }
            .frame(maxWidth: .infinity)
            Button(ShellStrings.text("Cancel"), role: .cancel) { core.cancel() }
        case .connecting:
            HStack(spacing: 8) {
                ProgressView()
                Text(ShellStrings.text("Connecting to the Mac library"))
            }
            Button(ShellStrings.text("Cancel"), role: .cancel) { core.cancel() }
        case .reconnecting:
            HStack(spacing: 8) {
                ProgressView()
                Text(ShellStrings.text("Reconnecting to the Mac library"))
            }
            Button(ShellStrings.text("Back"), role: .cancel) { core.cancel() }
        case .inLibrary:
            Label(ShellStrings.text("Streaming the Mac library"), systemImage: "tv.and.mediabox")
                .foregroundStyle(.green)
            Button(ShellStrings.text("Disconnect"), role: .destructive) { core.disconnect() }
        case .failed(let failure), .disconnected(let failure):
            Label(failure.localizedMessage(), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button(ShellStrings.text("Try again")) { core.startPairing() }
        case .coreUnavailable:
            Label(ShellStrings.text("The Moonlight core is not inside this launcher yet, so pairing cannot start here."), systemImage: "wrench.and.screwdriver")
                .foregroundStyle(.orange)
            Text(ShellStrings.text("Streaming is built into this launcher. Pairing here will open straight into the Mac library once the streaming core lands."))
                .foregroundStyle(.secondary)
            Button(ShellStrings.text("Back")) { core.cancel() }
        }
    }

    // MARK: - Runtime log

    /// Prominent entry at the very top of the page (plus the toolbar button):
    /// the log section at the bottom of the list was easy to miss on a phone.
    private var logButtonSection: some View {
        Section {
            Button {
                core.refreshLog()
                showLog = true
            } label: {
                Label(ShellStrings.text("Runtime log"), systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(ShellStrings.text("Runtime log"))
        }
    }

    /// Pairing/connection stages with timestamps, readable and copyable on
    /// the phone so a failure can be diagnosed without a Mac console.
    private var logSection: some View {
        Section(ShellStrings.text("Runtime log")) {
            if core.runtimeLog.isEmpty {
                Text(ShellStrings.text("No log yet. Start discovery or pairing and the stages will appear here."))
                    .foregroundStyle(.secondary)
            } else {
                Text(core.runtimeLog)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            HStack {
                Button(ShellStrings.text("Refresh log")) { core.refreshLog() }
                Spacer()
                Button(ShellStrings.text("Clear log"), role: .destructive) { core.clearLog() }
            }
        }
    }

    // MARK: - Hosts

    private func addHost() {
        core.addHost(address: newHost)
        newHost = ""
    }
}
