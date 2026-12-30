import SwiftUI

// Under-Notch Apple OLED Dynamic Island Shape:
// Keeps the top menu-bar strip (y = 0 .. neckHeight) STRICTLY inside the physical MacBook
// hardware notch (neckWidth), so the macOS 27.3 Live Activities chevron (^) and menu bar icons
// to the left and right of the notch are NEVER covered or blocked!
// Below neckHeight, a smooth matte OLED capsule flows down seamlessly from the hardware notch.
struct UnderNotchIslandShape: Shape {
    var neckWidth: CGFloat
    var neckHeight: CGFloat
    var bodyWidth: CGFloat
    var bodyHeight: CGFloat
    var cornerRadius: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get {
            AnimatablePair(AnimatablePair(bodyWidth, bodyHeight), cornerRadius)
        }
        set {
            bodyWidth = newValue.first.first
            bodyHeight = newValue.first.second
            cornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let nHalf = max(20, neckWidth * 0.5)
        let bHeight = max(0, bodyHeight)
        let bWidth = max(neckWidth, bodyWidth)
        let bHalf = bWidth * 0.5

        // Idle: blend invisibly inside the physical MacBook hardware notch
        if bHeight <= 0.5 {
            let notchRect = CGRect(x: cx - nHalf, y: 0, width: nHalf * 2, height: neckHeight)
            path.addRoundedRect(in: notchRect, cornerSize: CGSize(width: 8, height: 8))
            return path
        }

        // Case A: Narrow chin (same width as hardware notch) — seamless vertical extension
        if bHalf <= nHalf + 2 {
            let r = max(4, min(cornerRadius, nHalf * 0.85, bHeight))
            let totalH = neckHeight + bHeight
            path.move(to: CGPoint(x: cx - nHalf, y: 0))
            path.addLine(to: CGPoint(x: cx - nHalf, y: totalH - r))
            path.addCurve(
                to: CGPoint(x: cx - nHalf + r, y: totalH),
                control1: CGPoint(x: cx - nHalf, y: totalH - r * 0.42),
                control2: CGPoint(x: cx - nHalf + r * 0.42, y: totalH)
            )
            path.addLine(to: CGPoint(x: cx + nHalf - r, y: totalH))
            path.addCurve(
                to: CGPoint(x: cx + nHalf, y: totalH - r),
                control1: CGPoint(x: cx + nHalf - r * 0.42, y: totalH),
                control2: CGPoint(x: cx + nHalf, y: totalH - r * 0.42)
            )
            path.addLine(to: CGPoint(x: cx + nHalf, y: 0))
            path.closeSubpath()
            return path
        }

        // Case B: Wider Dynamic Island capsule strictly BELOW the menu bar (y >= neckHeight)
        // Top bridge sits strictly inside [cx - nHalf, cx + nHalf] so ZERO pixels cover the menu bar or ^ chevron!
        let yTop = neckHeight
        let yBot = neckHeight + bHeight
        let rBot = max(6, min(cornerRadius, bHeight * 0.5, bHalf * 0.8))
        let rTop = max(6, min(cornerRadius * 0.78, bHeight * 0.48, (bHalf - nHalf)))

        // Seamless bridge tucked directly inside the physical black camera bezel
        let bridgeOverlap = min(bHeight * 0.45, 10)
        path.addRect(CGRect(x: cx - nHalf, y: 0, width: nHalf * 2, height: yTop + bridgeOverlap))

        // Main OLED pill directly below y = neckHeight
        var pill = Path()
        pill.move(to: CGPoint(x: cx - bHalf + rTop, y: yTop))
        pill.addLine(to: CGPoint(x: cx + bHalf - rTop, y: yTop))
        pill.addCurve(
            to: CGPoint(x: cx + bHalf, y: yTop + rTop),
            control1: CGPoint(x: cx + bHalf - rTop * 0.42, y: yTop),
            control2: CGPoint(x: cx + bHalf, y: yTop + rTop * 0.42)
        )
        pill.addLine(to: CGPoint(x: cx + bHalf, y: yBot - rBot))
        pill.addCurve(
            to: CGPoint(x: cx + bHalf - rBot, y: yBot),
            control1: CGPoint(x: cx + bHalf, y: yBot - rBot * 0.42),
            control2: CGPoint(x: cx + bHalf - rBot * 0.42, y: yBot)
        )
        pill.addLine(to: CGPoint(x: cx - bHalf + rBot, y: yBot))
        pill.addCurve(
            to: CGPoint(x: cx - bHalf, y: yBot - rBot),
            control1: CGPoint(x: cx - bHalf + rBot * 0.42, y: yBot),
            control2: CGPoint(x: cx - bHalf, y: yBot - rBot * 0.42)
        )
        pill.addLine(to: CGPoint(x: cx - bHalf, y: yTop + rTop))
        pill.addCurve(
            to: CGPoint(x: cx - bHalf + rTop, y: yTop),
            control1: CGPoint(x: cx - bHalf, y: yTop + rTop * 0.42),
            control2: CGPoint(x: cx - bHalf + rTop * 0.42, y: yTop)
        )
        pill.closeSubpath()
        path.addPath(pill)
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
                active: LiquidContentModifier(scale: 0.90, blurRadius: 3.0, opacity: 0.0, offsetY: -4),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            ),
            removal: .modifier(
                active: LiquidContentModifier(scale: 0.94, blurRadius: 2.0, opacity: 0.0, offsetY: -3),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            )
        )
    }

    // Silky Apple Music–style vertical karaoke glide for live lyrics transitions
    static var lyricGlide: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LiquidContentModifier(scale: 0.95, blurRadius: 3.5, opacity: 0.0, offsetY: 11),
                identity: LiquidContentModifier(scale: 1.0, blurRadius: 0.0, opacity: 1.0, offsetY: 0)
            ),
            removal: .modifier(
                active: LiquidContentModifier(scale: 0.95, blurRadius: 3.5, opacity: 0.0, offsetY: -11),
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
