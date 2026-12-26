import SwiftUI

/// Land and station lights, as points on a unit sphere. Lights are where the directory's stations
/// say they broadcast from, gathered to the nearest degree.
struct GlobeMap: Sendable {
    struct Point: Sendable {
        let x, y, z: Double
        init(longitude: Double, latitude: Double) {
            let a = longitude * .pi / 180, b = latitude * .pi / 180
            (self.x, self.y, self.z) = (cos(b) * sin(a), sin(b), cos(b) * cos(a))
        }
    }

    struct Light: Sendable {
        let point: Point
        let country: String
        let stations: Int
    }

    let land: [Point]
    let lights: [Light]
    private let centres: [String: (longitude: Double, latitude: Double)]

    private let counts: [String: Int]

    static let shared = GlobeMap()

    private struct File: Decodable {
        /// Longitude and latitude in tenths of a degree, one after the other.
        let land: [Int]
        /// Longitude, latitude and stations, per country.
        let lights: [String: [Int]]
    }

    private init() {
        #if SWIFT_PACKAGE
        let url = Bundle.module.url(forResource: "globe", withExtension: "json")
        #else
        let url = Bundle.main.url(forResource: "globe", withExtension: "json")
        #endif
        guard let url, let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else {
            (self.land, self.lights, self.centres, self.counts) = ([], [], [:], [:])
            return
        }
        self.land = stride(from: 0, to: file.land.count - 1, by: 2).map { Point(longitude: Double(file.land[$0]) / 10, latitude: Double(file.land[$0 + 1]) / 10) }
        var lights: [Light] = [], centres: [String: (Double, Double)] = [:]
        for (country, values) in file.lights {
            var x = 0.0, y = 0.0, z = 0.0
            for i in stride(from: 0, to: values.count - 2, by: 3) {
                let light = Light(point: Point(longitude: Double(values[i]), latitude: Double(values[i + 1])), country: country, stations: values[i + 2])
                lights.append(light)
                let weight = Double(light.stations).squareRoot()
                x += light.point.x * weight; y += light.point.y * weight; z += light.point.z * weight
            }
            centres[country] = (atan2(x, z) * 180 / .pi, atan2(y, (x * x + z * z).squareRoot()) * 180 / .pi)
        }
        self.lights = lights
        self.centres = centres
        self.counts = file.lights.mapValues { $0.count / 3 }
    }

    /// Extra size for a country's lights when it is chosen. A handful need more to stand out than hundreds.
    func boost(of country: String) -> Double { 0.5 + 2.4 * max(0, 1 - Double(self.counts[country] ?? 0) / 30) }

    func centre(of country: String) -> (longitude: Double, latitude: Double)? { self.centres[country] }

    /// Country of the light nearest a spot on the drawn globe. `spot` runs from -1 to 1 across the disc.
    func country(at spot: CGPoint, in view: GlobeView) -> String? {
        guard spot.x * spot.x + spot.y * spot.y < 1 else { return nil }
        let lens = GlobeLens(view)
        var best: (country: String, distance: Double)?
        for light in self.lights {
            let seen = lens.see(light.point)
            guard seen.z > 0.05 else { continue }
            let dx = seen.x - spot.x, dy = -seen.y - spot.y, distance = dx * dx + dy * dy
            if distance < best?.distance ?? 0.008 { best = (light.country, distance) }
        }
        return best?.country
    }
}

/// The spot on Earth that faces you. Longitude is free to run past 180 so a turn never jumps back.
struct GlobeView: Equatable {
    var longitude = 0.0
    var latitude = 20.0

    /// Turns the short way round, plus whole laps.
    func turned(to target: (longitude: Double, latitude: Double), laps: Double = 0) -> GlobeView {
        let short = (target.longitude - self.longitude).remainder(dividingBy: 360)
        // Leaning in a little from the equator keeps the globe looking like a globe.
        return GlobeView(longitude: self.longitude + short + laps * 360, latitude: min(60, max(-50, target.latitude * 0.85)))
    }
}

private struct GlobeLens {
    private let sinA, cosA, sinB, cosB: Double

    init(_ view: GlobeView) {
        let a = view.longitude * .pi / 180, b = view.latitude * .pi / 180
        (self.sinA, self.cosA, self.sinB, self.cosB) = (sin(a), cos(a), sin(b), cos(b))
    }

    /// x right, y up, z towards you.
    func see(_ p: GlobeMap.Point) -> (x: Double, y: Double, z: Double) {
        let x = p.x * self.cosA - p.z * self.sinA, z = p.x * self.sinA + p.z * self.cosA
        return (x, p.y * self.cosB - z * self.sinB, p.y * self.sinB + z * self.cosB)
    }
}

/// The world as a speaker grille, lit where radio is on the air. Drag to turn it, click a light to go there.
struct RadioGlobe: View {
    @Binding var view: GlobeView
    let country: String
    let station: RadioStation?
    @Binding var hovered: String?
    let pick: (String) -> Void
    @State private var grabbed: GlobeView?

    var body: some View {
        GeometryReader { geo in
            let radius = geo.size.width / 2
            GlobeDrawing(longitude: self.view.longitude, latitude: self.view.latitude, country: self.country, hovered: self.hovered, station: self.station)
                .contentShape(.circle)
                .gesture(DragGesture(minimumDistance: 3)
                    .onChanged { drag in
                        let start = self.grabbed ?? self.view
                        self.grabbed = start
                        self.hovered = nil
                        self.view = GlobeView(longitude: start.longitude - drag.translation.width / radius * 57.3,
                                              latitude: min(75, max(-75, start.latitude + drag.translation.height / radius * 57.3)))
                    }
                    .onEnded { _ in self.grabbed = nil })
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    if let country = GlobeMap.shared.country(at: Self.spot(tap.location, radius), in: self.view) { self.pick(country) }
                })
                .onContinuousHover { phase in
                    guard self.grabbed == nil else { return }
                    if case let .active(point) = phase { self.hovered = GlobeMap.shared.country(at: Self.spot(point, radius), in: self.view) } else { self.hovered = nil }
                }
                .pointerStyle(self.grabbed != nil ? .grabActive : self.hovered != nil ? .link : .grabIdle)
        }
        .aspectRatio(1, contentMode: .fit)
        // The country menu beside it does the same job for VoiceOver and the keyboard.
        .accessibilityHidden(true)
    }

    private static func spot(_ point: CGPoint, _ radius: CGFloat) -> CGPoint { CGPoint(x: point.x / radius - 1, y: point.y / radius - 1) }
}

struct GlobeDrawing: View, @preconcurrency Animatable {
    var longitude: Double
    var latitude: Double
    let country: String
    let hovered: String?
    let station: RadioStation?
    var date = Date()
    @Environment(\.surface) private var surface

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(self.longitude, self.latitude) }
        set { (self.longitude, self.latitude) = (newValue.first, newValue.second) }
    }

    /// Where the sun stands overhead, to within a degree or two.
    static func sun(at date: Date) -> GlobeMap.Point {
        let seconds = date.timeIntervalSince1970
        let day = (seconds / 86400).truncatingRemainder(dividingBy: 365.2422)
        let hours = (seconds / 3600).truncatingRemainder(dividingBy: 24)
        return .init(longitude: -15 * (hours - 12), latitude: -23.44 * cos((day + 10) / 365.2422 * 2 * .pi))
    }

    var body: some View {
        let sun = Self.sun(at: self.date)
        Canvas { context, size in
            let radius = size.width / 2, unit = radius / 150
            let lens = GlobeLens(GlobeView(longitude: self.longitude, latitude: self.latitude))
            context.fill(Path(ellipseIn: CGRect(origin: .zero, size: size)), with: .color(self.surface.text.opacity(0.055)))
            func dot(_ p: GlobeMap.Point, _ width: Double) -> CGRect? {
                let seen = lens.see(p)
                guard seen.z > 0.02 else { return nil }
                let r = width * unit * (0.45 + 0.55 * seen.z)
                return CGRect(x: radius + seen.x * radius - r, y: radius - seen.y * radius - r, width: r * 2, height: r * 2)
            }
            // Land is brighter where it is day right now.
            var day = Path(), night = Path()
            for p in GlobeMap.shared.land {
                guard let rect = dot(p, 1.35) else { continue }
                if p.x * sun.x + p.y * sun.y + p.z * sun.z > 0 { day.addEllipse(in: rect) } else { night.addEllipse(in: rect) }
            }
            context.fill(night, with: .color(self.surface.text.opacity(0.16)))
            context.fill(day, with: .color(self.surface.text.opacity(0.38)))
            var others = Path(), chosen = Path(), pointed = Path()
            let chosenBoost = GlobeMap.shared.boost(of: self.country), pointedBoost = self.hovered.map { GlobeMap.shared.boost(of: $0) } ?? 0
            for light in GlobeMap.shared.lights {
                let isChosen = light.country == self.country, isPointed = light.country == self.hovered
                guard let rect = dot(light.point, min(2.6, 0.95 + log10(Double(light.stations) + 1) * 0.6) + (isChosen ? chosenBoost : isPointed ? pointedBoost : 0)) else { continue }
                if isPointed { pointed.addEllipse(in: rect) } else if isChosen { chosen.addEllipse(in: rect) } else { others.addEllipse(in: rect) }
            }
            context.fill(others, with: .color(self.surface.spot.opacity(self.country == "ALL" ? 0.9 : 0.5)))
            context.fill(chosen, with: .color(self.surface.spot))
            context.fill(pointed, with: .color(self.surface.text))
            if let station, let latitude = station.latitude, let longitude = station.longitude,
               let rect = dot(.init(longitude: longitude, latitude: latitude), 3.4) {
                context.fill(Path(ellipseIn: rect), with: .color(self.surface.text))
                context.stroke(Path(ellipseIn: rect.insetBy(dx: -4 * unit, dy: -4 * unit)), with: .color(self.surface.text), lineWidth: 1.5 * unit)
            }
        }
    }
}
