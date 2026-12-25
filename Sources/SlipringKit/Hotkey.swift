/// System-wide hotkeys. They need no permission, unlike watching the keyboard.
import Carbon.HIToolbox

struct Hotkey: Equatable {
    let code: UInt32, modifiers: UInt32

    private static let modifierNames = ["ctrl": controlKey, "opt": optionKey, "shift": shiftKey, "cmd": cmdKey]
    private static let keys: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
        "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    /// Reads "ctrl+opt+x".
    init(_ text: String) throws {
        var parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let key = parts.popLast() ?? ""
        let held = parts.compactMap { Self.modifierNames[$0] }
        guard let code = Self.keys[key], held.count == parts.count, !held.isEmpty || key.count > 1 else {
            throw SetupError("Hotkey \"\(text)\": use ctrl, opt, shift or cmd, then a letter, a digit or f1 to f12, "
                             + "such as ctrl+opt+x.")
        }
        self.code = UInt32(code)
        modifiers = UInt32(held.reduce(0, |))
    }
}

/// Runs an action on the main thread whenever its hotkey is pressed.
final class Hotkeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var listening = false

    /// False if another program already has the hotkey.
    static func register(_ hotkey: Hotkey, action: @escaping () -> Void) -> Bool {
        if !listening {
            listening = true
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                Hotkeys.actions[id.id]?()
                return noErr
            }, 1, &kind, nil, nil)
        }
        let id = UInt32(actions.count + 1)
        var reference: EventHotKeyRef?
        let result = RegisterEventHotKey(hotkey.code, hotkey.modifiers, EventHotKeyID(signature: 0x534C_5052, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard result == noErr else { return false }
        actions[id] = action
        return true
    }
}
