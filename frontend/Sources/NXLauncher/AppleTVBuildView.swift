import SwiftUI
import NXCore
import NXModel

/// The tvOS launcher build page: builds the Apple TV launcher (frontend-ios extended to tvOS,
/// Moonlight streaming inside) and installs it on a paired Apple TV. No game is built and no
/// game data is transferred: games and data stay on this Mac, the TV only streams the library.
/// Signing uses the Mac's Xcode account; pairing and Developer Mode on the TV are prerequisites
/// the page checks and names instead of failing silently.
package struct AppleTVBuildView: View {
    @ObservedObject var store: SunshineStore
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss

    package init(store: SunshineStore) {
        self.store = store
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
            HStack {
                Text(loc.t("stream.clientTarget"))
                Spacer()
                LauncherSegmented(options: [("ios", "iOS"), ("tvos", "Apple TV")],
                                  selection: store.clientTarget.rawValue) { raw in
                    if let target = SunshineStore.ClientTarget(rawValue: raw) { store.clientTarget = target }
                }
                .compactFrame(minWidth: 220)
                .accessibilityLabel(loc.t("stream.clientTarget"))
            }
            GroupBox(loc.t("stream.appleTVDevices")) {
                if store.appleTVs.isEmpty {
                    Text(loc.t("stream.appleTVHint"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(store.appleTVs, id: \.self) { device in
                            Label(device, systemImage: "appletv")
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let status = store.appleTVStatus {
                Text(statusText(status))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(loc.t("stream.refresh")) { store.refreshAppleTVs() }
                Spacer()
                if store.busy { DSSpinner() }
                Button(loc.t("stream.appleTVBuild")) { store.buildInstallAppleTV() }
                .disabled(store.busy)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { store.refreshAppleTVs() }
    }

    private func statusText(_ status: String) -> String {
        let key = "stream.appleTVStatus." + status
        let text = loc.t(key)
        return text == key ? status : text
    }
}
