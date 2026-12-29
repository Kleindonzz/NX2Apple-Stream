import SwiftUI
import ShellUI

/// Apple TV launcher (first version): the same frontend-ios shell package as the iOS shared
/// launcher, extended to tvOS. It opens on the streaming page: connect to the Mac and go
/// straight into the Mac launcher's game library (16:9 big-screen presentation on the host).
/// Local game frameworks are iOS builds and do not run on tvOS, so this target links ShellUI
/// only; Moonlight protocol integration is shared with the iOS launcher work.
@main
struct DmShellTVApp: App {
    var body: some Scene {
        WindowGroup {
            StreamingView()
        }
    }
}
