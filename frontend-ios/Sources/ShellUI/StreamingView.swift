import SwiftUI
import GameController
#if canImport(QuartzCore)
import QuartzCore
#endif
import MoonlightCore
#if os(iOS)
import UIKit
#endif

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
/// disconnected-with-reason, and marks paired hosts in its host list. Pairing,
/// applist/launch, hardware decode/render, Opus audio and controller/touch
/// input return are wired; inLibrary embeds the decode surface below.
public struct StreamingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var core = StreamingCore()
    @State private var newHost = ""
    @State private var showLog = false
    @State private var touchActive = false
    @State private var touchUnsupported = false
    @State private var showStreamControls = true
    @State private var resignTimer: Task<Void, Never>?

    public init() {}

    private var phase: StreamingPhase { core.phase }
    private var discovered: [StreamingHost] {
        if case .found(let hosts) = core.discovery { return hosts }
        return []
    }
    private var searching: Bool { core.discovery == .searching }
    private var selected: String? { core.selectedAddress }

    public var body: some View {
        Group {
            if phase == .inLibrary, let layer = core.streamDisplayLayer {
                fullscreenStream(layer)
            } else {
                streamingList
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
        .onAppear { core.startDiscovery(); core.refreshLog() }
        .onDisappear {
            core.stopDiscovery()
            setStreamOrientation(landscape: false)
            resignTimer?.cancel()
            setIdleTimerDisabled(false)
        }
        .onChange(of: scenePhase) { _, newPhase in
            // moonlight-ios lifecycle: background terminates the stream
            // at once; resign-active gets a 60 s grace timer (control
            // centre / notification shade) before terminating.
            switch newPhase {
            case .background:
                resignTimer?.cancel()
                core.disconnectForBackground(reason: "app backgrounded")
            case .inactive:
                resignTimer?.cancel()
                resignTimer = Task {
                    try? await Task.sleep(for: .seconds(60))
                    if !Task.isCancelled {
                        core.disconnectForBackground(
                            reason: "app inactive for 60s")
                    }
                }
            case .active:
                resignTimer?.cancel()
            @unknown default:
                break
            }
        }
        .onChange(of: phase == .inLibrary) { wasStreaming, streaming in
            showStreamControls = true
            setIdleTimerDisabled(streaming)
            setStreamOrientation(landscape: streaming)
            // Disconnect cancels full screen: a manual disconnect (phase
            // back to idle) closes the full-screen cover entirely, back to
            // the library in portrait. An unexpected drop stays on the
            // streaming page for retry, already out of the full-screen
            // stream view with orientation restored above.
            if wasStreaming, !streaming, phase == .idle { dismiss() }
        }
        .task(id: phase == .inLibrary) { await pollGamepad() }
        .task(id: showStreamControls && phase == .inLibrary) {
            guard showStreamControls, phase == .inLibrary else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { showStreamControls = false }
        }
    }

    private var streamingList: some View {
        NavigationStack {
            List {
                logButtonSection
                discoverySection
                if !core.savedHosts.isEmpty { savedSection }
                manualSection
                settingsSection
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
        }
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

    // MARK: - Moonlight settings

    /// Moonlight's settings, built in: resolution, frame rate, bitrate,
    /// codec, HDR, frame pacing, audio, host behaviour and scaling.
    /// Changes persist and apply to the next connection.
    private var settingsSection: some View {
        Section {
            Picker(ShellStrings.text("Stream resolution"), selection: $core.settings.resolution) {
                ForEach(StreamingResolutionPreset.allCases, id: \.self) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            Picker(ShellStrings.text("Stream frame rate"), selection: $core.settings.frameRate) {
                ForEach(StreamingSettings.frameRates, id: \.self) { rate in
                    Text("\(rate) FPS").tag(rate)
                }
            }
            VStack(alignment: .leading) {
                HStack {
                    Text(ShellStrings.text("Video bitrate"))
                    Spacer()
                    Text("\(core.settings.bitRateMbps) Mbps").foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(core.settings.bitRateMbps) },
                    set: { core.settings.bitRateMbps = Int($0.rounded()) }),
                       in: 1...150, step: 1)
            }
            Picker(ShellStrings.text("Video codec"), selection: $core.settings.codecPreference) {
                Text(ShellStrings.text("Automatic (recommended)")).tag(StreamingCodecPreference.automatic)
                Text("HEVC").tag(StreamingCodecPreference.hevc)
                Text("H.264").tag(StreamingCodecPreference.h264)
            }
            Toggle(ShellStrings.text("Enable HDR"), isOn: $core.settings.enableHDR)
            Toggle(ShellStrings.text("Frame pacing"), isOn: $core.settings.framePacing)
            Picker(ShellStrings.text("Audio configuration"), selection: $core.settings.audioConfiguration) {
                Text(ShellStrings.text("Stereo audio")).tag(StreamingAudioConfiguration.stereo)
                Text("5.1").tag(StreamingAudioConfiguration.surround51)
                Text("7.1").tag(StreamingAudioConfiguration.surround71)
            }
            Toggle(ShellStrings.text("Play audio on PC"), isOn: $core.settings.playAudioOnPC)
            Toggle(ShellStrings.text("Optimize game settings"), isOn: $core.settings.optimizeGameSettings)
            Toggle(ShellStrings.text("Quit app after disconnect"), isOn: $core.settings.quitAppOnDisconnect)
            Picker(ShellStrings.text("Video scaling"), selection: $core.settings.videoScaling) {
                Text(ShellStrings.text("Fit screen")).tag(StreamingVideoScaling.fit)
                Text(ShellStrings.text("Fill screen")).tag(StreamingVideoScaling.fill)
                Text(ShellStrings.text("Stretch to fill")).tag(StreamingVideoScaling.stretch)
            }
            Toggle(ShellStrings.text("Show performance stats"), isOn: $core.settings.showStats)
            Toggle(ShellStrings.text("Swap A/B and X/Y buttons"), isOn: $core.settings.swapABXYButtons)
            Toggle(ShellStrings.text("Keyboard fallback for controller"), isOn: $core.settings.keyboardFallback)
            Text(ShellStrings.text("Moonlight settings for the next connection. If the picture is black, try the H.264 codec."))
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text(ShellStrings.text("Streaming settings"))
        }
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
            Button(ShellStrings.text("Pair and open the library")) { connect() }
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
            if let layer = core.streamDisplayLayer {
                streamVideo(layer)
            }
            Label(ShellStrings.text("Streaming the Mac library"), systemImage: "tv.and.mediabox")
                .foregroundStyle(.green)
            Button(ShellStrings.text("Disconnect"), role: .destructive) { core.disconnect() }
        case .failed(let failure), .disconnected(let failure):
            Label(failure.localizedMessage(), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button(ShellStrings.text("Try again")) { connect() }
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
                    .shellTextSelectionEnabled()
            }
            HStack {
                Button(ShellStrings.text("Refresh log")) { core.refreshLog() }
                Spacer()
                Button(ShellStrings.text("Clear log"), role: .destructive) { core.clearLog() }
            }
        }
    }

    // MARK: - Stream video and input

    /// Connected: the stream takes the whole screen (landscape on iOS,
    /// no navigation or list chrome). Controls fade out and come back
    /// from the small handle in the top trailing corner.
    private func fullscreenStream(_ layer: CALayer) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let videoWidth = min(size.width, size.height * 16 / 9)
            let videoHeight = videoWidth * 9 / 16
            ZStack {
                Color.black
                StreamVideoView(layer: layer)
                    .frame(width: videoWidth, height: videoHeight)
                #if os(iOS)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleTouch(at: value.location, in: size,
                                        videoSize: CGSize(width: videoWidth, height: videoHeight),
                                        ended: false)
                        }
                        .onEnded { value in
                            handleTouch(at: value.location, in: size,
                                        videoSize: CGSize(width: videoWidth, height: videoHeight),
                                        ended: true)
                        })
                #endif
                if core.settings.showStats {
                    VStack {
                        HStack {
                            Text(core.streamStatsText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(.black.opacity(0.55))
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(12)
                }
                VStack {
                    HStack(spacing: 10) {
                        Spacer()
                        if showStreamControls {
                            Button {
                                core.refreshLog()
                                showLog = true
                            } label: {
                                Label(ShellStrings.text("Runtime log"),
                                      systemImage: "doc.text.magnifyingglass")
                            }
                            Button(role: .destructive) { core.disconnect() } label: {
                                Label(ShellStrings.text("Disconnect"), systemImage: "xmark.circle.fill")
                            }
                        }
                        Button {
                            showStreamControls.toggle()
                        } label: {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.title2)
                        }
                        .accessibilityLabel(ShellStrings.text("Streaming"))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.55))
                    .foregroundStyle(.white)
                    .padding(12)
                    Spacer()
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .background(Color.black)
        .ignoresSafeArea()
        #if os(iOS)
        // statusBarHidden / persistentSystemOverlays are unavailable in tvOS
        // (no status bar or home indicator there), so iOS only.
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        #endif
    }

    /// Keep the screen awake while streaming (moonlight-ios
    /// idleTimerDisabled), balanced on exit/disappear.
    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }

    private func setStreamOrientation(landscape: Bool) {
        #if os(iOS)
        let mask: UIInterfaceOrientationMask = landscape ? .landscape : .allButUpsideDown
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
        #endif
    }

    #if os(iOS)
    private func handleTouch(at location: CGPoint, in size: CGSize,
                             videoSize: CGSize, ended: Bool) {
        let originX = (size.width - videoSize.width) / 2
        let originY = (size.height - videoSize.height) / 2
        let x = Float(min(max((location.x - originX) / max(1, videoSize.width), 0), 1))
        let y = Float(min(max((location.y - originY) / max(1, videoSize.height), 0), 1))
        if ended {
            if touchUnsupported {
                core.sendMouseButton(pressed: false)
            } else {
                // LI_TOUCH_EVENT_UP 0x02.
                _ = core.sendTouch(eventType: 0x02, pointerId: 0, x: x, y: y)
            }
            touchActive = false
            return
        }
        if touchUnsupported {
            core.sendMousePosition(
                x: Int16(x * 1000), y: Int16(y * 1000),
                referenceWidth: 1000, referenceHeight: 1000)
            if !touchActive { core.sendMouseButton(pressed: true) }
        } else {
            // LI_TOUCH_EVENT_DOWN 0x01 / MOVE 0x03.
            let ok = core.sendTouch(
                eventType: touchActive ? 0x03 : 0x01,
                pointerId: 0, x: x, y: y)
            if !ok {
                touchUnsupported = true
                core.sendMousePosition(
                    x: Int16(x * 1000), y: Int16(y * 1000),
                    referenceWidth: 1000, referenceHeight: 1000)
                core.sendMouseButton(pressed: true)
            }
        }
        touchActive = true
    }
    #endif

    /// The hardware decode surface, 16:9, with touch return on iOS:
    /// normalized LiSendTouchEvent, falling back to absolute mouse
    /// position + left button when the host has no touch events.
    private func streamVideo(_ layer: CALayer) -> some View {
        GeometryReader { geometry in
            StreamVideoView(layer: layer)
                .frame(width: geometry.size.width,
                       height: geometry.size.width * 9 / 16)
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(1, geometry.size.width)
                        let height = max(1, geometry.size.width * 9 / 16)
                        let x = Float(min(max(value.location.x / width, 0), 1))
                        let y = Float(min(max(value.location.y / height, 0), 1))
                        if touchUnsupported {
                            core.sendMousePosition(
                                x: Int16(x * 1000), y: Int16(y * 1000),
                                referenceWidth: 1000, referenceHeight: 1000)
                            if !touchActive { core.sendMouseButton(pressed: true) }
                        } else {
                            // LI_TOUCH_EVENT_DOWN 0x01 / MOVE 0x03.
                            let ok = core.sendTouch(
                                eventType: touchActive ? 0x03 : 0x01,
                                pointerId: 0, x: x, y: y)
                            if !ok {
                                touchUnsupported = true
                                core.sendMousePosition(
                                    x: Int16(x * 1000), y: Int16(y * 1000),
                                    referenceWidth: 1000, referenceHeight: 1000)
                                core.sendMouseButton(pressed: true)
                            }
                        }
                        touchActive = true
                    }
                    .onEnded { value in
                        let width = max(1, geometry.size.width)
                        let height = max(1, geometry.size.width * 9 / 16)
                        let x = Float(min(max(value.location.x / width, 0), 1))
                        let y = Float(min(max(value.location.y / height, 0), 1))
                        if touchUnsupported {
                            core.sendMouseButton(pressed: false)
                        } else {
                            // LI_TOUCH_EVENT_UP 0x02.
                            _ = core.sendTouch(eventType: 0x02, pointerId: 0, x: x, y: y)
                        }
                        touchActive = false
                    })
                #endif
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(Color.black)
    }

    /// Poll the first extended gamepad at ~60 Hz while streaming and map
    /// it to LiSendMultiControllerEvent state. Direct-to-Mac controllers
    /// keep working untouched; this is the phone/TV return path.
    ///
    /// Controller diagnostics go to the same runtime log as discovery and
    /// video: selection/disconnection, button edges, analog activity and
    /// a five-second summary. Individual 60 Hz polls are not logged, so
    /// holding a stick cannot flush the useful connection history.
    private func pollGamepad() async {
        guard phase == .inLibrary else { return }
        StreamingLog.record("controller polling started")
        var selectedID: ObjectIdentifier?
        var selectedName = ""
        var previousState: StreamingControllerState?
        var lastAnalogState: StreamingControllerState?
        var analogActive = false
        var sentCount = 0
        var lastSummary = Date()
        var lastAnalogLog = Date.distantPast
        var loggedNoController = false
        var loggedUnsupportedSignature = ""
        var gestureDisabledController: GCController?

        // moonlight-ios: while a pad drives the stream its system
        // gestures are disabled so Home/Share reach the host instead
        // of iOS. Restored when selection changes or polling stops.
        func setSystemGesturesDisabled(_ controller: GCController?) {
            if let previous = gestureDisabledController, previous !== controller {
                for element in previous.physicalInputProfile.allElements {
                    element.preferredSystemGestureState = .enabled
                }
            }
            gestureDisabledController = controller
            if let controller {
                for element in controller.physicalInputProfile.allElements {
                    element.preferredSystemGestureState = .disabled
                }
            }
        }

        func controllerDescription(_ controller: GCController) -> String {
            let name = controller.vendorName ?? controller.productCategory
            let battery: String
            if let deviceBattery = controller.battery,
               deviceBattery.batteryState != .unknown {
                let percent = Int((deviceBattery.batteryLevel * 100).rounded())
                battery = "\(percent)% charging=\(deviceBattery.batteryState == .charging)"
            } else {
                battery = "unknown"
            }
            return "name=\(name) category=\(controller.productCategory) "
                + "attached=\(controller.isAttachedToDevice) "
                + "playerIndex=\(controller.playerIndex.rawValue) battery=\(battery)"
        }

        while !Task.isCancelled, phase == .inLibrary {
            let controllers = GCController.controllers()
            let selectedIndex = controllers.firstIndex { $0.extendedGamepad != nil }

            if let selectedIndex,
               let pad = controllers[selectedIndex].extendedGamepad {
                let controller = controllers[selectedIndex]
                let id = ObjectIdentifier(controller)
                if selectedID != id {
                    if let previousID = selectedID {
                        StreamingLog.record(
                            "controller selection changed from \(selectedName) "
                            + "id=\(String(UInt(bitPattern: previousID.hashValue), radix: 16))")
                    }
                    selectedID = id
                    selectedName = controller.vendorName ?? controller.productCategory
                    previousState = nil
                    lastAnalogState = nil
                    analogActive = false
                    sentCount = 0
                    lastSummary = Date()
                    lastAnalogLog = .distantPast
                    setSystemGesturesDisabled(controller)
                    StreamingLog.record(
                        "controller detected \(controllerDescription(controller)) "
                        + "extended=true selectedIndex=\(selectedIndex) controllers=\(controllers.count) systemGestures=disabled")
                }
                loggedNoController = false
                loggedUnsupportedSignature = ""

                var state = StreamingControllerState()
                var flags: Int32 = 0
                if pad.buttonA.isPressed { flags |= StreamingControllerState.Button.a }
                if pad.buttonB.isPressed { flags |= StreamingControllerState.Button.b }
                if pad.buttonX.isPressed { flags |= StreamingControllerState.Button.x }
                if pad.buttonY.isPressed { flags |= StreamingControllerState.Button.y }
                if pad.leftShoulder.isPressed { flags |= StreamingControllerState.Button.leftBumper }
                if pad.rightShoulder.isPressed { flags |= StreamingControllerState.Button.rightBumper }
                if pad.leftThumbstickButton?.isPressed == true { flags |= StreamingControllerState.Button.leftStick }
                if pad.rightThumbstickButton?.isPressed == true { flags |= StreamingControllerState.Button.rightStick }
                if pad.buttonMenu.isPressed { flags |= StreamingControllerState.Button.start }
                if pad.buttonOptions?.isPressed == true { flags |= StreamingControllerState.Button.back }
                if pad.buttonHome?.isPressed == true { flags |= StreamingControllerState.Button.special }
                if controller.physicalInputProfile.buttons[GCInputButtonShare]?.isPressed == true {
                    flags |= StreamingControllerState.Button.misc
                }
                if pad.dpad.up.isPressed { flags |= StreamingControllerState.Button.up }
                if pad.dpad.down.isPressed { flags |= StreamingControllerState.Button.down }
                if pad.dpad.left.isPressed { flags |= StreamingControllerState.Button.left }
                if pad.dpad.right.isPressed { flags |= StreamingControllerState.Button.right }
                state.buttonFlags = flags
                // Label-based by default; only the user's swap setting
                // exchanges positions, once (moonlight-ios default).
                state.swapABXY = core.settings.swapABXYButtons
                state.controllerType = StreamingControllerState.controllerType(
                    productCategory: controller.productCategory,
                    vendorName: controller.vendorName)
                var supported = StreamingControllerState.Button.allStandard
                if pad.buttonHome != nil { supported |= StreamingControllerState.Button.special }
                if controller.physicalInputProfile.buttons[GCInputButtonShare] != nil {
                    supported |= StreamingControllerState.Button.misc
                }
                state.supportedButtonFlags = supported
                state.leftTrigger = UInt8(min(255, max(0, pad.leftTrigger.value * 255)))
                state.rightTrigger = UInt8(min(255, max(0, pad.rightTrigger.value * 255)))
                state.leftStickX = Int16(min(32767, max(-32768, pad.leftThumbstick.xAxis.value * 32767)))
                state.leftStickY = Int16(min(32767, max(-32768, pad.leftThumbstick.yAxis.value * 32767)))
                state.rightStickX = Int16(min(32767, max(-32768, pad.rightThumbstick.xAxis.value * 32767)))
                state.rightStickY = Int16(min(32767, max(-32768, pad.rightThumbstick.yAxis.value * 32767)))

                if let previousState {
                    if previousState.buttonFlags != state.buttonFlags {
                        let pressed = StreamingControllerState.buttonNames(
                            for: state.buttonFlags & ~previousState.buttonFlags)
                        let released = StreamingControllerState.buttonNames(
                            for: previousState.buttonFlags & ~state.buttonFlags)
                        StreamingLog.record(
                            "controller buttons pressed=\(pressed.isEmpty ? "none" : pressed.joined(separator: "+")) "
                            + "released=\(released.isEmpty ? "none" : released.joined(separator: "+")) "
                            + state.logSummary)
                    }
                } else {
                    StreamingLog.record("controller first state \(state.logSummary)")
                }

                let isAnalogActive = state.leftTrigger > 12 || state.rightTrigger > 12
                    || abs(Int(state.leftStickX)) > 4_000 || abs(Int(state.leftStickY)) > 4_000
                    || abs(Int(state.rightStickX)) > 4_000 || abs(Int(state.rightStickY)) > 4_000
                let now = Date()
                if isAnalogActive != analogActive {
                    StreamingLog.record(
                        "controller analog \(isAnalogActive ? "active" : "inactive") \(state.logSummary)")
                    analogActive = isAnalogActive
                    lastAnalogState = state
                    lastAnalogLog = now
                } else if isAnalogActive, let loggedAnalogState = lastAnalogState,
                          now.timeIntervalSince(lastAnalogLog) >= 1 {
                    let materiallyChanged =
                        abs(Int(state.leftTrigger) - Int(loggedAnalogState.leftTrigger)) >= 32
                        || abs(Int(state.rightTrigger) - Int(loggedAnalogState.rightTrigger)) >= 32
                        || abs(Int(state.leftStickX) - Int(loggedAnalogState.leftStickX)) >= 8_192
                        || abs(Int(state.leftStickY) - Int(loggedAnalogState.leftStickY)) >= 8_192
                        || abs(Int(state.rightStickX) - Int(loggedAnalogState.rightStickX)) >= 8_192
                        || abs(Int(state.rightStickY) - Int(loggedAnalogState.rightStickY)) >= 8_192
                    if materiallyChanged {
                        StreamingLog.record("controller analog state \(state.logSummary)")
                        lastAnalogState = state
                        lastAnalogLog = now
                    }
                }

                core.sendController(state)
                // Right stick has no engine key; it is the mouse view.
                // Nothing sent it before, so camera never moved from the
                // pad. Quadratic response past a dead zone, ~14 px/poll
                // at full deflection (60 Hz poll).
                let rx = Double(state.rightStickX) / 32767
                let ry = Double(state.rightStickY) / 32767
                if abs(rx) > 0.15 || abs(ry) > 0.15 {
                    core.sendMouseMove(dx: Int16(rx * abs(rx) * 14),
                                       dy: Int16(-ry * abs(ry) * 14))
                }
                sentCount += 1
                previousState = state
                if now.timeIntervalSince(lastSummary) >= 5 {
                    StreamingLog.record(
                        "controller polling summary name=\(selectedName) sent=\(sentCount) "
                        + "controllers=\(controllers.count) \(state.logSummary)")
                    lastSummary = now
                }
            } else if let disconnectedID = selectedID {
                setSystemGesturesDisabled(nil)
                var removal = StreamingControllerState()
                removal.activeGamepadMask = 0
                core.sendController(removal)
                StreamingLog.record(
                    "controller disconnected name=\(selectedName) "
                    + "id=\(String(UInt(bitPattern: disconnectedID.hashValue), radix: 16)) "
                    + "sent=\(sentCount) removalMask=0 controllers=\(controllers.count)")
                selectedID = nil
                selectedName = ""
                previousState = nil
                lastAnalogState = nil
                analogActive = false
                sentCount = 0
            } else if controllers.isEmpty {
                if !loggedNoController {
                    StreamingLog.record("controller none detected")
                    loggedNoController = true
                }
                loggedUnsupportedSignature = ""
            } else {
                loggedNoController = false
                let signature = controllers.map {
                    "\($0.vendorName ?? $0.productCategory)|\($0.productCategory)"
                }.joined(separator: ",")
                if signature != loggedUnsupportedSignature {
                    let descriptions = controllers.map(controllerDescription)
                        .joined(separator: "; ")
                    StreamingLog.record(
                        "controller detected without extended gamepad count=\(controllers.count) \(descriptions)")
                    loggedUnsupportedSignature = signature
                }
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
        setSystemGesturesDisabled(nil)
        StreamingLog.record(
            "controller polling stopped selected=\(selectedName.isEmpty ? "none" : selectedName) sent=\(sentCount)")
    }

    /// Fill the launch gamepad mask from pads connected right now
    /// (moonlight-ios getConnectedGamepadMask), then connect. The
    /// settings rebuild would wipe it, so it is set at tap time.
    private func connect() {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
        var mask = 0
        for index in pads.indices.prefix(4) { mask |= 1 << index }
        core.configuration.remoteControllersBitmap = mask
        StreamingLog.record("connect tapped controllers=\(pads.count) remoteControllersBitmap=\(mask)")
        core.startPairing()
    }

    // MARK: - Hosts

    private func addHost() {
        core.addHost(address: newHost)
        newHost = ""
    }
}


#if os(iOS) || os(tvOS)
/// Embeds the transport's AVSampleBufferDisplayLayer.
private struct StreamVideoView: UIViewRepresentable {
    let layer: CALayer

    func makeUIView(context: Context) -> StreamVideoUIView {
        StreamVideoUIView(layer: layer)
    }

    func updateUIView(_ uiView: StreamVideoUIView, context: Context) {
        uiView.attach(layer)
    }
}

private final class StreamVideoUIView: UIView {
    private var videoLayer: CALayer?

    init(layer: CALayer) {
        super.init(frame: .zero)
        backgroundColor = .black
        attach(layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func attach(_ layer: CALayer) {
        guard videoLayer !== layer else { return }
        videoLayer?.removeFromSuperlayer()
        videoLayer = layer
        self.layer.addSublayer(layer)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        videoLayer?.frame = bounds
    }
}
#elseif os(macOS)
/// Embeds the transport's decode layer (nil renderer on macOS today).
private struct StreamVideoView: NSViewRepresentable {
    let layer: CALayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
