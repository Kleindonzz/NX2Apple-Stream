#if os(tvOS)
import SwiftUI

/// tvOS stand-in for SwiftUI's `Slider`, which is unavailable in tvOS: the same
/// value/in/step call sites (rumble, viewport, game range rows, stream bitrate)
/// render as focusable minus/plus buttons around a track, so the Siri Remote
/// and a controller can adjust them. Only the Double form the shell uses.
struct Slider: View {
    @Binding var value: Double
    var bounds: ClosedRange<Double>
    var step: Double

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double = 1) {
        _value = value
        self.bounds = bounds
        self.step = step
    }

    private var fraction: Double {
        let span = bounds.upperBound - bounds.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - bounds.lowerBound) / span, 0), 1)
    }

    private func adjust(_ delta: Double) {
        value = min(max(value + delta, bounds.lowerBound), bounds.upperBound)
    }

    var body: some View {
        HStack(spacing: 16) {
            Button { adjust(-step) } label: {
                Image(systemName: "minus.circle.fill")
            }
            .disabled(value <= bounds.lowerBound)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(ShellPalette.cream)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 8)
            Button { adjust(step) } label: {
                Image(systemName: "plus.circle.fill")
            }
            .disabled(value >= bounds.upperBound)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(step)
            case .decrement: adjust(-step)
            @unknown default: break
            }
        }
    }
}
#endif
