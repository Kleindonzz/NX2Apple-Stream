import SwiftUI
import Network

/// Streaming page (first version): find or add the Mac running NX2Apple-Stream, then pair and
/// connect into its launcher library. Discovery uses Bonjour for the Moonlight/Sunshine service
/// (_nvstream._tcp); hosts can also be added by address and are remembered.
///
/// Not yet wired: the Moonlight protocol itself (pairing handshake, RTSP, video decode and
/// rendering) lives in NXStream's Limelight/moonlight-common code (GPL-3.0). Bringing it into
/// frontend-ios makes the whole iOS app GPL-3.0 when distributed; until that integration lands,
/// connecting here explains the state instead of pretending to stream. Use NXStream meanwhile:
/// it auto-opens the NX2Apple launcher app on the Mac.
public struct StreamingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var hosts: [String] = UserDefaults.standard.stringArray(forKey: "streaming.hosts") ?? []
    @State private var discovered: [String] = []
    @State private var newHost = ""
    @State private var selected: String?
    @State private var notice: String?
    private let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: nil), using: .tcp)

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("Mac 主机") {
                    if hosts.isEmpty && discovered.isEmpty {
                        Text("未发现主机。确保 Mac 上 NX2Apple 串流已启动且在同一局域网，或在下方手动添加地址。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(discovered, id: \.self) { host in
                        row(host, discovered: true)
                    }
                    ForEach(hosts, id: \.self) { host in
                        row(host, discovered: false)
                    }
                }
                Section("手动添加") {
                    HStack {
                        TextField("Mac 的局域网地址，如 192.168.1.10", text: $newHost)
                            .autocorrectionDisabled()
                        Button("添加") { addHost() }
                            .disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let selected {
                    Section("连接") {
                        Text("已选择 \(selected)。配对时手机会显示 PIN，在 Mac 启动台设置 → 串流里输入即可。")
                        Button("连接并进入启动台游戏库") {
                            notice = "Moonlight 协议核心尚未接入 iOS 启动台（见 CHANGELOG-STREAMING）。请先用 NXStream 连接，连接后会自动进入 Mac 启动台游戏库。"
                        }
                    }
                }
                if let notice {
                    Section { Text(notice).foregroundStyle(.orange) }
                }
            }
            .navigationTitle("串流")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear { startDiscovery() }
        .onDisappear { browser.cancel() }
    }

    private func row(_ host: String, discovered: Bool) -> some View {
        Button {
            selected = host
            notice = nil
        } label: {
            HStack {
                Image(systemName: "desktopcomputer")
                Text(host)
                Spacer()
                if discovered { Text("已发现").foregroundStyle(.secondary) }
                if selected == host { Image(systemName: "checkmark") }
            }
        }
        .foregroundStyle(.primary)
    }

    private func addHost() {
        let host = newHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !hosts.contains(host) else { return }
        hosts.append(host)
        UserDefaults.standard.set(hosts, forKey: "streaming.hosts")
        newHost = ""
        selected = host
    }

    private func startDiscovery() {
        browser.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }
            DispatchQueue.main.async { discovered = names }
        }
        browser.start(queue: .main)
    }
}
