import SwiftUI

/// tvOS stand-ins for SwiftUI modifiers that are unavailable in tvOS, so call
/// sites stay one line on every platform: on iOS/macOS they apply the real
/// modifier, on tvOS they are the identity (tvOS has no text selection, no
/// list row separators to hide and no scroll-content background to clear;
/// ShapeStyle.bar is likewise unavailable in tvOS, so the bar background
/// falls back to the regular material there).
extension View {
    @ViewBuilder func shellTextSelectionEnabled() -> some View {
        #if os(tvOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }

    @ViewBuilder func shellListRowSeparatorHidden() -> some View {
        #if os(tvOS)
        self
        #else
        listRowSeparator(.hidden)
        #endif
    }

    @ViewBuilder func shellBarBackground() -> some View {
        #if os(tvOS)
        background(.regularMaterial)
        #else
        background(.bar)
        #endif
    }

    @ViewBuilder func shellScrollContentBackgroundHidden() -> some View {
        #if os(tvOS)
        self
        #else
        scrollContentBackground(.hidden)
        #endif
    }
}
