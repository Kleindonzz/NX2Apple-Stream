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
    let onPlay: (LibraryGame) -> Void
    let onExit: () -> Void
    @EnvironmentObject var loc: Localizer
    @State private var focus = 0
    @State private var keyMonitor: Any?

    private var columns: Int { mode == .ios ? 6 : 5 }
    private var titleSize: CGFloat { mode == .ios ? 20 : 34 }
    private var nameSize: CGFloat { mode == .ios ? 14 : 20 }

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: mode == .ios ? 16 : 28) {
                HStack {
                    Text(loc.t("stream.libraryTitle"))
                        .font(.system(size: titleSize, weight: .bold))
                    Spacer()
                    Text(loc.t("stream.libraryHint"))
                        .font(.system(size: nameSize - 2))
                        .foregroundStyle(.secondary)
                    Button(loc.t("stream.libraryExit")) { onExit() }
                        .font(.system(size: nameSize - 2))
                }
                if games.isEmpty {
                    Spacer()
                    Text(loc.t("stream.libraryEmpty"))
                        .font(.system(size: nameSize + 2))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24),
                                                     count: columns), spacing: 28) {
                                ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                                    cell(game, focused: index == focus, width: geo.size.width)
                                        .id(index)
                                        .onTapGesture { focus = index; play(game) }
                                }
                            }
                            .padding(4)
                        }
                        .onChange(of: focus) { _, new in
                            withAnimation { proxy.scrollTo(new, anchor: .center) }
                        }
                    }
                }
            }
            .padding(mode == .ios ? 24 : 48)
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color.black.opacity(0.92))
            .foregroundStyle(.white)
        }
        .onAppear { watchGamepad(); watchKeys() }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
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
            .scaleEffect(focused ? 1.04 : 1)
            Text(game.customName.isEmpty ? game.name : game.customName)
                .font(.system(size: nameSize, weight: focused ? .bold : .regular))
                .lineLimit(2)
                .frame(width: cellWidth, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private func move(_ delta: Int) {
        guard !games.isEmpty else { return }
        focus = min(max(0, focus + delta), games.count - 1)
    }

    private func playFocused() {
        guard games.indices.contains(focus) else { return }
        play(games[focus])
    }

    private func play(_ game: LibraryGame) {
        guard game.isReady else { return }
        onExit()
        onPlay(game)
    }

    /// Arrow keys, Return and Escape (an NSEvent monitor: onKeyPress needs macOS 14, the app
    /// still runs on 13). Key codes: left 123, right 124, down 125, up 126, Return 36, Escape 53.
    private func watchKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 123: move(-1)
            case 124: move(1)
            case 126: move(-columns)
            case 125: move(columns)
            case 36: playFocused()
            case 53: onExit()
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
            pad.buttonA.pressedChangedHandler = { _, _, pressed in if pressed { playFocused() } }
            pad.buttonB.pressedChangedHandler = { _, _, pressed in if pressed { onExit() } }
        }
    }
}
