import SwiftUI

struct SmartPlaylistEditor: View {
    @State var playlist: SmartPlaylist
    let isNew: Bool
    let previewCount: (SmartPlaylist) -> Int
    let onSave: (SmartPlaylist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var limitEnabled = false

    private static let icons = ["sparkles", "music.note.list", "heart", "flame", "waveform", "clock.badge", "star", "guitars", "pianokeys", "headphones", "moon", "sun.max"]

    var body: some View {
        SheetFrame(self.isNew ? "New smart playlist" : "Edit smart playlist", width: 640) { EmptyView() } content: {
            HStack {
                Menu {
                    ForEach(Self.icons, id: \.self) { icon in
                        Button { self.playlist.systemImage = icon } label: { Image(systemName: icon) }
                    }
                } label: {
                    Image(systemName: self.playlist.systemImage)
                }
                .frame(width: 50)
                InkField(prompt: "Name", text: self.$playlist.name, icon: nil)
            }

            HStack {
                Text("Match")
                Picker("", selection: self.$playlist.matchAll) {
                    Text("all").tag(true)
                    Text("any").tag(false)
                }
                .labelsHidden()
                .frame(width: 70)
                Text("of these rules")
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(self.$playlist.rules) { $rule in
                        RuleRow(rule: $rule) {
                            self.playlist.rules.removeAll { $0.id == rule.id }
                        }
                    }
                }
            }
            .frame(minHeight: 110, maxHeight: 260)

            Button("Add Rule", systemImage: "plus") {
                self.playlist.rules.append(SmartRule(field: .artist, op: .contains))
            }
            .buttonStyle(.quietSmall)

            Divider()

            HStack {
                Picker("Sort by", selection: self.$playlist.sort) {
                    ForEach(SmartSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 240)
                Spacer()
                Toggle("Limit to", isOn: self.$limitEnabled)
                TextField(
                    "",
                    value: Binding(get: { self.playlist.limit ?? 25 }, set: { self.playlist.limit = max(1, $0) }),
                    format: .number
                )
                .frame(width: 60)
                .disabled(!self.limitEnabled)
                Text("songs")
            }

            HStack {
                let matches = self.previewCount(self.effectivePlaylist)
                Text("\(matches) \(matches == 1 ? "song matches" : "songs match") right now")
                    .monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { self.dismiss() }
                    .buttonStyle(.quiet)
                    .keyboardShortcut(.cancelAction)
                Button(self.isNew ? "Create" : "Save") {
                    self.onSave(self.effectivePlaylist)
                    self.dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primary)
                .disabled(self.playlist.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { self.limitEnabled = self.playlist.limit != nil }
    }

    private var effectivePlaylist: SmartPlaylist {
        var copy = self.playlist
        copy.name = copy.name.trimmingCharacters(in: .whitespaces)
        if !self.limitEnabled { copy.limit = nil } else if copy.limit == nil { copy.limit = 25 }
        return copy
    }
}

private struct RuleRow: View {
    @Binding var rule: SmartRule
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { self.rule.field }, set: { self.rule.setField($0) })) {
                ForEach(SmartRule.Field.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 180)

            Picker("", selection: self.$rule.op) {
                ForEach(self.rule.field.operators) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 130)

            switch self.rule.field.kind {
            case .text:
                InkField(prompt: self.rule.field == .format ? "FLAC" : "Text", text: self.$rule.text, icon: nil)
            case .number, .days:
                TextField("", value: self.$rule.number, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                if self.rule.field.kind == .days { Text("days").foregroundStyle(.secondary) }
                Spacer()
            case .bool:
                Spacer()
            }

            Button("Remove rule", systemImage: "xmark", action: self.onDelete).buttonStyle(.icon(size: 24, symbol: 10))
        }
    }
}
