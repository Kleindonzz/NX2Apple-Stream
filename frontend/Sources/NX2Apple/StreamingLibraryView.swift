import SwiftUI
import AppKit
import GameController
import NXCore
import NXModel

/// The streaming library: what the phone or TV sees when it opens the NX2Apple Sunshine app.
/// TV mode is a 16:9 big-screen grid (large covers, large type, a clear focus ring) for viewing
/// distance; iOS mode follows the iOS launcher's landscape square-icon grid. Arrow keys, Return
/// and a gamepad D-pad/A move and start games, reusing the library's own play action.
struct StreamingLibraryView: View {
    let games: [LibraryGame]
    let mode: StreamDisplayMode
    /// A client is streaming: controller mode (cursor hidden, hover cannot steal
    /// focus). The settings preview without a client keeps the mouse.
    let controllerMode: Bool
    let onPlay: (LibraryGame) -> Void
    let onExit: () -> Void
    @EnvironmentObject var loc: Localizer
    @State private var focus = 0
    @State private var keyMonitor: Any?
    @State private var stickLatched = false
    @State private var confirmingExit = false
    @State private var notReadyFlash = false
    @State private var cursorHidden = false

    private var columns: Int { mode == .ios ? 6 : 5 }
    /// TV type and spacing scale with the 16:9 stage (designed at 1920 wide), clamped so a
    /// small window stays usable and a 4K TV still gets viewing-distance type. iOS is fixed.
    private func scale(_ stageWidth: CGFloat) -> CGFloat {
        mode == .ios ? 1 : min(1.6, max(0.6, stageWidth / 1920))
    }
    private func titleSize(_ stageWidth: CGFloat) -> CGFloat { mode == .ios ? 20 : 34 * scale(stageWidth) }
    private func nameSize(_ stageWidth: CGFloat) -> CGFloat { mode == .ios ? 14 : 20 * scale(stageWidth) }

    var body: some View {
        GeometryReader { geo in
            // TV mode is a true 16:9 stage in both dimensions, letterboxed and centred on
            // any window shape; iOS mode fills the window like the iOS launcher.
            let stageWidth = mode == .ios ? geo.size.width : min(geo.size.width, geo.size.height * 16 / 9)
            let stageHeight = mode == .ios ? geo.size.height : stageWidth * 9 / 16
            let name = nameSize(stageWidth)
            VStack(alignment: .leading, spacing: mode == .ios ? 16 : 28 * scale(stageWidth)) {
                HStack {
                    Text(loc.t("stream.libraryTitle"))
                        .font(.system(size: titleSize(stageWidth), weight: .bold))
                    Spacer()
                    Text(loc.t("stream.libraryHint"))
                        .font(.system(size: name - 2))
                        .foregroundStyle(.secondary)
                    Button(loc.t("stream.libraryExit")) { requestExit() }
                        .font(.system(size: name - 2))
                }
                if games.isEmpty {
                    Spacer()
                    Text(loc.t("stream.libraryEmpty"))
                        .font(.system(size: name + 2))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24),
                                                     count: columns), spacing: 28) {
                                ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                                    cell(game, focused: index == focus, width: stageWidth)
                                        .id(index)
                                        .onTapGesture { focus = index; play(game) }
                                        .onHover { if $0 && !controllerMode { focus = index } }
                                }
                            }
                            .padding(mode == .ios ? 4 : 14)
                        }
                        .onChange(of: focus) { new in
                            withAnimation { proxy.scrollTo(new, anchor: .center) }
                        }
                    }
                    if games.indices.contains(focus) {
                        HStack(spacing: 12) {
                            Text(games[focus].customName.isEmpty ? games[focus].name : games[focus].customName)
                                .font(.system(size: name, weight: .semibold)).lineLimit(1)
                            if !games[focus].isReady {
                                Text(loc.t("stream.libraryNotReady"))
                                    .font(.system(size: name - 2, weight: notReadyFlash ? .bold : .regular))
                                    .foregroundStyle(notReadyFlash ? Color.orange : Color.secondary)
                            }
                            Spacer()
                            Text("\(focus + 1) / \(games.count)")
                                .font(.system(size: name - 2)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(mode == .ios ? 24 : 48 * scale(stageWidth))
            .frame(width: stageWidth, height: stageHeight)
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color.black.opacity(0.92))
            .foregroundStyle(.white)
            .overlay {
                if confirmingExit {
                    VStack(spacing: 16 * scale(stageWidth)) {
                        Text(loc.t("stream.libraryExitConfirmTitle"))
                            .font(.system(size: titleSize(stageWidth) * 0.8, weight: .bold))
                        Text(loc.t("stream.libraryExitConfirmMessage"))
                            .font(.system(size: name)).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button(loc.t("stream.libraryExitCancel")) { confirmingExit = false }
                            Button(loc.t("stream.libraryExit")) { confirmingExit = false; onExit() }
                        }
                        .font(.system(size: name, weight: .semibold))
                    }
                    .padding(40 * scale(stageWidth))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
            }
        }
        .onAppear { watchGamepad(); watchKeys(); setCursorHidden(controllerMode) }
        .onChange(of: controllerMode) { setCursorHidden($0) }
        // The key monitor's closure captures this view value: reinstall it
        // when the mode (column count, exit rule) or the game list changes
        // under an open overlay, or streamed keys keep acting on the stale
        // capture (an empty first list swallowed every arrow).
        .onChange(of: mode) { _ in watchKeys() }
        .onChange(of: games.count) { count in
            focus = count == 0 ? 0 : min(focus, count - 1)
            watchKeys()
        }
        // A pad connected (or forwarded) after the overlay opens drives focus too.
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in
            watchGamepad()
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            setCursorHidden(false)
        }
    }

    private func cell(_ game: LibraryGame, focused: Bool, width: CGFloat) -> some View {
        let cellWidth = (width - (mode == .ios ? 48 : 96) - CGFloat(columns - 1) * 24) / CGFloat(columns)
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                if let url = ArtworkStore.cachedBanner(game.titleID),
                   let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.white.opacity(0.12)
                        Text(String(game.name.prefix(1)))
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: cellWidth, height: mode == .ios ? cellWidth : cellWidth * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: mode == .ios ? 14 : 18))
            .overlay(RoundedRectangle(cornerRadius: mode == .ios ? 14 : 18)
                .strokeBorder(focused ? Color.yellow : Color.clear, lineWidth: 5))
            .opacity(game.isReady ? 1 : 0.45)
            .scaleEffect(focused ? 1.04 : 1)
            .shadow(color: focused ? Color.yellow.opacity(0.45) : .clear, radius: 18)
            Text(game.customName.isEmpty ? game.name : game.customName)
                .font(.system(size: nameSize(width), weight: focused ? .bold : .regular))
                .lineLimit(2)
                .frame(width: cellWidth, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    /// Balanced NSCursor hide/unhide: controller mode shows no mouse pointer
    /// over the streamed library, and leaving always brings it back.
    private func setCursorHidden(_ hidden: Bool) {
        guard hidden != cursorHidden else { return }
        cursorHidden = hidden
        if hidden { NSCursor.hide() } else { NSCursor.unhide() }
    }

    private func move(_ delta: Int) {
        guard !games.isEmpty else { return }
        if delta == -columns {
            // Up from the first row stays put instead of jumping to the first cell.
            guard focus >= columns else { return }
            focus -= columns
        } else if delta == columns {
            // Down keeps the column: same column in the last row, else the last cell.
            let target = focus + columns
            if target < games.count { focus = target }
            else if focus / columns < (games.count - 1) / columns { focus = games.count - 1 }
        } else {
            focus = min(max(0, focus + delta), games.count - 1)
        }
    }

    private func playFocused() {
        guard games.indices.contains(focus) else { return }
        play(games[focus])
    }

    /// Leaving the big screen asks first in TV mode (a stray B/Escape on the couch should
    /// not drop the stream library); iOS mode exits at once like the iOS launcher.
    private func requestExit() {
        if mode == .ios { onExit() } else { confirmingExit = true }
    }

    private func play(_ game: LibraryGame) {
        guard game.isReady else {
            // Say why nothing started instead of swallowing the press.
            notReadyFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { notReadyFlash = false }
            return
        }
        onExit()
        onPlay(game)
    }

    /// Arrow keys/WASD, Return/J, Escape/Backspace/K (an NSEvent monitor: onKeyPress needs
    /// WASD/J/K are what a streamed pad's keyboard fallback sends (the engine's
    /// default game keys), so the library navigates on the same keys a game uses.
    /// macOS 14, the app still runs on 13). Key codes: left 123, right 124, down 125,
    /// up 126, Return 36, Escape 53, Delete/Backspace 51. Backspace is what a streamed
    /// client's B/Back sends: Escape is macOS's own exit-full-screen key, taken by the
    /// system before this monitor, so the pad's back must arrive as a key with no system
    /// action and be consumed here as back. Escape stays for a local keyboard.
    private func watchKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if controllerMode {
                RuntimeLog.record("streaming library key \(event.keyCode) focus=\(focus)/\(games.count)")
            }
            if confirmingExit {
                switch event.keyCode {
                case 36, 76, 38: if !event.isARepeat { confirmingExit = false; onExit() }
                case 53, 51, 40: if !event.isARepeat { confirmingExit = false }
                default: return event
                }
                return nil
            }
            switch event.keyCode {
            case 123, 0: move(-1)
            case 124, 2: move(1)
            case 126, 13: move(-columns)
            case 125, 1: move(columns)
            case 36, 76, 38: if !event.isARepeat { playFocused() }
            case 53, 51, 40: if !event.isARepeat { requestExit() }
            default: return event
            }
            return nil
        }
    }

    /// A gamepad connected to this Mac (or forwarded by the client) drives the same focus.
    private func watchGamepad() {
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            pad.dpad.left.pressedChangedHandler = { _, _, pressed in if pressed { move(-1) } }
            pad.dpad.right.pressedChangedHandler = { _, _, pressed in if pressed { move(1) } }
            pad.dpad.up.pressedChangedHandler = { _, _, pressed in if pressed { move(-columns) } }
            pad.dpad.down.pressedChangedHandler = { _, _, pressed in if pressed { move(columns) } }
            pad.buttonA.pressedChangedHandler = { _, _, pressed in if pressed { if confirmingExit { confirmingExit = false; onExit() } else { playFocused() } } }
            pad.buttonB.pressedChangedHandler = { _, _, pressed in if pressed { if confirmingExit { confirmingExit = false } else { requestExit() } } }
            // Left stick mirrors the D-pad, edge-triggered past a threshold so one
            // push moves one cell instead of racing across the grid.
            pad.leftThumbstick.valueChangedHandler = { _, x, y in
                let step = (abs(x) > 0.6, abs(y) > 0.6)
                if step.0 && !stickLatched { move(x > 0 ? 1 : -1) }
                else if step.1 && !stickLatched { move(y > 0 ? -columns : columns) }
                stickLatched = step.0 || step.1
            }
        }
    }
}
