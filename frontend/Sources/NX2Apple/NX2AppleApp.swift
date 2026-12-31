import SwiftUI
import NXCore
import NXLauncher

/// The terminal switches run before any window exists: `--install-shell` is the shell install of Route C without the GUI
/// (ShellInstall.swift). Everything else starts the app.
@main
enum Entry {
    static func main() {
        RuntimeLog.install()   // full runtime log from process start to exit
        if CommandLine.arguments.contains("--install-shell") {
            exit(ShellCLI.run(Array(CommandLine.arguments.dropFirst())))
        }
        // The state gallery (#1459) is its own app: no launcher window, session, migration, sync or update check is made.
        if GalleryMode.requested {
            GalleryApp.main()
            return
        }
        // A shared app's folder that an older version made inside the output folder moves to Application Support once (#427).
        // Here and not in the stores: a test that builds the stores must never move a folder in the real home.
        ShellRootMigration.migrateSavedRoot()
        NX2AppleApp.main()
    }
}

struct NX2AppleApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var console = ConsoleCoordinator()
    @StateObject private var session = LauncherSession()

    var body: some Scene {
        WindowGroup("NX2Apple") {
            if let name = ProcessInfo.processInfo.environment["NSPB_ONBOARDING_DEMO"],
               let scenario = MockOnboardingDriver.Scenario(rawValue: name) {
                OnboardingDemoHost(scenario: scenario)
            } else if let scenario = ProcessInfo.processInfo.environment["NSPB_CONSOLE_DEMO"].flatMap(MockConsoleDriver.Scenario.init(rawValue:)) {
                ConsoleDemoView(scenario: scenario)
            } else { RootView(shared: session, console: console) }
        }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1280, height: 900)
            .windowResizability(.automatic)
            .commands {
                // View → Console Mode. Command-Option-K: Control-Command-F is the system's full screen, and the others are taken by Find and Show Colors.
                CommandGroup(after: .toolbar) {
                    Button(L10n.string(console.active ? "console.menuLeave" : "console.entry", Lang.initial())) { console.toggle() }
                        .keyboardShortcut("k", modifiers: [.command, .option]).disabled(!console.available && !console.active)
                }
            }
    }
}

/// `swift run` starts a bare executable with no Info.plist, which macOS does not treat as a
/// regular app: no Dock icon, and the window can stay hidden behind the terminal. Inside the
/// .app bundle this changes nothing.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// True when the quit waits: console mode asks before a game paused in the background quits, and quits the launcher once it has (#952).
    @MainActor static var deferTermination: () -> Bool = { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Self.deferTermination() } ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // A streaming client started the "NX2Apple" Sunshine app: come to the front full screen,
        // and tell the launcher view to show the library, so the stream is the game library.
        // The store's session poll posts the same name locally, so a resumed session (whose
        // app command never runs again) presents full screen too. Presenting is idempotent:
        // an already full-screen window is left alone.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(StreamingPresent.distributedName), object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: StreamingPresent.notification, object: nil)
        }
        NotificationCenter.default.addObserver(
            forName: StreamingPresent.notification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.presentLauncher(force: true) }
        }
        // While a client streams, the store re-posts ensure every poll: a
        // second connection that resumes a session the poll never saw end
        // fires no start edge and runs no app command, so nothing presented
        // the launcher. Ensuring is a no-op once front and full screen, and
        // attempts are cooled down so a denied activation cannot spam. It
        // must never fight the person at the Mac, though: a manual full
        // screen exit or switching to another app suppresses ensure until
        // the next fresh start edge (force), so the launcher cannot drag
        // itself back full screen / to the front after a disconnect the
        // poll has not seen end yet (Sunshine stays BUSY in resume state).
        NotificationCenter.default.addObserver(
            forName: StreamingPresent.ensureNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.presentLauncher(force: false) }
        }
        // Disconnect cancels full screen unconditionally (user rule): the
        // earlier "only if streaming entered it" guard left the launcher
        // full screen whenever the window was already full screen at
        // connect time (e.g. left over from the previous session).
        NotificationCenter.default.addObserver(
            forName: StreamingPresent.endedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.leaveFullScreen() }
        }
        // A game launched for the streaming client owns the front until
        // it exits: leave full screen and suppress every present/ensure
        // (even a fresh connect's force) so the launcher window cannot
        // sit over the game eating the pad's keyboard fallback.
        NotificationCenter.default.addObserver(
            forName: StreamingPresent.gameLaunchedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.gameRunningForStream = true
                Self.ensureSuppressed = true
                Self.pendingPresent = false; Self.pendingPresentForce = false
                RuntimeLog.record("streaming game launched: launcher yields front/full screen")
                Self.leaveFullScreen()
            }
        }
        NotificationCenter.default.addObserver(
            forName: StreamingPresent.gameEndedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.gameRunningForStream = false
                Self.ensureSuppressed = false
                RuntimeLog.record("streaming game ended: launcher may present again")
            }
        }
        // Full-screen transitions are animated and styleMask keeps
        // .fullScreen until an exit finishes: a present landing mid-exit
        // used to see .fullScreen, skip the toggle, and end up windowed.
        // Track the direction and replay the pending request at didEnter /
        // didExit instead.
        let transitions: [(Notification.Name, FullScreenTransition)] = [
            (NSWindow.willEnterFullScreenNotification, .entering),
            (NSWindow.willExitFullScreenNotification, .exiting),
        ]
        for (name, transition) in transitions {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    Self.fullScreenTransition = transition
                    if transition == .exiting {
                        if Self.leavingForDisconnect { Self.leavingForDisconnect = false }
                        else { Self.ensureSuppressed = true; Self.pendingPresent = false }
                    }
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.ensureSuppressed = true }
        }
        // Coming back to the launcher ends the suppression: a transient
        // resign (system dialog, permission prompt) during a stream used
        // to suppress ensure for the rest of the session, so the window
        // never re-presented and streamed keys went to the other app.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if !Self.gameRunningForStream { Self.ensureSuppressed = false }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.fullScreenTransition = .none
                if Self.pendingLeave { Self.pendingLeave = false; Self.leaveFullScreen() }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.fullScreenTransition = .none
                if Self.pendingPresent {
                    let force = Self.pendingPresentForce
                    Self.pendingPresent = false; Self.pendingPresentForce = false
                    if force || !Self.ensureSuppressed { Self.presentLauncher(force: force) }
                }
            }
        }
    }

    private enum FullScreenTransition { case none, entering, exiting }
    @MainActor private static var fullScreenTransition = FullScreenTransition.none
    @MainActor private static var pendingPresent = false
    @MainActor private static var pendingPresentForce = false
    @MainActor private static var pendingLeave = false
    @MainActor private static var ensureSuppressed = false
    @MainActor private static var gameRunningForStream = false
    @MainActor private static var leavingForDisconnect = false
    @MainActor private static var lastPresentAttempt = Date.distantPast

    @MainActor private static func launcherWindow() -> NSWindow? {
        [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.first { $0.canBecomeMain }
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
            ?? NSApp.windows.first { $0.canBecomeMain }
    }

    /// Brings the launcher to the front, full screen, for a streaming
    /// client. `force` is a fresh start edge; an unforced ensure only
    /// repairs a window that is not presented, at most every five seconds.
    @MainActor private static func presentLauncher(force: Bool) {
        if gameRunningForStream { return }
        if force { ensureSuppressed = false }
        else if ensureSuppressed { return }
        guard let window = launcherWindow() else { return }
        if NSApp.isActive, window.isKeyWindow, window.styleMask.contains(.fullScreen),
           fullScreenTransition != .exiting {
            pendingPresent = false
            return
        }
        let now = Date()
        if !force, now.timeIntervalSince(lastPresentAttempt) < 5 { return }
        lastPresentAttempt = now
        pendingLeave = false
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        switch fullScreenTransition {
        case .entering: break   // already heading full screen
        case .exiting: pendingPresent = true; pendingPresentForce = force   // replay once the exit lands
        case .none:
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    @MainActor private static func leaveFullScreen() {
        pendingPresent = false; pendingPresentForce = false
        guard let window = launcherWindow() else { return }
        switch fullScreenTransition {
        case .entering: pendingLeave = true   // replay once the entry lands
        case .exiting: break   // already leaving
        case .none:
            if window.styleMask.contains(.fullScreen) {
                leavingForDisconnect = true
                window.toggleFullScreen(nil)
            }
        }
    }

    /// The Dock icon once the last window was closed. The app stays running on purpose (a build and its log outlive the window
    /// that started them), but on macOS 27.2 SwiftUI's own reopen makes no window for this app: it comes forward with no window
    /// at all, so the app looked dead from the Dock. The File menu's New Window does open one, so the reopen performs that item
    /// unless SwiftUI made a window by itself in the meantime.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }), let main = NSApp.mainMenu else { return }
            Self.performNewWindow(in: main)
        }
        return true
    }

    /// Performs the first menu item with the Command-N key equivalent that has an action: SwiftUI's New Window of the launcher's
    /// WindowGroup, whose title follows the interface language and so cannot be matched by its text. Returns whether one was found.
    @discardableResult
    static func performNewWindow(in menu: NSMenu) -> Bool {
        for top in menu.items {
            guard let submenu = top.submenu else { continue }
            for (index, item) in submenu.items.enumerated() where item.keyEquivalent == "n" && item.action != nil {
                submenu.performActionForItem(at: index)
                return true
            }
        }
        return false
    }
}
