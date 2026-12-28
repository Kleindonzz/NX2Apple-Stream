import Foundation
import Combine
import NXCore

/// Settings, General, "Streaming": Sunshine on this Mac, started and stopped from the launcher, so the
/// NXStream client on the phone or TV can pair with it and show this Mac (and the game running on it).
/// The store owns the state the card shows. The process work is `SunshineHosting` in NXCore, and opening
/// the pairing page reaches the store as a closure, because that is AppKit's.
@MainActor package final class SunshineStore: ObservableObject {
    /// Sunshine's own web UI, where the client's pairing PIN is typed.
    package static let pairingURL = URL(string: "https://localhost:47990")!
    /// Where the macOS build comes from when Sunshine is not installed yet.
    package static let downloadURL = URL(string: "https://github.com/LizardByte/Sunshine/releases")!

    @Published package private(set) var state: SunshineState = .missing
    @Published package private(set) var lanAddress: String?
    @Published package private(set) var busy = false
    /// The last start that LaunchServices refused, shown on the card instead of pretending it worked.
    @Published package private(set) var startFailed = false

    private let host: SunshineHosting
    private let openURL: (URL) -> Void

    package init(host: SunshineHosting = SystemSunshineHost(), openURL: @escaping (URL) -> Void) {
        self.host = host
        self.openURL = openURL
    }

    /// Reads the install, the process and the address again. The card calls it when it appears, and the
    /// actions call it after they run, because Sunshine takes a moment to come up or go away.
    @discardableResult
    package func refresh() -> Task<Void, Never> {
        let host = host
        return Task {
            let found = await Task.detached { (host.locate(), host.isRunning(), host.lanAddress()) }.value
            apply(path: found.0, running: found.1, address: found.2)
        }
    }

    package func start() {
        guard !busy, let path = state.path, !state.isRunning else { return }
        busy = true
        startFailed = false
        let host = host
        Task {
            let refused = await Task.detached { () -> Bool in
                do { try host.start(path: path); return false } catch { return true }
            }.value
            startFailed = refused
            await settle(untilRunning: !refused)
            busy = false
        }
    }

    package func stop() {
        guard !busy, state.isRunning else { return }
        busy = true
        let host = host
        Task {
            await Task.detached { host.stop() }.value
            await settle(untilRunning: false)
            busy = false
        }
    }

    /// The pairing page only answers while Sunshine runs, so the card offers it only then.
    package func openPairing() {
        guard state.isRunning else { return }
        openURL(Self.pairingURL)
    }

    package func openDownload() {
        openURL(Self.downloadURL)
    }

    /// Polls a few times after a start or stop, until the process state matches or the tries run out.
    private func settle(untilRunning wanted: Bool) async {
        for _ in 0..<10 {
            await refresh().value
            if state.isRunning == wanted { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        await refresh().value
    }

    private func apply(path: String?, running: Bool, address: String?) {
        lanAddress = address
        guard let path else { state = .missing; return }
        state = running ? .running(path: path) : .stopped(path: path)
    }
}
