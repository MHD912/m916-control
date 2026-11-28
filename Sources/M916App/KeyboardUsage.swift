import AppKit
import SwiftUI

enum KeyboardUsage {
    struct Item: Identifiable {
        var id: UInt8
        var label: String
    }

    private static let map: [UInt16: (UInt8, String)] = [
        0: (4, "A"), 1: (22, "S"), 2: (7, "D"), 3: (9, "F"), 4: (11, "H"),
        5: (10, "G"), 6: (29, "Z"), 7: (27, "X"), 8: (6, "C"), 9: (25, "V"),
        10: (100, "ISO Section"), 11: (5, "B"), 12: (20, "Q"), 13: (26, "W"),
        14: (8, "E"), 15: (21, "R"), 16: (28, "Y"), 17: (23, "T"),
        18: (30, "1"), 19: (31, "2"), 20: (32, "3"), 21: (33, "4"), 22: (35, "6"),
        23: (34, "5"), 24: (46, "="), 25: (38, "9"), 26: (36, "7"), 27: (45, "−"),
        28: (37, "8"), 29: (39, "0"), 30: (48, "]"), 31: (18, "O"), 32: (24, "U"),
        33: (47, "["), 34: (12, "I"), 35: (19, "P"), 36: (40, "Return"),
        37: (15, "L"), 38: (13, "J"), 39: (52, "'"), 40: (14, "K"), 41: (51, ";"),
        42: (49, "\\"), 43: (54, ","), 44: (56, "/"), 45: (17, "N"), 46: (16, "M"),
        47: (55, "."), 48: (43, "Tab"), 49: (44, "Space"), 50: (53, "`"),
        51: (42, "Backspace"), 53: (41, "Escape"), 54: (231, "Right Command"),
        55: (227, "Left Command"), 56: (225, "Left Shift"), 57: (57, "Caps Lock"),
        58: (226, "Left Option"), 59: (224, "Left Control"), 60: (229, "Right Shift"),
        61: (230, "Right Option"), 62: (228, "Right Control"), 64: (108, "F17"),
        65: (99, "Keypad ."), 67: (85, "Keypad ×"), 69: (87, "Keypad +"), 71: (83, "Keypad Clear"),
        75: (84, "Keypad ÷"), 76: (88, "Keypad Enter"), 78: (86, "Keypad −"), 79: (109, "F18"),
        80: (110, "F19"), 81: (103, "Keypad ="), 82: (98, "Keypad 0"), 83: (89, "Keypad 1"),
        84: (90, "Keypad 2"), 85: (91, "Keypad 3"), 86: (92, "Keypad 4"), 87: (93, "Keypad 5"),
        88: (94, "Keypad 6"), 89: (95, "Keypad 7"), 90: (111, "F20"), 91: (96, "Keypad 8"),
        92: (97, "Keypad 9"), 96: (62, "F5"), 97: (63, "F6"), 98: (64, "F7"), 99: (60, "F3"),
        100: (65, "F8"), 101: (66, "F9"), 103: (68, "F11"), 105: (104, "F13"),
        106: (107, "F16"), 107: (105, "F14"), 109: (67, "F10"), 111: (69, "F12"),
        113: (106, "F15"), 114: (117, "Help"), 115: (74, "Home"), 116: (75, "Page Up"),
        117: (76, "Forward Delete"), 118: (61, "F4"), 119: (77, "End"), 120: (59, "F2"),
        121: (78, "Page Down"), 122: (58, "F1"), 123: (80, "Left Arrow"), 124: (79, "Right Arrow"),
        125: (81, "Down Arrow"), 126: (82, "Up Arrow")
    ]

    static let items = map.values
        .sorted { $0.0 < $1.0 }
        .map { Item(id: $0.0, label: $0.1) }
    private static let names = Dictionary(uniqueKeysWithValues: map.values)

    static func fromMacCode(_ code: UInt16) -> UInt8? { map[code]?.0 }

    static func label(_ usage: UInt8) -> String {
        names[usage] ?? String(format: "Usage 0x%02X", usage)
    }
}

struct EventCapture: NSViewRepresentable {
    var title: String
    var onKey: ((UInt8, Bool, TimeInterval) -> Void)?
    var onMouse: ((Int, Bool, TimeInterval) -> Void)?

    init(
        _ title: String,
        onKey: ((UInt8, Bool, TimeInterval) -> Void)?,
        onMouse: ((Int, Bool, TimeInterval) -> Void)? = nil
    ) {
        self.title = title
        self.onKey = onKey
        self.onMouse = onMouse
    }

    func makeNSView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.onKey = onKey
        view.onMouse = onMouse
        view.prompt.stringValue = title
    }

    final class CaptureView: NSView {
        var onKey: ((UInt8, Bool, TimeInterval) -> Void)?
        var onMouse: ((Int, Bool, TimeInterval) -> Void)?
        let prompt = NSTextField(labelWithString: "")
        private var pressedModifiers = Set<UInt8>()

        override var acceptsFirstResponder: Bool { onKey != nil }
        override var intrinsicContentSize: NSSize { NSSize(width: 126, height: 27) }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 5
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.11).cgColor
            prompt.translatesAutoresizingMaskIntoConstraints = false
            prompt.font = .preferredFont(forTextStyle: .callout)
            prompt.alignment = .center
            addSubview(prompt)
            NSLayoutConstraint.activate([
                prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                prompt.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if acceptsFirstResponder, let window { window.makeFirstResponder(self) }
        }

        override func keyDown(with event: NSEvent) {
            if !event.isARepeat, let code = KeyboardUsage.fromMacCode(event.keyCode) {
                onKey?(code, true, event.timestamp)
            }
        }

        override func keyUp(with event: NSEvent) {
            if let code = KeyboardUsage.fromMacCode(event.keyCode) {
                onKey?(code, false, event.timestamp)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard acceptsFirstResponder, window?.firstResponder === self else { return false }
            keyDown(with: event)
            return true
        }

        override func flagsChanged(with event: NSEvent) {
            guard let code = KeyboardUsage.fromMacCode(event.keyCode) else { return }
            if pressedModifiers.remove(code) == nil {
                pressedModifiers.insert(code)
                onKey?(code, true, event.timestamp)
            } else {
                onKey?(code, false, event.timestamp)
            }
        }

        override func mouseDown(with event: NSEvent) {
            if acceptsFirstResponder { window?.makeFirstResponder(self) }
            recordMouse(event, down: true)
        }

        override func mouseUp(with event: NSEvent) { recordMouse(event, down: false) }
        override func rightMouseDown(with event: NSEvent) { recordMouse(event, down: true) }
        override func rightMouseUp(with event: NSEvent) { recordMouse(event, down: false) }
        override func otherMouseDown(with event: NSEvent) { recordMouse(event, down: true) }
        override func otherMouseUp(with event: NSEvent) { recordMouse(event, down: false) }

        private func recordMouse(_ event: NSEvent, down: Bool) {
            guard (0...4).contains(event.buttonNumber) else { return }
            onMouse?(1 << event.buttonNumber, down, event.timestamp)
        }
    }
}
