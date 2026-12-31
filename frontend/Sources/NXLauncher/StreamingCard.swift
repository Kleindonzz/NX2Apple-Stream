import SwiftUI
import NXCore
import NXModel

/// Settings, General, "Streaming": Sunshine on this Mac for the NXStream client on the phone or TV.
/// The card shows whether Sunshine is installed and running, starts and stops it, pairs a client by
/// the PIN it shows (posted to Sunshine's local API by the store, no web page needed), and shows this
/// Mac's LAN address for adding the host by hand. The bundled Sunshine needs no web account; an
/// external install asks for its Sunshine web username and password once and remembers them.
/// When Sunshine is missing it says so and points at the download instead of offering buttons that
/// cannot work.
package struct StreamingCard: View {
    @ObservedObject var store: SunshineStore
    @EnvironmentObject var loc: Localizer
    @State private var pin = ""
    @State private var appleTVPageOpen = false
    @State private var logOpen = false
    @State private var clientToRemove: SunshinePairedClient?
    /// Opens the big-screen library overlay (owned by the launcher); nil where there is none (gallery).
    var onOpenBigScreen: (() -> Void)? = nil

    package init(store: SunshineStore, onOpenBigScreen: (() -> Void)? = nil) {
        self.store = store
        self.onOpenBigScreen = onOpenBigScreen
    }

    private var statusText: String {
        switch store.state {
        case .missing: return loc.t("stream.status.missing")
        case .stopped: return loc.t("stream.status.stopped")
        case .running: return loc.t("stream.status.running")
        }
    }

    private var statusDot: Color {
        switch store.state {
        case .missing: return LauncherPalette.building
        case .stopped: return LauncherPalette.unbuilt
        case .running: return LauncherPalette.ready
        }
    }

    /// One structured line per paired Apple TV (name, model, connection state), never the
    /// raw devicectl table text.
    private var appleTVSummary: String {
        store.appleTVs.map { device in
            let state = loc.t(device.reachable ? "stream.deviceConnected" : "stream.deviceDisconnected")
            return device.model.isEmpty ? device.name + " · " + state
                : device.name + " · " + device.model + " · " + state
        }.joined(separator: "\n")
    }

    private var appleTVStatusText: String {
        guard let status = store.appleTVStatus else { return "" }
        let key = "stream.appleTVStatus." + status
        let text = loc.t(key)
        return text == key ? status : text
    }

    private var sessionText: String {
        if store.sessionState == .offline { return loc.t("stream.sessionOffline") }
        if store.sessionState == .available { return loc.t("stream.sessionAvailable") }
        if store.sessionState == .streaming { return loc.t("stream.sessionStreaming") }
        return loc.t("stream.sessionReserved")
    }

    private var sessionDot: Color? {
        if store.sessionState == .streaming { return LauncherPalette.ready }
        if store.sessionState == .available { return LauncherPalette.ready }
        if store.sessionState == .offline { return LauncherPalette.unbuilt }
        return LauncherPalette.building
    }

    /// Sunshine's TCC grants belong to its own bundle and cannot be queried from here,
    /// so all three read unknown until a real source exists (never shown as granted).
    private func permissionText(_ value: SunshinePermission) -> String {
        switch value {
        case .granted: return loc.t("stream.permGranted")
        case .denied: return loc.t("stream.permDenied")
        case .unknown: return loc.t("stream.permissionsUnknown")
        }
    }

    private func permissionDot(_ value: SunshinePermission) -> Color? {
        switch value {
        case .granted: return LauncherPalette.ready
        case .denied: return LauncherPalette.danger
        case .unknown: return LauncherPalette.building
        }
    }

    private var ojdText: String {
        switch store.ojdStatus {
        case .notInstalled: return loc.t("stream.ojdMissing")
        case .installedNotRunning: return loc.t("stream.ojdNotRunning")
        case .running: return loc.t("stream.ojdRunning")
        case .needsAttention: return loc.t("stream.ojdAttention")
        }
    }
    private var ojdHint: String {
        if case .needsAttention(_, let detail) = store.ojdStatus, !detail.isEmpty {
            return detail
        }
        return loc.t("stream.ojdHint")
    }
    private var ojdDot: Color? {
        switch store.ojdStatus {
        case .running: return LauncherPalette.ready
        case .needsAttention: return LauncherPalette.danger
        case .notInstalled, .installedNotRunning: return LauncherPalette.building
        }
    }

    private var pinValid: Bool {
        pin.count == 4 && pin.allSatisfy(\.isNumber)
    }

    private var pairResultText: String? {
        switch store.pairOutcome {
        case .idle: return nil
        case .working: return loc.t("stream.pairWorking")
        case .paired: return loc.t("stream.pairSuccess")
        case .pinRejected: return loc.t("stream.pairFailedPin")
        case .noPendingPairing: return loc.t("stream.pairFailedNoPending")
        case .authFailed: return loc.t("stream.pairFailedAuth")
        case .credentialsMissing: return loc.t("stream.pairFailedCredentials")
        case .unreachable: return loc.t("stream.pairFailedUnreachable")
        }
    }

    private var pairResultDot: Color? {
        switch store.pairOutcome {
        case .idle: return nil
        case .working: return LauncherPalette.building
        case .paired: return LauncherPalette.ready
        case .pinRejected, .noPendingPairing, .authFailed, .credentialsMissing, .unreachable: return LauncherPalette.danger
        }
    }

    package var body: some View {
        CardGroup(loc.t("stream.title"), footnote: loc.t("stream.note")) {
            CardRow(loc.t("stream.status"), detail: statusText,
                    detail2: store.state.path.map { RepoLayout.shortPath($0) } ?? "",
                    dot: statusDot, help: store.state.path ?? "") {
                if store.busy { DSSpinner() }
                Button(loc.t("stream.refresh")) { store.refresh() }
                    .disabled(store.busy)
                    .padTarget("set.streamRefresh", scope: "main", enabled: !store.busy) { store.refresh() }
            }
            CardDivider()
            CardRow(loc.t("stream.displayMode"), detail: loc.t("stream.displayModeHint"),
                    detail2: store.displayMode == .auto ? loc.t("stream.displayModeAutoHint") : "") {
                LauncherSegmented(options: StreamDisplayMode.allCases.map { ($0.rawValue, loc.t("stream.displayMode." + $0.rawValue)) },
                                  selection: store.displayMode.rawValue) { raw in
                    if let mode = StreamDisplayMode(rawValue: raw) { store.displayMode = mode }
                }
                .compactFrame(minWidth: 340)
                .accessibilityLabel(loc.t("stream.displayMode"))
            }
            CardDivider()
            // The big-screen entry: the segmented row above switches the mode (auto / TV / iOS / off)
            // and this row opens the library in the current mode right away, no client needed.
            // Switching modes applies at once (the launcher shows, restyles or dismisses the overlay);
            // off keeps the entry closed until a layout is chosen again.
            CardRow(loc.t("stream.bigScreenEntry"),
                    detail: String(format: loc.t("stream.bigScreenCurrent"),
                                   loc.t("stream.displayMode." + store.displayMode.rawValue)),
                    detail2: loc.t(store.displayMode == .off ? "stream.bigScreenOffHint" : "stream.bigScreenEntryHint")) {
                Button(loc.t("stream.bigScreenOpen")) { onOpenBigScreen?() }
                    .disabled(onOpenBigScreen == nil || store.displayMode == .off)
                    .padTarget("set.streamBigScreen", scope: "main",
                               enabled: onOpenBigScreen != nil && store.displayMode != .off) { onOpenBigScreen?() }
            }
            if store.startFailed {
                CardDivider()
                CardRow(loc.t("stream.failed"), detail: loc.t("stream.failedHint")) { EmptyView() }
            }
            switch store.state {
            case .missing:
                CardDivider()
                CardRow(loc.t("stream.install"), detail: loc.t("stream.installHint")) {
                    Button(loc.t("stream.download")) { store.openDownload() }
                        .padTarget("set.streamDownload", scope: "main") { store.openDownload() }
                }
            case .stopped:
                CardDivider()
                CardRow(loc.t("stream.startRow"), detail: loc.t("stream.startHint")) {
                    Button(loc.t("stream.start")) { store.start() }
                        .disabled(store.busy)
                        .padTarget("set.streamStart", scope: "main", enabled: !store.busy) { store.start() }
                }
            case .running:
                if !store.bundled {
                    CardDivider()
                    CardRow(loc.t("stream.username"), detail: loc.t("stream.credentialsHint")) {
                        TextField(loc.t("stream.username"), text: $store.username)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .disableAutocorrection(true)
                    }
                    CardDivider()
                    CardRow(loc.t("stream.password"), detail: "") {
                        SecureField(loc.t("stream.password"), text: $store.password)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                    }
                }
                CardDivider()
                CardRow(loc.t("stream.pin"), detail: loc.t("stream.pinHint")) {
                    HStack(spacing: 8) {
                        TextField("0000", text: $pin)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                            .disableAutocorrection(true)
                            .disabled(store.busy)
                            .onChange(of: pin) { value in
                                // Digits only, at most four: pasted text is cleaned the same way,
                                // and a complete PIN pairs at once instead of waiting for the button.
                                let cleaned = String(value.filter(\.isNumber).prefix(4))
                                if cleaned != value { pin = cleaned }
                                if cleaned.count == 4 && !store.busy { store.pair(pin: cleaned) }
                            }
                            .onSubmit { if pinValid && !store.busy { store.pair(pin: pin) } }
                        Button(loc.t("stream.pair")) { store.pair(pin: pin) }
                            .disabled(store.busy || !pinValid)
                            .padTarget("set.streamPair", scope: "main",
                                       enabled: !store.busy && pinValid) { store.pair(pin: pin) }
                    }
                }
                if let pairResultText {
                    CardDivider()
                    CardRow(loc.t("stream.pairResult"), detail: pairResultText, dot: pairResultDot) {
                        switch store.pairOutcome {
                        case .working: DSSpinner()
                        case .paired: Image(systemName: "checkmark.circle.fill").foregroundStyle(LauncherPalette.ready)
                        case .pinRejected, .noPendingPairing, .authFailed, .credentialsMissing, .unreachable:
                            Image(systemName: "xmark.circle.fill").foregroundStyle(LauncherPalette.danger)
                        case .idle: EmptyView()
                        }
                    }
                }
                CardDivider()
                CardRow(loc.t("stream.pairing"), detail: loc.t("stream.pairingHint")) {
                    Button(loc.t("stream.pairingButton")) { store.openPairing() }
                        .padTarget("set.streamPairing", scope: "main") { store.openPairing() }
                }
                CardDivider()
                CardRow(loc.t("stream.stopRow"), detail: loc.t("stream.stopHint")) {
                    Button(loc.t("stream.stop")) { store.stop() }
                        .disabled(store.busy)
                        .padTarget("set.streamStop", scope: "main", enabled: !store.busy) { store.stop() }
                }
            }
            CardDivider()
            // Entry only: target choice, device refresh and build/install live on the build page,
            // so this card stays the host settings and the page owns the client build.
            CardRow(loc.t("stream.appleTV"), detail: store.appleTVs.isEmpty
                        ? loc.t("stream.appleTVHint") : appleTVSummary,
                    detail2: appleTVStatusText) {
                Button(loc.t("stream.appleTVPage")) { appleTVPageOpen = true }
                    .padTarget("set.streamAppleTVPage", scope: "main") { appleTVPageOpen = true }
            }
            // Host interface (kk): pairedClients is real data; permissions is always
            // .unknown for now and shown as unknown, never as granted; sessionState only
            // reports .offline/.available so far, other states fall through to a reserved
            // label until the host reports them for real.
            CardDivider()
            CardRow(loc.t("stream.ojd"), detail: ojdText, detail2: ojdHint, dot: ojdDot) {
                switch store.ojdStatus {
                case .notInstalled:
                    Button(loc.t("stream.ojdInstall")) { store.openOJDInstall() }
                        .padTarget("set.streamOJDInstall", scope: "main") { store.openOJDInstall() }
                case .installedNotRunning, .needsAttention:
                    Button(loc.t("stream.ojdOpen")) { store.openOJDApp() }
                        .padTarget("set.streamOJDOpen", scope: "main") { store.openOJDApp() }
                case .running:
                    EmptyView()
                }
            }
            CardDivider()
            CardRow(loc.t("stream.pairedClients"),
                    detail: store.pairedClientsUnavailable && store.pairedClients.isEmpty
                        ? loc.t("stream.pairedClientsUnavailable")
                        : store.pairedClients.isEmpty
                        ? loc.t("stream.pairedClientsNone")
                        : String(format: loc.t("stream.pairedClientsCount"), store.pairedClients.count),
                    detail2: store.removeClientFailed ? loc.t("stream.pairedClientRemoveFailed") : "") { EmptyView() }
            ForEach(store.pairedClients) { client in
                CardDivider()
                CardRow(client.name.isEmpty ? loc.t("stream.pairedClientUnnamed") : client.name,
                        detail: client.enabled ? "" : loc.t("stream.pairedClientDisabled")) {
                    if store.removingClientID == client.id { DSSpinner() }
                    Button(loc.t("stream.pairedClientRemove"), role: .destructive) { clientToRemove = client }
                        .disabled(store.removingClientID != nil)
                }
            }
            CardDivider()
            CardRow(loc.t("stream.permissions"), detail: loc.t("stream.permissionsHint")) {
                Button(loc.t("stream.permOpenSettings")) { store.openPermissionSettings() }
            }
            CardDivider()
            CardRow(loc.t("stream.permScreen"),
                    detail: permissionText(store.permissions.screenRecording),
                    dot: permissionDot(store.permissions.screenRecording)) { EmptyView() }
            CardDivider()
            CardRow(loc.t("stream.permLocalNetwork"),
                    detail: permissionText(store.permissions.localNetwork),
                    dot: permissionDot(store.permissions.localNetwork)) { EmptyView() }
            CardDivider()
            CardRow(loc.t("stream.permSystemAudio"),
                    detail: permissionText(store.permissions.systemAudio),
                    dot: permissionDot(store.permissions.systemAudio)) { EmptyView() }
            CardDivider()
            CardRow(loc.t("stream.activeSession"),
                    detail: sessionText, dot: sessionDot) { EmptyView() }
            if let address = store.lanAddress {
                CardDivider()
                CardRow(loc.t("stream.address"), detail: address, detail2: loc.t("stream.addressHint")) { EmptyView() }
            }
            CardDivider()
            CardRow(loc.t("stream.log"), detail: loc.t("stream.logHint")) {
                Button(loc.t("stream.logView")) {
                    store.refreshRuntimeLog()
                    logOpen = true
                }
            }
        }
        .onAppear { store.refresh(); store.refreshAppleTVs() }
        .onChange(of: store.pairOutcome) { outcome in
            if outcome == .pinRejected || outcome == .noPendingPairing { pin = "" }
        }
        .confirmationDialog(loc.t("stream.pairedClientRemoveConfirm"),
                            isPresented: Binding(get: { clientToRemove != nil },
                                                 set: { if !$0 { clientToRemove = nil } }),
                            titleVisibility: .visible) {
            Button(loc.t("stream.pairedClientRemove"), role: .destructive) {
                if let client = clientToRemove { store.removePairedClient(client) }
                clientToRemove = nil
            }
            Button(loc.t("build.cancel"), role: .cancel) { clientToRemove = nil }
        }
        .sheet(isPresented: $appleTVPageOpen) {
            AppleTVBuildView(store: store).environmentObject(loc)
        }
        .sheet(isPresented: $logOpen) {
            VStack(alignment: .leading, spacing: 12) {
                Text(loc.t("stream.log")).font(.headline)
                ScrollView {
                    Text(store.runtimeLog.isEmpty ? loc.t("stream.logEmpty") : store.runtimeLog)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(loc.t("stream.logRefresh")) { store.refreshRuntimeLog() }
                    Button(loc.t("stream.logClear"), role: .destructive) { store.clearLog() }
                    Spacer()
                    Button(loc.t("stream.logClose")) { logOpen = false }
                }
            }
            .padding(20)
            .frame(minWidth: 640, minHeight: 420)
        }
    }
}
