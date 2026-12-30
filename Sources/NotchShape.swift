import SwiftUI

// True Apple concave-top Dynamic Island / Notch geometry with smooth animatable morphing

struct DynamicIslandShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tr = min(topCornerRadius, rect.width * 0.2, rect.height * 0.45)
        let br = min(bottomCornerRadius, (rect.width - tr * 2) * 0.5, rect.height * 0.65)

        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Concave top-left ear flowing seamlessly from screen bezel
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control: CGPoint(x: rect.minX + tr, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        // Smooth bottom-left corner
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + tr, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        // Smooth bottom-right corner
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - tr, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        // Concave top-right ear
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - tr, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

// Smooth GPU-friendly equalizer waveform (no @State macro needed)
struct AudioWaveView: View {
    let active: Bool
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                bar(active ? 0.28 + 0.72 * abs(sin(t * 5.8)) : 0.22)
                bar(active ? 0.22 + 0.78 * abs(sin(t * 4.5 + 1.1)) : 0.22)
                bar(active ? 0.30 + 0.70 * abs(sin(t * 6.4 + 2.2)) : 0.22)
                bar(active ? 0.24 + 0.76 * abs(sin(t * 5.0 + 0.6)) : 0.22)
            }
            .frame(height: 13)
        }
    }

    private func bar(_ level: Double) -> some View {
        RoundedRectangle(cornerRadius: 1.2)
            .fill(LinearGradient(colors: [accent, accent.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            .frame(width: 2.3, height: max(2.6, 13 * level))
    }
}

// Interactive seekable scrubber bar
struct TrackScrubber: View {
    let elapsed: Double
    let duration: Double
    let accent: Color
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let frac = duration > 0 ? min(1.0, max(0.0, elapsed / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: 4.5)
                Capsule()
                    .fill(accent)
                    .frame(width: max(4, geo.size.width * frac), height: 4.5)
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
