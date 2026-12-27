import AppKit
import SwiftUI

struct ListenTogetherView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth
    @Bindable private var service = ListenTogetherService.shared
    @State private var code = ""
    @State private var showServer = false
    @State private var copied: String?

    var body: some View {
        Page("") {
            if self.pageWidth > 380 {
                HStack(alignment: .center, spacing: 20) {
                    self.words.frame(maxWidth: .infinity, alignment: .leading)
                    self.table.frame(width: min(440, self.pageWidth * 0.54))
                }
            } else {
                VStack(alignment: .leading, spacing: 20) { self.words; self.table }
            }
            if self.service.lastError != nil || self.service.statusMessage != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = self.service.lastError { self.message(error, "exclamationmark.triangle.fill") { self.service.lastError = nil } }
                    if let status = self.service.statusMessage { self.message(status, nil) { self.service.statusMessage = nil } }
                }
            }
            if self.service.isInRoom { self.room } else { self.lobby }
        }
    }

    // MARK: Table

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(self.title).font(.display(54)).lineHeight(.multiple(factor: 0.95)).lineLimit(2).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            if self.service.isInRoom { self.invite } else { self.start }
        }
    }

    private var title: String {
        guard self.service.isInRoom else { return "Listen Together" }
        if self.service.isHost { return "Your room" }
        return self.service.users.first(where: \.isHost).map { "\($0.username)’s room" } ?? "In a room"
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("One of you picks the music. Everyone hears the same second of it.")
                .font(.system(size: 14)).foregroundStyle(self.surface.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            Text("Your name in the room").font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).padding(.top, 20)
            InkField(prompt: "Name", text: self.$service.username, icon: nil).frame(maxWidth: 240).padding(.top, 7)
            Button(self.isStarting ? "Starting…" : "Start a Room") { self.service.createRoom() }
                .buttonStyle(.primary).disabled(self.isStarting || self.service.isWaitingForApproval).padding(.top, 14)
        }
    }

    private var isStarting: Bool { self.service.connectionState == .connecting && !self.service.isWaitingForApproval }

    private var invite: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(self.connection).font(.system(size: 13)).monospacedDigit().foregroundStyle(self.surface.dim).padding(.top, 12)
            Text(self.service.roomCode ?? "").font(.display(46)).foregroundStyle(self.surface.spot)
                .lineLimit(1).minimumScaleFactor(0.4).textSelection(.enabled).padding(.top, 16)
                .accessibilityLabel("Room code \(self.service.roomCode ?? "")")
            Button(self.copied == "link" ? "Link Copied" : "Copy Invite Link", systemImage: "link") { self.copy(self.service.inviteURLString, "link") }
                .buttonStyle(.primary).padding(.top, 8)
            HStack(spacing: 8) {
                Button(self.copied == "code" ? "Copied" : "Copy Code") { self.copy(self.service.roomCode, "code") }.buttonStyle(.quietSmall)
                if !self.service.isHost { Button("Sync Now") { self.service.requestSync() }.buttonStyle(.quietSmall) }
                Button("Leave") { self.service.leaveRoom() }.buttonStyle(.quietSmall)
            }
            .padding(.top, 10)
        }
    }

    private var table: some View {
        RoundTable(seats: self.seats, song: self.song, actions: self.service.isInRoom ? { self.actions(for: $0) } : nil)
    }

    /// Guests see what the room plays, which may not be what their own player shows yet.
    private var song: Song? {
        self.service.isInRoom && !self.service.isHost ? self.service.currentSyncedTrack?.toSong() ?? self.player.currentTrack : self.player.currentTrack
    }

    private var seats: [RoundTable.Seat] {
        guard self.service.isInRoom else {
            return RoundTable.fill([.init(id: "me", name: self.service.username.trimmingCharacters(in: .whitespaces))], to: 6)
        }
        let people = self.service.users.sorted { a, _ in a.userId == self.service.userId }.map { user in
            RoundTable.Seat(id: user.userId, name: user.username,
                            note: !user.isConnected ? "Away" : user.isHost ? "Host" : user.userId == self.service.userId ? "You" : nil,
                            isAway: !user.isConnected)
        }
        let asking = self.service.isHost ? self.service.pendingJoinRequests.map { RoundTable.Seat(id: $0.userId, name: $0.username, note: "Wants in", kind: .asking) } : []
        return RoundTable.fill(people + asking, to: max(6, people.count + asking.count + 1))
    }

    private func actions(for seat: RoundTable.Seat) -> [(title: String, run: () -> Void)] {
        switch seat.kind {
        case .empty: return [("Copy invite link", { self.copy(self.service.inviteURLString, "link") })]
        case .asking: return [("Let In", { self.service.approveJoin(userId: seat.id) }), ("Decline", { self.service.rejectJoin(userId: seat.id) })]
        case .person:
            guard self.service.isHost, seat.id != self.service.userId else { return [] }
            return [("Make Host", { self.service.transferHost(to: seat.id) }), ("Remove from Room", { self.service.kickUser(userId: seat.id) })]
        }
    }

    /// Rooms only carry YouTube Music songs, so say so before someone wonders why it is quiet.
    private var cannotShare: Bool { self.player.currentTrack?.videoId.contains("://") == true }

    private var connection: String {
        switch self.service.connectionState {
        case .disconnected: "Offline"
        case .connecting: "Connecting…"
        case .connected: self.service.serverLatencyMs.map { "Connected, \($0) ms" } ?? "Connected"
        case .reconnecting: "Reconnecting…"
        }
    }

    private func message(_ text: String, _ symbol: String?, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            if let symbol { Image(systemName: symbol).foregroundStyle(self.surface.spot) }
            Text(text).font(.system(size: 13, weight: .medium))
            Button("Dismiss", systemImage: "xmark", action: dismiss).buttonStyle(.icon(size: 24, symbol: 10))
        }
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(22).frame(maxWidth: .infinity, alignment: .leading).panelGlass(in: .rect(cornerRadius: 22))
    }

    // MARK: Lobby

    @ViewBuilder
    private var lobby: some View {
        self.panel {
            VStack(alignment: .leading, spacing: 2) {
                Text("Got a code?").font(.display(27)).accessibilityAddTraits(.isHeader)
                Text("Type it, or paste the whole invite link.").font(.system(size: 13)).foregroundStyle(self.surface.dim)
            }
            HStack(spacing: 14) {
                CodeSlots(code: self.$code) { self.service.joinRoom(input: self.code) }
                Button(self.service.isWaitingForApproval ? "Waiting…" : "Join") { self.service.joinRoom(input: self.code) }
                    .buttonStyle(.quiet).disabled(self.code.count < 4 || self.service.isWaitingForApproval)
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Rooms play YouTube Music songs. Apple Music, radio and your own files stay on your Mac.")
                .font(.system(size: 13)).foregroundStyle(self.surface.dim).fixedSize(horizontal: false, vertical: true)
            Button(self.showServer ? "Hide server settings" : "Use a different server") { self.showServer.toggle() }.buttonStyle(.quietSmall)
            if self.showServer {
                HStack(spacing: 8) {
                    InkField(prompt: "wss://", text: self.$service.serverURLString, icon: nil).frame(maxWidth: 380)
                    Button("Reset") { self.service.serverURLString = ListenTogetherService.defaultServerURL }.buttonStyle(.quietSmall)
                }
                Text("Rooms run through a third-party server unless you host your own. It sees the name you enter and what's playing.")
                    .font(.system(size: 12)).foregroundStyle(self.surface.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, -16)
    }

    // MARK: Room

    @ViewBuilder
    private var room: some View {
        if self.service.isHost, self.cannotShare {
            self.panel {
                HStack(spacing: 14) {
                    Text("Only you can hear this one. Rooms play YouTube Music songs, so pick one of those to share it.")
                        .font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if self.service.isHost, !self.service.pendingJoinRequests.isEmpty {
            self.panel {
                Text("At the door").font(.display(27)).accessibilityAddTraits(.isHeader)
                ForEach(self.service.pendingJoinRequests) { request in
                    self.decision(request.username, nil, yes: "Let In", { self.service.approveJoin(userId: request.userId) }, no: { self.service.rejectJoin(userId: request.userId) }) {
                        Circle().fill(Print.paper(request.username))
                            .overlay { Text(request.username.prefix(1).uppercased()).font(.display(24)).foregroundStyle(Print.ink(request.username)) }
                    }
                }
            }
        }
        if self.service.isHost, !self.service.pendingSuggestions.isEmpty {
            self.panel {
                Text("Suggested for the room").font(.display(27)).accessibilityAddTraits(.isHeader)
                ForEach(self.service.pendingSuggestions) { item in
                    self.decision(item.trackInfo.title, "\(item.trackInfo.artist), from \(item.fromUsername)", yes: "Add to Queue", { self.service.approveSuggestion(item) }, no: { self.service.rejectSuggestion(item) }) {
                        Sleeve(song: item.trackInfo.toSong(), radius: 7)
                    }
                }
            }
        }
        if !self.service.isHost, let song = self.player.currentTrack, !self.cannotShare, song.videoId != self.service.currentSyncedTrack?.id {
            self.panel {
                HStack(spacing: 14) {
                    Sleeve(song: song, radius: 7).frame(width: 42, height: 42)
                    Text("Want the room to hear “\(song.title)”?").font(.system(size: 14, weight: .medium)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Suggest It") { self.service.suggestTrack(song) }.buttonStyle(.quietSmall)
                }
            }
        }
    }

    private func decision(_ title: String, _ detail: String?, yes: String, _ accept: @escaping () -> Void, no: @escaping () -> Void, @ViewBuilder picture: () -> some View) -> some View {
        HStack(spacing: 12) {
            picture().frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(self.surface.dim) }
            }
            .lineLimit(1)
            Spacer()
            Button(yes, action: accept).buttonStyle(.quietSmall)
            Button("Decline", systemImage: "xmark", action: no).buttonStyle(.icon(size: 27, symbol: 11))
        }
    }

    private func copy(_ text: String?, _ kind: String) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        self.copied = kind
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if self.copied == kind { self.copied = nil }
        }
    }
}
