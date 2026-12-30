import SwiftUI

// Seamless Apple MacBook bezel-connected Dynamic Island shape (y = 0 flush against top bezel).
// - When topRadius == 0 (exact hardware notch width, e.g. 156pt): straight continuous vertical walls
//   flowing seamlessly down from the physical MacBook notch with zero sideways overhang over ^ Live Activities.
// - When topRadius > 0 (expanded / cards / HUDs): smooth concave cubic-Bezier top ears merging
//   organically into the top MacBook screen bezel.
struct DynamicIslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var minWidth: CGFloat = 156
    var minHeight: CGFloat = 28

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Never allow spring bounce to shrink the island INSIDE the physical MacBook hardware notch!
        let safeW = max(minWidth, rect.width)
        let safeH = max(minHeight, rect.height)
        let tr = max(0, min(topRadius, safeW * 0.14, safeH * 0.40))
        let br = max(0, min(bottomRadius, max(0, safeW - tr * 2) * 0.5, max(0, safeH - tr)))

        let minX = rect.midX - safeW * 0.5
        let maxX = rect.midX + safeW * 0.5
        let minY = rect.minY
        let maxY = rect.minY + safeH

        // Flush top-left against screen bezel
        path.move(to: CGPoint(x: minX, y: minY))

        if tr > 0.25 {
            // Smooth concave left ear flowing seamlessly from the MacBook lid bezel
            path.addCurve(
                to: CGPoint(x: minX + tr, y: minY + tr),
                control1: CGPoint(x: minX + tr * 0.62, y: minY),
                control2: CGPoint(x: minX + tr, y: minY + tr * 0.38)
            )
        }

        // Left vertical edge
        path.addLine(to: CGPoint(x: minX + tr, y: maxY - br))

        // Smooth bottom-left continuous corner
        path.addCurve(
            to: CGPoint(x: minX + tr + br, y: maxY),
            control1: CGPoint(x: minX + tr, y: maxY - br * 0.42),
            control2: CGPoint(x: minX + tr + br * 0.42, y: maxY)
        )

        // Bottom horizontal edge
        path.addLine(to: CGPoint(x: maxX - tr - br, y: maxY))

        // Smooth bottom-right continuous corner
        path.addCurve(
            to: CGPoint(x: maxX - tr, y: maxY - br),
            control1: CGPoint(x: maxX - tr - br * 0.42, y: maxY),
            control2: CGPoint(x: maxX - tr, y: maxY - br * 0.42)
        )

        // Right vertical edge
        path.addLine(to: CGPoint(x: maxX - tr, y: minY + tr))

        if tr > 0.25 {
            // Smooth concave right ear
            path.addCurve(
                to: CGPoint(x: maxX, y: minY),
                control1: CGPoint(x: maxX - tr, y: minY + tr * 0.38),
                control2: CGPoint(x: maxX - tr * 0.62, y: minY)
            )
        }

        path.closeSubpath()
        return path
    }
}

// iOS Dynamic Island liquid content reveal (smooth scale + gaussian blur dissolve, zero @State)
struct LiquidContentModifier: ViewModifier {
    let scale: CGFloat
    let blurRadius: CGFloat
    let opacity: Double
    let offsetY: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .top)
            .offset(y: offsetY)
            .blur(radius: blurRadius)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static var liquidReveal: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LiquidContentModifier(scale: 0.86, blurRadius: 5.5, opacity: 0.0, offsetY: -6),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            ),
            removal: .modifier(
                active: LiquidContentModifier(scale: 0.90, blurRadius: 3.5, opacity: 0.0, offsetY: -4),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            )
        )
    }

    static var liquidPill: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LiquidContentModifier(scale: 0.92, blurRadius: 3.0, opacity: 0.0, offsetY: -3),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            ),
            removal: .modifier(
                active: LiquidContentModifier(scale: 0.94, blurRadius: 2.0, opacity: 0.0, offsetY: -3),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            )
        )
    }

    // Silky Apple Music–style vertical karaoke glide (zero blur — razor-sharp SF Pro typography!)
    static var lyricGlide: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LiquidContentModifier(scale: 0.96, blurRadius: 0.0, opacity: 0.0, offsetY: 11),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            ),
            removal: .modifier(
                active: LiquidContentModifier(scale: 0.96, blurRadius: 0.0, opacity: 0.0, offsetY: -11),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            )
        )
    }
}

// Crisp, low-CPU animated equalizer bars (zero @State macro dependency)
struct AudioWaveView: View {
    let active: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.14, paused: !active)) { context in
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
