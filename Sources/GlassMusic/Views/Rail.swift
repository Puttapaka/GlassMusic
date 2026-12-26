import SwiftUI

/// Navigation set in type. Library, Liked, History and Files are one place with tabs.
struct Rail: View {
    @Binding var selection: NavigationItem
    let reselect: () -> Void
    let signIn: () -> Void
    @Environment(\.ink) private var ink
    @Environment(\.surface) private var surface

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(NavigationItem.railGroups.indices, id: \.self) { index in
                        ForEach(NavigationItem.railGroups[index]) { self.row($0) }
                        if index < NavigationItem.railGroups.count - 1 { Color.clear.frame(height: 20) }
                    }
                }
                .padding(.top, 54)
            }
            .scrollIndicators(.never)
            AccountButton(signIn: self.signIn).padding(.bottom, 10)
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .panelGlass(in: .rect(cornerRadius: Metrics.panelRadius))
    }

    private func row(_ item: NavigationItem) -> some View {
        let isOn = self.selection.railItem == item
        return RailRow(title: item.railTitle, symbol: item.symbol, isOn: isOn) {
            if isOn { self.reselect() } else { self.selection = item == .library ? .libraryStart : item }
        }
        .modifier(SearchShortcut(isOn: item == .search))
    }
}

private struct SearchShortcut: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        if self.isOn { content.keyboardShortcut("f", modifiers: .command) } else { content }
    }
}

private struct RailRow: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.surface) private var surface
    @State private var hovering = false

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: 9) {
                Image(systemName: self.symbol).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                    .foregroundStyle(self.isOn ? self.surface.spot : self.surface.dim)
                Text(self.title).foregroundStyle(self.isOn || self.hovering ? self.surface.text : self.surface.dim)
            }
                .font(.system(size: 14, weight: self.isOn ? .semibold : .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9).frame(height: 34)
                .background(self.isOn ? self.surface.text.opacity(0.13) : self.hovering ? self.surface.hover : .clear, in: .capsule)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { self.hovering = $0 }
        .accessibilityAddTraits(self.isOn ? .isSelected : [])
    }
}

private struct AccountButton: View {
    let signIn: () -> Void
    @Environment(AuthService.self) private var auth
    @Environment(\.surface) private var surface
    @Environment(\.openSettings) private var openSettings
    private let apple = AppleMusicService.shared

    private var label: String {
        let count = (self.apple.isAuthorized ? 1 : 0) + (self.auth.isLoggedIn ? 1 : 0)
        return count == 0 ? "Connect" : count == 1 ? "1 account" : "2 accounts"
    }

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                if self.apple.isAuthorized {
                    Label("Apple Music connected", systemImage: "checkmark")
                } else {
                    Button("Connect Apple Music…") { Task { await self.apple.requestAccess() } }.disabled(self.apple.isRefused)
                }
                if AppEdition.includesYouTube {
                    if self.auth.isLoggedIn {
                        Label("YouTube Music signed in", systemImage: "checkmark")
                        Divider()
                        Button("Sign Out of YouTube Music") { Task { await self.auth.signOut() } }
                    } else {
                        Button("Sign In to YouTube Music…", action: self.signIn)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(self.label).font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(self.surface.dim).frame(height: 30).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Apple Music and YouTube Music accounts")
            Spacer()
            Button("Settings", systemImage: "gearshape.fill") { self.openSettings() }
                .buttonStyle(.icon(size: 30, symbol: 13)).help("Settings (⌘,)")
        }
        .padding(.leading, 11)
    }
}
