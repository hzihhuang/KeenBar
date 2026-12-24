import AppKit
import Carbon
import Foundation

struct Shortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    private static let keys: [String: UInt32] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7, "KeyC": 8,
        "KeyV": 9, "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17,
        "Digit1": 18, "Digit2": 19, "Digit3": 20, "Digit4": 21, "Digit6": 22, "Digit5": 23,
        "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27, "Digit8": 28, "Digit0": 29,
        "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33, "KeyI": 34, "KeyP": 35,
        "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40, "Semicolon": 41, "Backslash": 42,
        "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47, "Space": 49, "Backquote": 50,
        "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
    ]
    private static let symbols = [
        "Equal": "=", "Minus": "−", "BracketRight": "]", "BracketLeft": "[", "Quote": "'", "Semicolon": ";",
        "Backslash": "\\", "Comma": ",", "Slash": "/", "Period": ".", "Space": "空格", "Backquote": "`",
        "ArrowLeft": "←", "ArrowRight": "→", "ArrowDown": "↓", "ArrowUp": "↑",
    ]

    init?(event: NSEvent, allowUnmodified: Bool) {
        guard let key = Self.keys.first(where: { $0.value == UInt32(event.keyCode) })?.key else { return nil }
        let flags = event.modifierFlags
        self.init(
            [
                "code": key, "control": flags.contains(.control), "option": flags.contains(.option),
                "shift": flags.contains(.shift), "command": flags.contains(.command),
            ], allowUnmodified: allowUnmodified)
    }

    init?(_ data: [String: Any], allowUnmodified: Bool = false) {
        guard let name = data["code"] as? String, let code = Self.keys[name] else { return nil }
        var modifiers: UInt32 = 0
        for (field, flag) in [("control", controlKey), ("option", optionKey), ("shift", shiftKey), ("command", cmdKey)]
        {
            if data[field] as? Bool == true { modifiers |= UInt32(flag) }
        }
        guard allowUnmodified || modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
        self.code = code
        self.modifiers = modifiers
        self.key = Self.symbols[name] ?? String(name.suffix(1))
    }

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .compactMap { modifiers & UInt32($0.0) != 0 ? $0.1 : nil }.joined() + (code == Self.keys["Space"] ? L("空格") : key)
    }

    func matches(_ event: NSEvent) -> Bool {
        guard UInt32(event.keyCode) == code else { return false }
        let flags: [(NSEvent.ModifierFlags, Int)] = [
            (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey),
        ]
        let pressed = flags.reduce(UInt32(0)) { mask, flag in
            event.modifierFlags.contains(flag.0) ? mask | UInt32(flag.1) : mask
        }
        return pressed == modifiers
    }
}

final class Hotkeys {
    private let signature: OSType = 0x514C_414E  // QLAN
    private var serial: UInt32 = 0
    private var events = [UInt32: () -> Void]()
    private var pressed = Set<UInt32>()
    private var registrations = [String: (id: UInt32, ref: EventHotKeyRef, shortcut: Shortcut)]()
    private var handler: EventHandlerRef?

    init() {
        let eventSpecs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, pointer in
                guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<Hotkeys>.fromOpaque(pointer).takeUnretainedValue()
                var identifier = EventHotKeyID()
                let result = GetEventParameter(
                    event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard result == noErr, identifier.signature == owner.signature,
                    let action = owner.events[identifier.id]
                else { return OSStatus(eventNotHandledErr) }
                if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                    owner.pressed.remove(identifier.id)
                } else if owner.pressed.insert(identifier.id).inserted {
                    action()
                }
                return noErr
            }, eventSpecs.count, eventSpecs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        for key in Array(registrations.keys) { remove(key) }
        if let handler { RemoveEventHandler(handler) }
    }

    func set(_ target: String, shortcut: Shortcut, action: @escaping () -> Void) -> Bool {
        if registrations[target]?.shortcut == shortcut { return true }
        guard handler != nil,
            !registrations.values.contains(where: {
                $0.shortcut.code == shortcut.code && $0.shortcut.modifiers == shortcut.modifiers
            })
        else { return false }
        serial &+= 1
        let id = EventHotKeyID(signature: signature, id: serial)
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
            let ref
        else { return false }
        remove(target)
        registrations[target] = (serial, ref, shortcut)
        events[serial] = action
        return true
    }

    func remove(_ target: String) {
        if let registration = registrations.removeValue(forKey: target) {
            UnregisterEventHotKey(registration.ref)
            events.removeValue(forKey: registration.id)
            pressed.remove(registration.id)
        }
    }

    // Dispatch only inside this process; a test never injects keystrokes into another app.
    func sendTestEvent(_ target: String, pressed: Bool) -> Bool {
        guard CommandLine.arguments.contains("--ui-test"), let registration = registrations[target] else {
            return false
        }
        var event: EventRef?
        let kind = pressed ? kEventHotKeyPressed : kEventHotKeyReleased
        guard
            CreateEvent(
                nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(),
                EventAttributes(kEventAttributeNone), &event) == noErr, let event
        else { return false }
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: signature, id: registration.id)
        guard
            SetEventParameter(
                event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size, &id) == noErr
        else { return false }
        return SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
    }

    func contains(_ target: String) -> Bool { registrations[target] != nil }
}
