import SwiftUI
import MoonlightCore
#if os(iOS)
import UIKit
#endif

/// Full runtime log page, reachable from the library top toolbar (left of
/// the streaming button) without opening the streaming page: the persisted
/// log file tail (previous sessions included) covering streaming,
/// controller, audio and video records, with its path, selectable text and
/// copy/share/refresh/clear, opening scrolled to the newest line. The
/// actions live in a bottom bar that is always reachable, not under the
/// log text. Clear erases the file too (with confirmation), so a fresh
/// reproduction can be captured from an empty log.
public struct StreamingRuntimeLogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var logText = ""
    @State private var logPath: String?
    @State private var confirmingClear = false

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let logPath {
                            Text(logPath)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .shellTextSelectionEnabled()
                                .accessibilityIdentifier("runtimeLog.path")
                        }
                        if logText.isEmpty {
                            Text(ShellStrings.text("No log yet. Start discovery or pairing and the stages will appear here."))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("runtimeLog.empty")
                        } else {
                            Text(logText)
                                .font(.system(.caption, design: .monospaced))
                                .lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .shellTextSelectionEnabled()
                                .accessibilityIdentifier("runtimeLog.text")
                        }
                        Color.clear.frame(height: 1).id("runtimeLog.bottom")
                    }
                    .padding()
                }
                .navigationTitle(ShellStrings.text("Runtime log"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ShellStrings.text("Close")) { dismiss() }
                            .accessibilityIdentifier("runtimeLog.close")
                    }
                }
                .safeAreaInset(edge: .bottom) { actionBar }
                .confirmationDialog(
                    ShellStrings.text("Clear the runtime log?"),
                    isPresented: $confirmingClear, titleVisibility: .visible
                ) {
                    Button(ShellStrings.text("Clear log"), role: .destructive) {
                        StreamingLog.clearAll()
                        logText = ""
                    }
                    .accessibilityIdentifier("runtimeLog.clearConfirm")
                    Button(ShellStrings.text("Cancel"), role: .cancel) {}
                } message: {
                    Text(ShellStrings.text("The log file and the in-memory copy are erased. This cannot be undone."))
                }
                .onAppear {
                    refresh()
                    scrollToBottom(proxy)
                }
                .onChange(of: logText) { _, _ in scrollToBottom(proxy) }
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 16) {
            Button(ShellStrings.text("Refresh log")) { refresh() }
                .accessibilityIdentifier("runtimeLog.refresh")
            #if os(iOS)
            Button(ShellStrings.text("Copy log")) {
                UIPasteboard.general.string = copyText
            }
            .disabled(logText.isEmpty)
            .accessibilityIdentifier("runtimeLog.copy")
            ShareLink(item: copyText) {
                Text(ShellStrings.text("Share log"))
            }
            .disabled(logText.isEmpty)
            .accessibilityIdentifier("runtimeLog.share")
            #endif
            Spacer()
            Button(ShellStrings.text("Clear log"), role: .destructive) {
                confirmingClear = true
            }
            .disabled(logText.isEmpty)
            .accessibilityIdentifier("runtimeLog.clear")
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .shellBarBackground()
    }

    private var copyText: String {
        guard let logPath else { return logText }
        return "log file: \(logPath)\n" + logText
    }

    private func refresh() {
        let tail = StreamingLog.fileTail()
        logPath = StreamingLog.filePath
        logText = tail.isEmpty ? StreamingLog.snapshot() : tail
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        // After the refreshed text has laid out, not in the same pass.
        DispatchQueue.main.async {
            proxy.scrollTo("runtimeLog.bottom", anchor: .bottom)
        }
    }
}
