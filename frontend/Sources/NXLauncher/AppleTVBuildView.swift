import SwiftUI
import AppKit
import NXCore
import NXModel

/// The tvOS launcher build page: builds the Apple TV launcher (frontend-ios extended to tvOS,
/// Moonlight streaming inside) and installs it on a paired Apple TV. No game is built and no
/// game data is transferred: games and data stay on this Mac, the TV only streams the library.
/// Signing uses the Mac's Xcode account; pairing and Developer Mode on the TV are prerequisites
/// the page checks and names instead of failing silently.
///
/// The page presents the build as a small state machine derived from what the store exposes
/// today (`busy` plus the `appleTVStatus` code): idle, building, built but waiting on signing,
/// and failure with its reason and a retry. The signing team is picked on the page (shared with the iOS install card);
/// Developer Mode state has no store interface yet, so that row says so instead of guessing.
package struct AppleTVBuildView: View {
    @ObservedObject var store: SunshineStore
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    /// The device the user picked, by UDID. The install target line and the build both read
    /// this pick, so what the page says is where the build goes.
    @State private var selectedDeviceID: String?

    /// Apple TVs only: this page builds the tvOS launcher, there is no iOS target here
    /// (iOS games are built per game from the library, as before).
    private var devices: [AppleDevice] { store.appleTVs }

    private var selectedDevice: AppleDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    package init(store: SunshineStore) {
        self.store = store
    }

    /// Where the build stands, as the page shows it. `installing` and `success` exist so the
    /// signing/install interface can drive them without reshaping the page; nothing sets them
    /// yet because the store stops at `built-needs-signing`.
    private enum Phase: Equatable {
        case idle
        case building
        case installing
        case needsSigning
        case success
        case failure(String)
    }

    private var phase: Phase {
        if store.busy { return .building }
        guard let status = store.appleTVStatus else { return .idle }
        switch status {
        case "built-needs-signing": return .needsSigning
        case "installed": return .success
        default: return .failure(status)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(loc.t("stream.appleTVPageTitle"))
                    .font(.title2.bold())
                Spacer()
                Button(loc.t("stream.libraryExit")) { dismiss() }
            }
            Text(loc.t("stream.appleTVPageNote"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            devicesBox
            signingTeamBox
            prerequisitesBox
            progressBox
            resultRow
            logBox
            HStack {
                Button(loc.t("stream.refresh")) { store.refreshAppleTVs() }
                    .disabled(store.busy)
                Spacer()
                if store.busy { DSSpinner() }
                Button(loc.t(isFailure ? "stream.appleTVRetry" : "stream.appleTVBuild")) {
                    store.buildInstallAppleTV(deviceID: selectedDeviceID)
                }
                .disabled(store.busy || selectedDevice == nil || store.signingTeam.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { keepSelectionValid(); store.refreshAppleTVs() }
        .onChange(of: devices) { _ in keepSelectionValid() }
    }

    private var isFailure: Bool {
        if case .failure = phase { return true }
        return false
    }

    // MARK: Devices

    /// Keeps the pick inside the Apple TV list: a vanished pick falls back to the first
    /// device of the list the page shows.
    private func keepSelectionValid() {
        if selectedDevice == nil { selectedDeviceID = devices.first?.id }
    }

    private var devicesBox: some View {
        GroupBox(loc.t("stream.appleTVDevices")) {
            if devices.isEmpty {
                Text(loc.t("stream.appleTVHint"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(devices) { device in
                        Button {
                            selectedDeviceID = device.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: device.id == selectedDeviceID
                                      ? "largecircle.fill.circle" : "circle")
                                Label(device.name, systemImage: "appletv")
                                    .lineLimit(1)
                                Text(deviceDetail(device))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busy)
                        .accessibilityAddTraits(device.id == selectedDeviceID ? .isSelected : [])
                    }
                    if let selectedDevice {
                        Text(String(format: loc.t("stream.appleTVInstallTarget"), selectedDevice.name))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Model and connection state of one device, as structured fields instead of a raw line.
    private func deviceDetail(_ device: AppleDevice) -> String {
        let state = loc.t(device.reachable ? "stream.deviceConnected" : "stream.deviceDisconnected")
        return device.model.isEmpty ? state : device.model + " · " + state
    }

    // MARK: Signing team

    /// The Xcode team the tvOS build signs with, picked here instead of silently taking
    /// the first one. Shares the iOS install card's pick (same defaults key in the store).
    private var signingTeamBox: some View {
        GroupBox(loc.t("dev.team")) {
            if store.signingTeams.isEmpty {
                Text(loc.t("flow.signingRequired"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(loc.t("stream.appleTVSigning"))
                        Spacer()
                        LauncherDropdown(
                            options: store.signingTeams.map {
                                (value: $0.id, label: $0.label(personalTeam: loc.t("dev.personalTeam")))
                            },
                            selection: store.signingTeam,
                            label: loc.t("dev.team")) { store.signingTeam = $0 }
                            .disabled(store.busy)
                    }
                    if store.signingTeams.first(where: { $0.id == store.signingTeam })?.hasCertificate == false {
                        Text(loc.t("dev.teamNoCert"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Prerequisites (pairing, Developer Mode, signing)

    private var prerequisitesBox: some View {
        GroupBox(loc.t("stream.appleTVPrereqs")) {
            VStack(alignment: .leading, spacing: 6) {
                prereqRow(title: loc.t("stream.appleTVPairing"),
                          state: devices.isEmpty ? .missing : .ready,
                          detail: devices.isEmpty
                              ? loc.t("stream.appleTVPairingMissing")
                              : loc.t("stream.appleTVPairingReady"))
                prereqRow(title: loc.t("stream.appleTVDeveloperMode"),
                          state: .unknown,
                          detail: loc.t("stream.appleTVDeveloperModeHint"))
                prereqRow(title: loc.t("stream.appleTVSigning"),
                          state: phase == .needsSigning || store.signingTeam.isEmpty ? .missing : .ready,
                          detail: phase == .needsSigning
                              ? loc.t("stream.appleTVSigningMissing")
                              : store.signingTeam.isEmpty
                                  ? loc.t("flow.signingRequired")
                                  : store.signingTeams.first { $0.id == store.signingTeam }?
                                        .label(personalTeam: loc.t("dev.personalTeam")) ?? store.signingTeam)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private enum PrereqState { case ready, missing, unknown }

    private func prereqRow(title: String, state: PrereqState, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: state == .ready ? "checkmark.circle.fill"
                  : state == .missing ? "exclamationmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(state == .ready ? .green : state == .missing ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    // MARK: Progress

    private var progressBox: some View {
        GroupBox(loc.t("stream.appleTVProgress")) {
            VStack(alignment: .leading, spacing: 6) {
                stepRow(title: loc.t("stream.appleTVStepDevice"), state: deviceStepState)
                stepRow(title: loc.t("stream.appleTVStepBuild"), state: buildStepState)
                stepRow(title: loc.t("stream.appleTVStepSign"), state: signStepState)
                stepRow(title: loc.t("stream.appleTVStepInstall"), state: installStepState)
                if store.busy {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel(loc.t("stream.appleTVBuilding"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private enum StepState { case done, current, pending, failed }

    private var deviceStepState: StepState {
        if case .failure("no-device") = phase { return .failed }
        return devices.isEmpty ? .pending : .done
    }

    private var buildStepState: StepState {
        switch phase {
        case .building: return .current
        case .needsSigning, .installing, .success: return .done
        case .failure(let code): return code.hasPrefix("build-failed") || code == "no-source" ? .failed : .pending
        case .idle: return .pending
        }
    }

    private var signStepState: StepState {
        switch phase {
        case .needsSigning: return .failed
        case .failure(let code) where code.hasPrefix("sign-failed"): return .failed
        case .failure(let code) where code.hasPrefix("install-failed"): return .done
        case .installing, .success: return .done
        default: return .pending
        }
    }

    private var installStepState: StepState {
        switch phase {
        case .installing: return .current
        case .failure(let code) where code.hasPrefix("install-failed"): return .failed
        case .success: return .done
        default: return .pending
        }
    }

    private func stepRow(title: String, state: StepState) -> some View {
        HStack(spacing: 8) {
            Group {
                switch state {
                case .done:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .current:
                    DSSpinner(size: 14)
                case .pending:
                    Image(systemName: "circle").foregroundStyle(.secondary)
                case .failed:
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 18)
            Text(title)
                .foregroundStyle(state == .pending ? .secondary : .primary)
            Spacer()
            Text(loc.t(stepStateKey(state)))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func stepStateKey(_ state: StepState) -> String {
        switch state {
        case .done: return "stream.appleTVStep.done"
        case .current: return "stream.appleTVStep.working"
        case .pending: return "stream.appleTVStep.pending"
        case .failed: return "stream.appleTVStep.failed"
        }
    }

// MARK: Build log

    /// The full build log, live while building: every step and tool output,
    /// selectable and copyable, with the file the whole log is written to.
    /// Before this the page only showed a truncated error tail.
    private var logBox: some View {
        GroupBox(loc.t("stream.appleTVLog")) {
            VStack(alignment: .leading, spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(store.appleTVBuildLog.isEmpty
                             ? loc.t("stream.appleTVLogEmpty") : store.appleTVBuildLog)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("appleTVBuildLogTail")
                    }
                    .frame(height: 180)
                    .onChange(of: store.appleTVBuildLog) { _ in
                        proxy.scrollTo("appleTVBuildLogTail", anchor: .bottom)
                    }
                }
                if let path = store.appleTVBuildLogPath {
                    Text(path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack {
                    Button(loc.t("diag.copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.appleTVBuildLog, forType: .string)
                    }
                    .disabled(store.appleTVBuildLog.isEmpty)
                    Button(loc.t("stream.logClear"), role: .destructive) {
                        store.clearAppleTVBuildLog()
                    }
                    .disabled(store.busy || store.appleTVBuildLog.isEmpty)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Result

    @ViewBuilder
    private var resultRow: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .building:
            Label(loc.t("stream.appleTVBuilding"), systemImage: "hammer")
                .foregroundStyle(.secondary)
        case .installing:
            Label(loc.t("stream.appleTVInstalling"), systemImage: "arrow.down.app")
                .foregroundStyle(.secondary)
        case .needsSigning:
            Label(statusText("built-needs-signing"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .success:
            Label(loc.t("stream.appleTVInstalled"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        case .failure(let code):
            VStack(alignment: .leading, spacing: 4) {
                Label(failureTitle(code), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = failureDetail(code) {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func failureTitle(_ code: String) -> String {
        if code.hasPrefix("build-failed") { return loc.t("stream.appleTVStatus.build-failed") }
        if code.hasPrefix("sign-failed") || code.hasPrefix("install-failed") {
            return loc.t("stream.appleTVSigningMissing")
        }
        return statusText(code)
    }

    /// The compiler tail the store appends after `build-failed: `, shown as selectable detail
    /// under the plain-language failure line.
    private func failureDetail(_ code: String) -> String? {
        guard let colon = code.firstIndex(of: ":") else { return nil }
        let detail = String(code[code.index(after: colon)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? nil : detail
    }

    private func statusText(_ status: String) -> String {
        let key = "stream.appleTVStatus." + status
        let text = loc.t(key)
        return text == key ? status : text
    }
}
