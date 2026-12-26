import AppKit
import SwiftUI

struct ListenTogetherView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Bindable private var service = ListenTogetherService.shared
    @State private var code = ""
    @State private var showServer = false
    @State private var copied: String?

    var body: some View {
        Page(self.service.isInRoom ? (self.service.isHost ? "Your room" : "In a room") : "Listen Together") {
            if self.service.connectionState != .disconnected || self.service.isInRoom {
                Text(self.connection).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(self.surface.dim)
            }
        } content: {
            if self.service.lastError != nil || self.service.statusMessage != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = self.service.lastError { self.message(error) { self.service.lastError = nil } }
                    if let status = self.service.statusMessage { self.message(status) { self.service.statusMessage = nil } }
                }
            }
            if self.service.isInRoom { self.room } else { self.lobby }
        }
    }

    private var connection: String {
        switch self.service.connectionState {
        case .disconnected: "Offline"
        case .connecting: "Connecting…"
        case .connected: self.service.serverLatencyMs.map { "Connected, \($0) ms" } ?? "Connected"
        case .reconnecting: "Reconnecting…"
        }
    }

    private func message(_ text: String, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 13, weight: .medium))
            Button("Dismiss", systemImage: "xmark", action: dismiss).buttonStyle(.icon(size: 24, symbol: 10))
        }
    }

    // MARK: Lobby

    @ViewBuilder
    private var lobby: some View {
        Text("One of you picks the music. Everyone hears the same second of it.")
            .font(.system(size: 15)).foregroundStyle(self.surface.dim).padding(.top, -20)
        VStack(alignment: .leading, spacing: 8) {
            Text("Your name in the room").font(.system(size: 13, weight: .semibold))
            InkField(prompt: "Name", text: self.$service.username, icon: nil).frame(width: 280)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Start a room").font(.display(34))
            Text("You get a code to send to friends. You choose who comes in.").font(.system(size: 13)).foregroundStyle(self.surface.dim)
            Button(self.service.connectionState == .connecting ? "Starting…" : "Start a Room") { self.service.createRoom() }
                .buttonStyle(.primary).disabled(self.service.connectionState == .connecting)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Join a room").font(.display(34))
            Text("Paste an invite link or type the 8-character code.").font(.system(size: 13)).foregroundStyle(self.surface.dim)
            HStack(spacing: 10) {
                InkField(prompt: "Code or link", text: self.$code, icon: nil).frame(width: 280)
                    .onSubmit { self.service.joinRoom(input: self.code) }
                Button(self.service.isWaitingForApproval ? "Waiting for the host…" : "Join") { self.service.joinRoom(input: self.code) }
                    .buttonStyle(.quiet)
                    .disabled(self.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || self.service.isWaitingForApproval)
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Button(self.showServer ? "Hide server settings" : "Use a different server") { self.showServer.toggle() }.buttonStyle(.quietSmall)
            if self.showServer {
                HStack(spacing: 8) {
                    InkField(prompt: "wss://", text: self.$service.serverURLString, icon: nil).frame(maxWidth: 380)
                    Button("Reset") { self.service.serverURLString = ListenTogetherService.defaultServerURL }.buttonStyle(.quietSmall)
                }
                Text("Rooms run through a third-party server unless you host your own. It sees the name you enter and what's playing.")
                    .font(.system(size: 12)).foregroundStyle(self.surface.dim)
            }
        }
    }

    // MARK: Room

    @ViewBuilder
    private var room: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(self.service.roomCode ?? "").font(.display(96)).foregroundStyle(self.surface.spot)
                .lineLimit(1).minimumScaleFactor(0.4).textSelection(.enabled)
            HStack(spacing: 10) {
                Button(self.copied == "link" ? "Link Copied" : "Copy Invite Link", systemImage: "link") { self.copy(self.service.inviteURLString, "link") }
                    .buttonStyle(.primary)
                Button(self.copied == "code" ? "Code Copied" : "Copy Code") { self.copy(self.service.roomCode, "code") }.buttonStyle(.quiet)
                if !self.service.isHost { Button("Sync Now") { self.service.requestSync() }.buttonStyle(.quiet) }
                Button("Leave") { self.service.leaveRoom() }.buttonStyle(.quiet)
            }
        }
        if self.service.isHost, !self.service.pendingJoinRequests.isEmpty {
            Shelf(title: "Waiting to come in") {
                ForEach(self.service.pendingJoinRequests) { request in
                    self.decision(request.username, nil, yes: "Let In", { self.service.approveJoin(userId: request.userId) }, no: { self.service.rejectJoin(userId: request.userId) })
                }
            }
        }
        if self.service.isHost, !self.service.pendingSuggestions.isEmpty {
            Shelf(title: "Suggested songs") {
                ForEach(self.service.pendingSuggestions) { item in
                    self.decision(item.trackInfo.title, "\(item.trackInfo.artist), from \(item.fromUsername)", yes: "Add to Queue", { self.service.approveSuggestion(item) }, no: { self.service.rejectSuggestion(item) })
                }
            }
        }
        if !self.service.isHost, let song = self.player.currentTrack, !song.videoId.hasPrefix("local://") {
            HStack(spacing: 12) {
                Text("Want the room to hear “\(song.title)”?").font(.system(size: 14, weight: .medium)).lineLimit(1)
                Button("Suggest It") { self.service.suggestTrack(song) }.buttonStyle(.quietSmall)
            }
        }
        Shelf(title: self.service.users.count == 1 ? "Just you so far" : "\(self.service.users.count) listening") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(self.service.users) { user in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(user.username).font(.display(34)).opacity(user.isConnected ? 1 : 0.45)
                        Text([user.isHost ? "Host" : nil, user.userId == self.service.userId ? "You" : nil, user.isConnected ? nil : "Reconnecting"]
                            .compactMap { $0 }.joined(separator: ", ")).font(.system(size: 13)).foregroundStyle(self.surface.dim)
                        Spacer()
                        if self.service.isHost, user.userId != self.service.userId {
                            Menu("Manage") {
                                Button("Make Host") { self.service.transferHost(to: user.userId) }
                                Button("Remove from Room", role: .destructive) { self.service.kickUser(userId: user.userId) }
                            }
                            .menuStyle(.button).buttonStyle(.quietSmall).fixedSize()
                        }
                    }
                    .lineLimit(1)
                }
            }
        }
    }

    private func decision(_ title: String, _ detail: String?, yes: String, _ accept: @escaping () -> Void, no: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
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
