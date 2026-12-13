import AppKit
import SwiftUI

enum Theme {
    /// Text/ink colour as an explicit dynamic AppKit colour (stays correct under the panel's glass).
    static let ink = Color(nsColor: .labelColor)
    /// The system accent colour: the master volume and the selected devices follow the user's choice in System Settings.
    static let accent = Color.accentColor
    static let hot = Color(nsColor: .systemRed)
    static let track = Theme.ink.opacity(0.11)
    static let hairline = Theme.ink.opacity(0.08)
    static let panelWidth: CGFloat = 340
    /// Offscreen renders can't draw Liquid Glass, so snapshots stand in a translucent fill to judge layout.
    nonisolated(unsafe) static var snapshotMode = false

    static let label = Font.system(size: 12, weight: .semibold)
    static let name = Font.system(size: 13, weight: .medium)
    static let value = Font.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit()

    private static func adaptive(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    /// Volume above 100%: amber, so a boosted app reads as "pushed" at a glance. Light variant keeps 3:1 on white.
    static let boost = adaptive(dark: (1.00, 0.72, 0.22), light: (0.76, 0.42, 0.00))
    /// Level meter ramp: green while there's headroom, amber near the top, red at clipping.
    static let levelGood = adaptive(dark: (0.30, 0.86, 0.45), light: (0.10, 0.62, 0.26))
    static let levelHot = adaptive(dark: (1.00, 0.76, 0.24), light: (0.86, 0.56, 0.00))
    static let levelClip = adaptive(dark: (1.00, 0.34, 0.32), light: (0.86, 0.16, 0.14))
}

// MARK: - Motion

extension Theme {
    /// The panel's spring: critically damped enough not to wobble, quick enough to feel direct.
    static func spring(_ reduce: Bool, response: Double = 0.36, damping: Double = 0.86) -> Animation {
        reduce ? .easeInOut(duration: 0.2) : .spring(response: response, dampingFraction: damping)
    }
}

private struct SlideBlur: ViewModifier {
    var y: CGFloat, blur: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View {
        content.scaleEffect(scale, anchor: .top).offset(y: y).blur(radius: blur).opacity(opacity)
    }
}

extension AnyTransition {
    /// Rows drop in from just above while coming into focus, and blur away in place when an app goes quiet.
    /// With Reduce Motion both become a plain fade.
    static func rowSlideBlur(reduce: Bool) -> AnyTransition {
        guard !reduce else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: SlideBlur(y: -12, blur: 8, scale: 0.98, opacity: 0), identity: SlideBlur(y: 0, blur: 0, scale: 1, opacity: 1)),
            removal: .modifier(active: SlideBlur(y: 0, blur: 10, scale: 0.96, opacity: 0), identity: SlideBlur(y: 0, blur: 0, scale: 1, opacity: 1)))
    }

    /// For values that swap in place (the chosen device): the old one blurs out as the new one blurs in.
    static func crossBlur(reduce: Bool) -> AnyTransition {
        reduce ? .opacity : .modifier(active: SlideBlur(y: 0, blur: 6, scale: 1, opacity: 0), identity: SlideBlur(y: 0, blur: 0, scale: 1, opacity: 1))
    }
}

private struct ReduceMotionKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The system's Reduce Motion setting, or the app's own override for testing
    /// (`defaults write local.menubarmixer.app reduceMotion -bool YES`). Set once at the panel's root.
    var reduceMotion: Bool { get { self[ReduceMotionKey.self] } set { self[ReduceMotionKey.self] = newValue } }
}

struct MotionPreference: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var system
    func body(content: Content) -> some View {
        content.environment(\.reduceMotion, system || UserDefaults.standard.bool(forKey: "reduceMotion"))
    }
}

/// The panel's opening moment, like a mixing desk powering on: each card lifts into focus in turn and its
/// faders rise from zero to where they were. `step` orders the cascade from top to bottom.
struct DeskEntrance: ViewModifier {
    let on: Bool
    let step: Int
    @Environment(\.reduceMotion) private var reduce

    func body(content: Content) -> some View {
        content
            .offset(y: on || reduce ? 0 : 10)
            .blur(radius: on || reduce ? 0 : 6)
            .opacity(on ? 1 : 0)
            .animation(on ? Theme.spring(reduce, response: 0.42, damping: 0.88).delay(reduce ? 0 : Double(step) * 0.05)
                          : nil, value: on)
    }
}

extension View {
    func deskEntrance(_ on: Bool, step: Int) -> some View { modifier(DeskEntrance(on: on, step: step)) }
}

// MARK: - Liquid Glass

extension View {
    /// A Liquid Glass surface on macOS 26, a system material on earlier releases.
    @ViewBuilder
    func glassSurface<S: InsettableShape>(_ shape: S, interactive: Bool = false) -> some View {
        let rim = LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.06), Color.white.opacity(0.14)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)
        if Theme.snapshotMode {
            self.background(Theme.ink.opacity(0.07), in: shape)
        } else if #available(macOS 26, *) {
            // A faint lift under the glass plus a bright rim, so each tile reads against the panel like Control Center's.
            self.background(shape.fill(Color.white.opacity(0.055)))
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .overlay(shape.strokeBorder(rim, lineWidth: 1))
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    func glassCard(cornerRadius: CGFloat = 24) -> some View {
        glassSurface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Groups neighbouring glass surfaces so they blend and sample the same backdrop.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

// MARK: - Sliders

/// Shared fader behaviour: 1:1 tracking while dragging, an interruptible spring otherwise, and a grip at the end
/// of the fill that swells when you press it.
private struct FaderGrip: View {
    let pressed: Bool
    let height: CGFloat
    var color: Color = .white

    var body: some View {
        Capsule()
            .fill(color.opacity(pressed ? 0.95 : 0.7))
            .frame(width: 3, height: max(4, height * (pressed ? 0.62 : 0.46)))
            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
    }
}

/// An app's volume fader. 0–100% fills the first three quarters in the app's own colour; the last quarter is the
/// boost range up to 200%, drawn in amber. There's a detent at 100% with a trackpad tick as you cross it.
struct AppFader: View {
    @Binding var value: Float
    var tint: Color
    var enabled = true
    var muted = false
    /// 0…1: scales the fill for the panel's opening moment.
    var rise: CGFloat = 1
    var label = "Volume"
    var onEditing: (Bool) -> Void = { _ in }

    static let unity: CGFloat = 0.75
    private let height: CGFloat = 20
    private let pressedHeight: CGFloat = 24

    @State private var dragging = false
    @State private var inDetent = false
    @Environment(\.reduceMotion) private var reduce

    static func position(_ v: Float) -> CGFloat {
        let v = CGFloat(max(0, min(AppChannel.maxVolume, v)))
        return v <= 1 ? v * unity : unity + (v - 1) / CGFloat(AppChannel.maxVolume - 1) * (1 - unity)
    }

    static func volume(_ p: CGFloat) -> Float {
        let p = max(0, min(1, p))
        return Float(p <= unity ? p / unity : 1 + (p - unity) / (1 - unity) * CGFloat(AppChannel.maxVolume - 1))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = dragging ? pressedHeight : height
            let p = Self.position(value) * rise
            let fillW = max(h, p * w)
            let unityX = Self.unity * w
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                // Boost zone: a faint amber wash past 100%, so the extra range is visible before you use it.
                Capsule().fill(Theme.boost.opacity(0.13))
                    .frame(width: w - unityX + h / 2).offset(x: unityX - h / 2)
                    .mask(Capsule())
                ZStack(alignment: .leading) {
                    Rectangle().fill(muted ? AnyShapeStyle(Theme.ink.opacity(0.25)) : AnyShapeStyle(tint))
                    if p > Self.unity && !muted {
                        // A hairline gap at 100% sets the boost apart even when the app's own colour is warm.
                        Rectangle().fill(Theme.boost).frame(width: max(0, fillW - unityX - 1.5)).offset(x: unityX + 1.5)
                            .background(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.35)).frame(width: 1.5).offset(x: unityX).blendMode(.destinationOut)
                            }
                    }
                }
                .frame(width: fillW)
                .compositingGroup()
                .clipShape(Capsule())
                .overlay(alignment: .trailing) {
                    FaderGrip(pressed: dragging, height: h).padding(.trailing, h * 0.32).opacity(muted ? 0 : 1)
                }
                // 100% mark, only while the fill is below it.
                Capsule().fill(Theme.ink.opacity(p < Self.unity - 0.02 ? 0.22 : 0))
                    .frame(width: 2, height: h * 0.42)
                    .offset(x: unityX - 1)
            }
            .frame(height: h)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard enabled else { return }
                    if !dragging { dragging = true; onEditing(true) }
                    var v = Self.volume(g.location.x / w)
                    if v > Float(AppChannel.maxVolume) - 0.02 { v = AppChannel.maxVolume } else if v < 0.015 { v = 0 }
                    // Detent at 100%: easy to land on, with a trackpad tick when you enter it.
                    let near = abs(v - 1) < 0.045
                    if near { v = 1 }
                    if near != inDetent {
                        inDetent = near
                        if near { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
                    }
                    value = v
                }
                .onEnded { _ in dragging = false; inDetent = false; onEditing(false) })
        }
        .frame(height: pressedHeight)
        .opacity(enabled ? 1 : 0.45)
        .animation(dragging ? .interactiveSpring(response: 0.14, dampingFraction: 0.9) : Theme.spring(reduce, response: 0.34, damping: 0.82), value: value)
        .animation(Theme.spring(reduce, response: 0.26, damping: 0.72), value: dragging)
        .animation(Theme.spring(reduce, response: 0.3), value: muted)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            switch dir {
            case .increment: value = min(AppChannel.maxVolume, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

/// The large Control Center–style volume bar: the fill runs edge to edge and the speaker button sits inside it.
struct MasterSlider: View {
    @Binding var value: Float
    let symbol: String
    var muted = false
    var enabled = true
    var rise: CGFloat = 1
    let onToggleMute: () -> Void

    @State private var dragging = false
    @Environment(\.reduceMotion) private var reduce
    private let height: CGFloat = 38

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fillW = max(height, CGFloat(value) * rise * w)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(muted ? AnyShapeStyle(Theme.ink.opacity(0.22)) : AnyShapeStyle(Theme.accent))
                    .frame(width: fillW)
                    .overlay(alignment: .trailing) {
                        FaderGrip(pressed: dragging, height: height).padding(.trailing, 12)
                            .opacity(muted || fillW < height + 14 ? 0 : 1)
                    }
                Button(action: onToggleMute) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(value > 0.06 && !muted ? Color.white : Theme.ink)
                        .frame(width: height, height: height)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .help(muted ? "Unmute" : "Mute")
            }
            .clipShape(Capsule())
            .scaleEffect(dragging && !reduce ? 1.015 : 1)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { g in
                    guard enabled else { return }
                    dragging = true
                    var v = Float(g.location.x / w)
                    v = max(0, min(1, v))
                    if v > 0.985 { v = 1 } else if v < 0.015 { v = 0 }
                    value = v
                }
                .onEnded { _ in dragging = false })
        }
        .frame(height: height)
        .opacity(enabled ? 1 : 0.5)
        .animation(dragging ? .interactiveSpring(response: 0.14, dampingFraction: 0.9) : Theme.spring(reduce, response: 0.34, damping: 0.82), value: value)
        .animation(Theme.spring(reduce, response: 0.26, damping: 0.72), value: dragging)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Master volume")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            switch dir {
            case .increment: value = min(1, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

// MARK: - Level meter

/// The app's live output level: green while there's headroom, amber near the top, red at clipping, with a peak
/// tick that holds for a moment and then falls. Driven at 60 Hz by the model, so it moves without any animation.
struct LevelMeter: View {
    @ObservedObject var meter: MeterModel
    var active = true

    private static let ramp = LinearGradient(
        stops: [.init(color: Theme.levelGood, location: 0), .init(color: Theme.levelGood, location: 0.62),
                .init(color: Theme.levelHot, location: 0.84), .init(color: Theme.levelClip, location: 1)],
        startPoint: .leading, endPoint: .trailing)

    private func tickColor(_ x: CGFloat) -> Color { x > 0.95 ? Theme.levelClip : (x > 0.74 ? Theme.levelHot : Theme.levelGood) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let level = active ? CGFloat(min(1, max(0, meter.level))) : 0
            let peak = active ? CGFloat(min(1, max(0, meter.peak))) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.07))
                Self.ramp
                    .frame(width: w)
                    .mask(alignment: .leading) { Capsule().frame(width: max(0, w * level)) }
                if peak > 0.03 {
                    Capsule().fill(tickColor(peak)).frame(width: 2).offset(x: max(0, w * peak - 2))
                }
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

// MARK: - Control Center glyph

/// The round icon used for devices and toggles: filled when on, a faint disc when off.
struct GlyphCircle: View {
    let symbol: String
    var on = false
    var size: CGFloat = 30
    var tint: Color = Theme.accent

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(on ? Color.white : Theme.ink)
            .frame(width: size, height: size)
            .background(Circle().fill(on ? AnyShapeStyle(tint) : AnyShapeStyle(Theme.ink.opacity(0.12))))
    }
}

// MARK: - Buttons

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 30
    var tint: Color = .primary
    var active = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(active ? Theme.accent : tint)
                .frame(width: size, height: size)
                .contentTransition(.symbolEffect(.replace))
                .glassSurface(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct PillButton: View {
    let title: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : Theme.ink)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(prominent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.clear)))
                .glassSurface(Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Layout helpers

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Reports whether the hosting window is actually on screen, so meters only run while the panel is open.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { onChange(false); return }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                                              NSWindow.didResignKeyNotification, NSWindow.willCloseNotification]
            for n in names {
                observers.append(NotificationCenter.default.addObserver(forName: n, object: window, queue: .main) { [weak self] _ in
                    self?.evaluate()
                })
            }
            evaluate()
        }

        private func evaluate() {
            guard let window else { return }
            // Occlusion state can lag behind ordering-in, but a key window is always on screen.
            onChange(window.isVisible && (window.occlusionState.contains(.visible) || window.isKeyWindow))
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
