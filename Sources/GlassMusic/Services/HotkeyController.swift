import AppKit
import Observation
import Carbon.HIToolbox

/// Keyboard control that SwiftUI menu shortcuts can't do safely:
/// - Space toggles playback only when no text field is being edited
///   (a plain-Space menu shortcut used to swallow spaces typed into Search).
/// - System-wide hotkeys (⌃⌥⌘Space / ⌃⌥⌘→ / ⌃⌥⌘←) that work while the app is in the background.
enum GlobalHotkeyModifiers: String, CaseIterable, Identifiable {
    case controlOptionCommand = "⌃⌥⌘"
    case optionCommand = "⌥⌘"
    case controlCommand = "⌃⌘"
    case controlOption = "⌃⌥"
    case shiftOptionCommand = "⇧⌥⌘"

    var id: String { self.rawValue }

    var carbonFlags: UInt32 {
        switch self {
        case .controlOptionCommand: UInt32(cmdKey | optionKey | controlKey)
        case .optionCommand: UInt32(cmdKey | optionKey)
        case .controlCommand: UInt32(cmdKey | controlKey)
        case .controlOption: UInt32(controlKey | optionKey)
        case .shiftOptionCommand: UInt32(cmdKey | optionKey | shiftKey)
        }
    }
}

@MainActor
@Observable
final class HotkeyController {
    static let shared = HotkeyController()

    var globalHotkeysEnabled: Bool = UserDefaults.standard.object(forKey: "glassmusic.hotkeys.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(self.globalHotkeysEnabled, forKey: "glassmusic.hotkeys.enabled")
            self.registerHotkeys()
        }
    }

    var modifiers: GlobalHotkeyModifiers = GlobalHotkeyModifiers(
        rawValue: UserDefaults.standard.string(forKey: "glassmusic.hotkeys.modifiers") ?? ""
    ) ?? .controlOptionCommand {
        didSet {
            UserDefaults.standard.set(self.modifiers.rawValue, forKey: "glassmusic.hotkeys.modifiers")
            self.registerHotkeys()
        }
    }

    /// Names of shortcuts macOS refused because another app already owns them.
    private(set) var conflictingHotkeys: [String] = []

    private weak var playerService: PlayerService?
    private var localMonitor: Any?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var handlerInstalled = false

    private init() {}

    func configure(playerService: PlayerService) {
        self.playerService = playerService
        self.installSpaceMonitor()
        self.installGlobalHotkeys()
    }

    private func installSpaceMonitor() {
        guard self.localMonitor == nil else { return }
        self.localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Space),
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                  !Self.isEditingText(in: event.window)
            else { return event }
            self?.playerService?.togglePlayPause()
            return nil
        }
    }

    private static func isEditingText(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let textView = responder as? NSTextView, textView.isEditable { return true }
        return responder is NSTextField
    }

    // MARK: - Global hotkeys

    private enum HotkeyID: UInt32 {
        case playPause = 1
        case next = 2
        case previous = 3
    }

    private func installGlobalHotkeys() {
        guard !self.handlerInstalled else { return }
        self.handlerInstalled = true

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            let id = hotKeyID.id
            Task { @MainActor in
                HotkeyController.shared.handleHotkey(id)
            }
            return noErr
        }, 1, &eventType, nil, nil)

        self.registerHotkeys()
    }

    private func registerHotkeys() {
        for ref in self.hotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        self.hotKeyRefs.removeAll()
        self.conflictingHotkeys.removeAll()
        guard self.handlerInstalled, self.globalHotkeysEnabled else { return }
        let flags = self.modifiers.carbonFlags
        self.register(keyCode: UInt32(kVK_Space), modifiers: flags, id: .playPause, name: "\(self.modifiers.rawValue) Space")
        self.register(keyCode: UInt32(kVK_RightArrow), modifiers: flags, id: .next, name: "\(self.modifiers.rawValue) →")
        self.register(keyCode: UInt32(kVK_LeftArrow), modifiers: flags, id: .previous, name: "\(self.modifiers.rawValue) ←")
    }

    private func register(keyCode: UInt32, modifiers: UInt32, id: HotkeyID, name: String) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x474D_5553), id: id.rawValue) // 'GMUS'
        if RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr {
            self.hotKeyRefs.append(ref)
        } else {
            self.conflictingHotkeys.append(name)
        }
    }

    private func handleHotkey(_ rawID: UInt32) {
        guard let player = self.playerService, let id = HotkeyID(rawValue: rawID) else { return }
        switch id {
        case .playPause: player.togglePlayPause()
        case .next: player.next()
        case .previous: player.previous()
        }
    }
}
