import SwiftUI

struct EqualizerPopoverView: View {
    @Bindable private var fx = AudioEffectsController.shared
    @Environment(\.colorScheme) private var scheme
    private let inkStore = InkStore.shared

    var body: some View {
        let ink = self.inkStore.current(self.scheme)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Equalizer").font(.display(26))
                Spacer()
                Toggle("Equalizer", isOn: self.$fx.isEQEnabled).toggleStyle(.switch).labelsHidden()
            }
            VStack(spacing: 12) {
                EqualizerCurve(fx: self.fx).frame(height: 132)
                HStack {
                    Picker("Preset", selection: Binding(get: { self.fx.selectedPreset }, set: { self.fx.applyPreset($0) })) {
                        ForEach(EQPreset.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Spacer()
                    Button("Reset") { self.fx.resetEQ() }.buttonStyle(.quietSmall)
                }
                HStack(spacing: 10) {
                    Text("Preamp")
                    LineSlider(label: "Preamp", value: Binding(get: { Double(self.fx.preampDB) }, set: { self.fx.preampDB = Float($0) }), range: -12 ... 12)
                    Text(String(format: "%+.1f dB", self.fx.preampDB)).monospacedDigit().frame(width: 58, alignment: .trailing)
                }
            }
            .disabled(!self.fx.isEQEnabled).opacity(self.fx.isEQEnabled ? 1 : 0.45)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                self.row("Speed") {
                    Picker("Speed", selection: self.$fx.playbackRate) {
                        ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
                    }
                }
                self.row("Fade in local files") {
                    Picker("Fade in local files", selection: self.$fx.crossfadeDuration) {
                        Text("Off").tag(0.0)
                        ForEach([2.0, 4, 6], id: \.self) { Text("\($0.formatted()) seconds").tag($0) }
                    }
                }
                self.row("Boost local files") { Toggle("Boost local files by 2.5 dB", isOn: self.$fx.loudnessNormalizationEnabled).toggleStyle(.switch).controlSize(.small) }
                self.row("Sleep timer") {
                    if let label = self.fx.sleepDisplayString {
                        HStack { Text(label).monospacedDigit().fontWeight(.semibold); Button("Cancel") { self.fx.cancelSleepTimer() }.buttonStyle(.quietSmall) }
                    } else {
                        Menu("Off") {
                            ForEach([15, 30, 45, 60], id: \.self) { minutes in Button("\(minutes) minutes") { self.fx.startSleepTimer(minutes: minutes) } }
                            Button("End of this song") { self.fx.startSleepAtEndOfTrack() }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .font(.system(size: 13))
        .padding(20)
        .frame(width: 360)
        .background(ink.ground)
        .environment(\.isOnGlass, true)
        .page(ink)
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            control().labelsHidden().gridColumnAlignment(.trailing)
        }
    }
}

/// Drag across the curve to shape it. Each of the ten points is a band.
private struct EqualizerCurve: View {
    let fx: AudioEffectsController
    @Environment(\.surface) private var surface
    @Environment(\.isEnabled) private var isEnabled
    @State private var active: Int?

    var body: some View {
        let count = self.fx.bandGains.count
        VStack(spacing: 6) {
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(count)
                let points = self.fx.bandGains.enumerated().map { index, gain in
                    CGPoint(x: (CGFloat(index) + 0.5) * step, y: geo.size.height * (0.5 - CGFloat(gain) / 24 * 0.88))
                }
                ZStack {
                    Path { $0.move(to: CGPoint(x: 0, y: geo.size.height / 2)); $0.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2)) }
                        .stroke(self.surface.faint, lineWidth: 1)
                    Self.curve(points, closedAt: geo.size.height / 2).fill(self.surface.spot.opacity(0.18))
                    Self.curve(points).stroke(self.surface.spot, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    ForEach(points.indices, id: \.self) { index in
                        Circle().fill(self.surface.spot).frame(width: self.active == index ? 13 : 8, height: self.active == index ? 13 : 8).position(points[index])
                    }
                    if let active {
                        Text(String(format: "%+.0f dB", self.fx.bandGains[active])).font(.system(size: 11, weight: .bold)).monospacedDigit()
                            .position(x: min(geo.size.width - 22, max(22, points[active].x)), y: points[active].y < 26 ? points[active].y + 18 : points[active].y - 16)
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard self.isEnabled else { return }
                        let index = min(count - 1, max(0, Int(value.location.x / step)))
                        self.active = index
                        let gain = (0.5 - value.location.y / geo.size.height) / 0.88 * 24
                        self.fx.setBandGain(index: index, gain: Float(min(12, max(-12, gain)).rounded()))
                    }
                    .onEnded { _ in self.active = nil })
            }
            HStack(spacing: 0) {
                ForEach(AudioEffectsController.bandLabels, id: \.self) { Text($0).frame(maxWidth: .infinity) }
            }
            .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(self.surface.dim)
        }
        .accessibilityRepresentation {
            VStack {
                ForEach(0 ..< count, id: \.self) { index in
                    Slider(value: Binding(get: { Double(self.fx.bandGains[index]) }, set: { self.fx.setBandGain(index: index, gain: Float($0)) }), in: -12 ... 12) {
                        Text("\(AudioEffectsController.bandLabels[index]) hertz")
                    }
                }
            }
        }
    }

    private static func curve(_ points: [CGPoint], closedAt base: CGFloat? = nil) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            if let base { path.move(to: CGPoint(x: first.x, y: base)); path.addLine(to: first) } else { path.move(to: first) }
            for (a, b) in zip(points, points.dropFirst()) {
                let mid = (a.x + b.x) / 2
                path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }
            if let base { path.addLine(to: CGPoint(x: last.x, y: base)); path.closeSubpath() }
        }
    }
}
