import SwiftUI

/// A ruler dragged beneath a fixed marker, for precise one-handed adjustment.
struct RulerDial: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Smallest change, and the spacing of the ticks.
    let step: Double
    let label: String
    let format: (Double) -> String

    @State private var dragStart: Double?
    private let tickSpacing = 8.0

    var body: some View {
        VStack(spacing: 6) {
            Text(format(value))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(value == 0 ? Color.white.opacity(0.7) : .sunshine)
            Canvas { context, size in
                let middle = size.width / 2
                let visible = Int(middle / tickSpacing) + 1
                let position = value / step
                let nearest = Int(position.rounded())
                for tick in (nearest - visible)...(nearest + visible) {
                    let tickValue = Double(tick) * step
                    guard tickValue >= range.lowerBound - step / 2, tickValue <= range.upperBound + step / 2 else { continue }
                    let x = middle + (Double(tick) - position) * tickSpacing
                    let isMajor = tick.isMultiple(of: 10)
                    let height = isMajor ? 18.0 : 10
                    let fade = 1 - abs(x - middle) / middle
                    context.fill(
                        Path(CGRect(x: x - 0.5, y: (size.height - height) / 2, width: tick == 0 ? 2 : 1, height: height)),
                        with: .color(.white.opacity((isMajor ? 0.9 : 0.5) * fade))
                    )
                }
                context.fill(
                    Path(roundedRect: CGRect(x: middle - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5),
                    with: .color(.sunshine)
                )
            }
            .frame(height: 32)
        }
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let start = dragStart ?? value
                    dragStart = start
                    set(start - drag.translation.width / tickSpacing * step)
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) { value = 0 }
        .sensoryFeedback(.selection, trigger: value == 0)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + step * 5)
            case .decrement: set(value - step * 5)
            @unknown default: break
            }
        }
    }

    private func set(_ newValue: Double) {
        let stepped = (newValue / step).rounded() * step
        value = min(max(stepped, range.lowerBound), range.upperBound)
    }
}
