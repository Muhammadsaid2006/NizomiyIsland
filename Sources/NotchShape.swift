import SwiftUI

// Seamless Apple-style concave-top Dynamic Island shape (cubic Bezier top ears, zero top border artifacts)
struct DynamicIslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tr = min(topRadius, rect.width * 0.14, rect.height * 0.42)
        let br = min(bottomRadius, (rect.width - tr * 2) * 0.5, max(0, rect.height - tr))

        // Start flush against top-left screen bezel
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Smooth concave left ear flowing seamlessly from the MacBook lid bezel
        path.addCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control1: CGPoint(x: rect.minX + tr * 0.62, y: rect.minY),
            control2: CGPoint(x: rect.minX + tr, y: rect.minY + tr * 0.38)
        )

        // Left vertical edge
        path.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))

        // Smooth bottom-left continuous corner
        path.addCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control1: CGPoint(x: rect.minX + tr, y: rect.maxY - br * 0.42),
            control2: CGPoint(x: rect.minX + tr + br * 0.42, y: rect.maxY)
        )

        // Bottom horizontal edge
        path.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))

        // Smooth bottom-right continuous corner
        path.addCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control1: CGPoint(x: rect.maxX - tr - br * 0.42, y: rect.maxY),
            control2: CGPoint(x: rect.maxX - tr, y: rect.maxY - br * 0.42)
        )

        // Right vertical edge
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))

        // Smooth concave right ear
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: rect.maxX - tr, y: rect.minY + tr * 0.38),
            control2: CGPoint(x: rect.maxX - tr * 0.62, y: rect.minY)
        )

        path.closeSubpath()
        return path
    }
}

// Crisp, low-CPU animated equalizer bars (zero @State macro dependency)
struct AudioWaveView: View {
    let active: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                bar(active ? 0.28 + 0.72 * abs(sin(t * 5.6)) : 0.24)
                bar(active ? 0.22 + 0.78 * abs(sin(t * 4.3 + 1.1)) : 0.24)
                bar(active ? 0.30 + 0.70 * abs(sin(t * 6.2 + 2.2)) : 0.24)
                bar(active ? 0.24 + 0.76 * abs(sin(t * 4.8 + 0.6)) : 0.24)
            }
            .frame(height: 12)
        }
    }

    private func bar(_ level: Double) -> some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(tint.opacity(0.92))
            .frame(width: 2.1, height: max(2.4, 12 * level))
    }
}

// Clean native macOS-style seekable track scrubber
struct TrackScrubber: View {
    let elapsed: Double
    let duration: Double
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let frac = duration > 0 ? min(1.0, max(0.0, elapsed / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 4)
                Capsule()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: max(4, geo.size.width * frac), height: 4)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        guard duration > 0 else { return }
                        let pct = min(1.0, max(0.0, value.location.x / max(1, geo.size.width)))
                        onSeek(pct * duration)
                    }
            )
        }
        .frame(height: 14)
    }
}
