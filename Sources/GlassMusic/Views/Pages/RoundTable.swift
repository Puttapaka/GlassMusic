import SwiftUI

/// A record on a table with everyone in the room sitting around it. You sit nearest.
struct RoundTable: View {
    struct Seat: Identifiable {
        enum Kind { case person, asking, empty }
        let id: String
        var name = ""
        var note: String?
        var kind = Kind.person
        var isAway = false
    }

    let seats: [Seat]
    let song: Song?
    /// Anything that can be done with the person in a seat. nil for none.
    var actions: ((Seat) -> [(title: String, run: () -> Void)])?
    @Environment(\.surface) private var surface

    /// Fills the table up to `count` with free seats.
    static func fill(_ seats: [Seat], to count: Int) -> [Seat] {
        seats + (0 ..< max(0, count - seats.count)).map { Seat(id: "empty\($0)", kind: .empty) }
    }

    /// Centre of a seat on a table of radius 1, going clockwise from the near side.
    static func place(_ index: Int, of count: Int) -> CGPoint {
        let angle = Double(index) / Double(max(count, 1)) * 2 * .pi
        return CGPoint(x: -sin(angle), y: cos(angle))
    }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            // Past eight people the seats shrink so nobody overlaps.
            let seat = side * min(0.17, 1.36 / CGFloat(max(self.seats.count, 1)))
            ZStack {
                self.record(side * 0.5)
                ForEach(Array(self.seats.enumerated()), id: \.element.id) { index, person in
                    let place = Self.place(index, of: self.seats.count)
                    self.view(person, size: seat, width: max(seat, side * 0.26), isFar: place.y < -0.3)
                        .position(x: side / 2 + place.x * side * 0.385, y: side / 2 + place.y * side * 0.385)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(.vertical, 18)
    }

    private func record(_ side: CGFloat) -> some View {
        ZStack {
            Circle().fill(.black.opacity(0.85))
            Canvas { context, size in
                for ring in stride(from: size.width * 0.27, through: size.width * 0.47, by: 4) {
                    context.stroke(Path(ellipseIn: CGRect(x: size.width / 2 - ring, y: size.height / 2 - ring, width: ring * 2, height: ring * 2)), with: .color(.white.opacity(0.09)), lineWidth: 1)
                }
            }
            if let song, song.source == .radio {
                // A printed name would be cut by the round label, so a station only lends its colour.
                Circle().fill(Print.paper(song.title)).frame(width: side * 0.48)
            } else if let song { Sleeve(song: song, large: true, radius: 0).id(song.videoId).frame(width: side * 0.48, height: side * 0.48).clipShape(.circle) } else { Circle().fill(self.surface.spot).frame(width: side * 0.48) }
            Circle().fill(.black).frame(width: side * 0.045)
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func view(_ seat: Seat, size: CGFloat, width: CGFloat, isFar: Bool) -> some View {
        let actions = self.actions?(seat) ?? []
        let label = self.label(seat, size: size, width: width, isFar: isFar, isButton: !actions.isEmpty)
        if actions.count == 1, let action = actions.first {
            Button(action: action.run) { label }.buttonStyle(.plain).help(action.title).accessibilityLabel(seat.name.isEmpty ? action.title : "\(action.title), \(seat.name)")
        } else if !actions.isEmpty {
            Menu { ForEach(Array(actions.enumerated()), id: \.offset) { Button($0.element.title, action: $0.element.run) } } label: { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        } else {
            label.accessibilityElement(children: .combine).accessibilityHidden(seat.kind == .empty)
        }
    }

    private func label(_ seat: Seat, size: CGFloat, width: CGFloat, isFar: Bool, isButton: Bool) -> some View {
        Group {
            switch seat.kind {
            case .empty:
                Circle().strokeBorder(self.surface.dim.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .overlay { if isButton { Image(systemName: "plus").font(.system(size: size * 0.3, weight: .semibold)).foregroundStyle(self.surface.dim) } }
            case .person, .asking:
                Circle().fill(Print.paper(seat.name))
                    .overlay { Text(seat.name.prefix(1).uppercased()).font(.display(size * 0.56)).foregroundStyle(Print.ink(seat.name)) }
                    .opacity(seat.isAway || seat.kind == .asking ? 0.5 : 1)
                    .overlay { if seat.kind == .asking { Circle().strokeBorder(self.surface.spot, lineWidth: 2.5) } }
            }
        }
        .frame(width: size, height: size)
        .contentShape(.circle)
        // Names stay on the outside of the table, clear of the record, and never move a seat.
        .overlay(alignment: isFar ? .bottom : .top) {
            VStack(spacing: 0) {
                if !seat.name.isEmpty { Text(seat.name).font(.system(size: 12, weight: .semibold)) }
                if let note = seat.note { Text(note).font(.system(size: 11)).foregroundStyle(self.surface.dim) }
            }
            .lineLimit(1).frame(width: width).offset(y: isFar ? -size - 4 : size + 4)
        }
    }
}

/// Eight places for a room code. Takes typing, or a whole invite link pasted in.
struct CodeSlots: View {
    @Binding var code: String
    let submit: () -> Void
    static let length = 8
    @Environment(\.surface) private var surface
    @FocusState private var focused: Bool

    /// Keeps what can be a code. Rooms on other servers may use longer ones.
    static func clean(_ text: String) -> String {
        if text.contains("/") || text.contains("?") { return ListenTogetherService.extractRoomCode(from: text) ?? "" }
        return String(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12))
    }

    var body: some View {
        let letters = Array(self.code)
        HStack(spacing: 6) {
            ForEach(0 ..< max(Self.length, letters.count), id: \.self) { index in
                let isNext = self.focused && index == min(letters.count, max(Self.length, letters.count) - 1)
                RoundedRectangle(cornerRadius: 10).fill(self.surface.text.opacity(0.08))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isNext ? self.surface.spot : .clear, lineWidth: 2) }
                    .overlay { if index < letters.count { Text(String(letters[index])).font(.display(30)) } }
                    .frame(maxWidth: 52).frame(height: 50)
            }
        }
        .accessibilityHidden(true)
        .overlay {
            // The real field lies over the slots, unseen, so paste, selection and VoiceOver just work.
            TextField("Room code or invite link", text: Binding(get: { self.code }, set: { self.code = Self.clean($0) }), prompt: Text(""))
                .textFieldStyle(.plain).foregroundStyle(.clear).tint(.clear).autocorrectionDisabled()
                .focused(self.$focused).onSubmit(self.submit)
        }
        .contentShape(.rect)
        .onTapGesture { self.focused = true }
    }
}
