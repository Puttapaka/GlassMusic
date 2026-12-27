import SwiftUI

enum Metrics {
    static let sleeveRadius: CGFloat = 10
    static let railWidth: CGFloat = 176
    static let columnWidth: CGFloat = 320
    static let pageInset: CGFloat = 28
    /// Gap between the window edge and the glass, and the corner that goes with it.
    static let gap: CGFloat = 10
    static let panelRadius: CGFloat = 24

    /// Room for a page's contents between the panels.
    static func pageWidth(in window: CGFloat, _ shell: EdgeInsets) -> CGFloat {
        max(200, window - shell.leading - shell.trailing - Self.pageInset * 2)
    }
}

extension Font {
    /// Record sleeve type: names, titles, figures.
    static func display(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight).width(.compressed)
    }
}

extension String {
    /// The largest compressed type, up to `size`, that fits the longest word on a line of `width`.
    /// Without this SwiftUI breaks names in the middle of a word before it makes them smaller.
    func displaySize(_ size: CGFloat, fitting width: CGFloat) -> CGFloat {
        let longest = CGFloat(self.split(whereSeparator: \.isWhitespace).map(\.count).max() ?? 1)
        return min(size, max(8, width / (longest * 0.5)))
    }
}

extension TimeInterval {
    var clock: String {
        guard self.isFinite, self >= 0 else { return "0:00" }
        let total = Int(self)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// True when motion should be skipped, from System Settings or GlassMusic's own switch.
@MainActor
struct MotionPreference: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    private let theme = ThemeManager.shared
    var isReduced: Bool { self.system || self.theme.reducedMotion }
    func animation(_ animation: Animation) -> Animation? { self.isReduced ? nil : animation }
}

// MARK: - Buttons

/// The one filled button on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.surface) private var surface
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(self.surface.onSpot)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 20)
            .frame(height: 38)
            .modifier(ControlFill(flat: self.surface.spot.opacity(configuration.isPressed ? 0.78 : self.hovering ? 0.9 : 1), tint: self.surface.spot))
            .contentShape(.capsule)
            .opacity(self.isEnabled ? 1 : 0.4)
            .onHover { self.hovering = $0 }
    }
}

/// Glass on the page, a flat fill inside a panel.
private struct ControlFill: ViewModifier {
    let flat: Color
    let tint: Color?
    @Environment(\.isOnGlass) private var isOnGlass

    func body(content: Content) -> some View {
        if self.isOnGlass { content.background(self.flat, in: .capsule) } else { content.floatingGlass(in: .capsule, tint: self.tint) }
    }
}

/// Everything else that is a button with words.
struct QuietButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.surface) private var surface
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: self.compact ? 12 : 14, weight: .medium))
            .foregroundStyle(self.surface.text)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, self.compact ? 11 : 16)
            .frame(height: self.compact ? 27 : 38)
            .modifier(ControlFill(flat: self.surface.text.opacity(configuration.isPressed ? 0.20 : self.hovering ? 0.14 : 0.08), tint: nil))
            .contentShape(.capsule)
            .opacity(self.isEnabled ? 1 : 0.4)
            .onHover { self.hovering = $0 }
    }
}

/// A round icon control. `isOn` marks a toggled state with the spot colour and a dot.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    var symbol: CGFloat = 14
    var isOn = false
    @Environment(\.surface) private var surface
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: self.symbol, weight: .semibold))
            .foregroundStyle(self.isOn || self.hovering ? self.surface.text : self.surface.dim)
            .frame(width: self.size, height: self.size)
            .background(self.surface.text.opacity(configuration.isPressed ? 0.20 : self.isOn ? 0.14 : self.hovering ? 0.09 : 0), in: .circle)
            .contentShape(.circle)
            .opacity(self.isEnabled ? 1 : 0.35)
            .onHover { self.hovering = $0 }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
    static var quietSmall: QuietButtonStyle { QuietButtonStyle(compact: true) }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { IconButtonStyle() }
    static func icon(size: CGFloat = 30, symbol: CGFloat = 14, isOn: Bool = false) -> IconButtonStyle {
        IconButtonStyle(size: size, symbol: symbol, isOn: isOn)
    }
}

// MARK: - Tabs, fields, sliders

/// Tabs in a capsule. The lit part slides to the one you pick.
struct TextTabs<Value: Hashable>: View {
    let items: [(value: Value, title: String)]
    @Binding var selection: Value
    var size: CGFloat = 13
    var symbols: [Value: String] = [:]
    @Environment(\.surface) private var surface
    @Environment(\.isOnGlass) private var isOnGlass
    @Namespace private var thumb
    private let motion = MotionPreference()

    var body: some View {
        HStack(spacing: 0) {
            ForEach(self.items, id: \.value) { item in
                let isOn = item.value == self.selection
                Button { self.selection = item.value } label: {
                    HStack(spacing: 5) {
                        if let symbol = self.symbols[item.value] { Image(systemName: symbol).font(.system(size: self.size * 0.8)) }
                        Text(item.title)
                    }
                    .font(.system(size: self.size, weight: .semibold))
                    .foregroundStyle(isOn ? self.surface.text : self.surface.dim)
                    .padding(.horizontal, self.size * 0.95).frame(height: self.size * 2.1)
                    .background {
                        if isOn { Capsule().fill(self.surface.text.opacity(0.15)).matchedGeometryEffect(id: "thumb", in: self.thumb) }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .modifier(TabTrack(flat: self.surface.text.opacity(0.06)))
        .animation(self.motion.animation(.spring(response: 0.3, dampingFraction: 0.82)), value: self.selection)
    }
}

private struct TabTrack: ViewModifier {
    let flat: Color
    @Environment(\.isOnGlass) private var isOnGlass
    func body(content: Content) -> some View {
        if self.isOnGlass { content.background(self.flat, in: .capsule) } else { content.floatingGlass(in: .capsule, interactive: false) }
    }
}

/// Which service something plays from. The same symbols label the service tabs.
struct SourceMark: View {
    let source: MusicSource
    @Environment(\.surface) private var surface
    var body: some View {
        Image(systemName: self.source.symbol).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(self.surface.dim).help(self.source.title).accessibilityLabel(self.source.title)
    }
}

struct InkField: View {
    let prompt: String
    @Binding var text: String
    var icon: String? = "magnifyingglass"
    var secure = false
    @Environment(\.surface) private var surface
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).foregroundStyle(self.surface.dim).font(.system(size: 12, weight: .semibold)) }
            Group {
                if self.secure {
                    SecureField(self.prompt, text: self.$text, prompt: Text(self.prompt).foregroundStyle(self.surface.dim))
                } else {
                    TextField(self.prompt, text: self.$text, prompt: Text(self.prompt).foregroundStyle(self.surface.dim))
                }
            }
            .textFieldStyle(.plain)
            .focused(self.$focused)
            if !self.text.isEmpty, self.icon != nil {
                Button("Clear", systemImage: "xmark") { self.text = "" }
                    .buttonStyle(.icon(size: 18, symbol: 9))
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(self.surface.text)
        .padding(.leading, 13).padding(.trailing, 7)
        .frame(height: 32)
        .modifier(ControlFill(flat: self.surface.text.opacity(0.08), tint: nil))
        .overlay { Capsule().strokeBorder(self.focused ? self.surface.spot : .clear, lineWidth: 2) }
        .contentShape(.capsule)
        .onTapGesture { self.focused = true }
    }
}

/// A plain line you drag along. Used for volume and preamp.
struct LineSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0 ... 1
    @Environment(\.surface) private var surface
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let span = self.range.upperBound - self.range.lowerBound
            let fraction = min(1, max(0, (self.value - self.range.lowerBound) / span))
            ZStack(alignment: .leading) {
                Capsule().fill(self.surface.faint)
                Capsule().fill(self.surface.text).frame(width: max(4, geo.size.width * fraction))
            }
            .frame(height: self.hovering || self.dragging ? 7 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged {
                    self.dragging = true
                    self.value = self.range.lowerBound + min(1, max(0, $0.location.x / geo.size.width)) * span
                }
                .onEnded { _ in self.dragging = false })
        }
        .frame(height: 20)
        .onHover { self.hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: self.hovering)
        .accessibilityRepresentation { Slider(value: self.$value, in: self.range) { Text(self.label) } }
    }
}

// MARK: - States

/// Empty and error states: what happened, and what to do next.
struct Notice<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder var actions: Actions
    @Environment(\.surface) private var surface

    init(_ title: String, _ message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(self.title).font(.display(38))
            Text(self.message).font(.system(size: 14)).foregroundStyle(self.surface.dim)
                .frame(maxWidth: 440, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { self.actions }.padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 36)
    }
}

/// Unprinted sleeves where covers will be, so the page keeps its shape while it loads.
struct LoadingShelf: View {
    var size: CGFloat = 156
    @Environment(\.surface) private var surface
    @State private var on = false
    private let motion = MotionPreference()

    var body: some View {
        Color.clear.frame(height: self.size).frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                HStack(spacing: 18) {
                    ForEach(0 ..< 9, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Metrics.sleeveRadius).fill(self.surface.text.opacity(0.08))
                            .frame(width: self.size, height: self.size)
                    }
                }
            }
            .clipped()
        .opacity(self.on ? 0.5 : 1)
        .onAppear {
            withAnimation(self.motion.animation(.easeInOut(duration: 0.9).repeatForever())) { self.on = true }
        }
        .accessibilityElement().accessibilityLabel("Loading")
    }
}
