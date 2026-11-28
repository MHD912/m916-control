import Foundation

public struct M916Event: Equatable, Codable, Sendable {
    public var type: UInt8
    public var state: UInt8
    public var value: UInt16
    public var delay: UInt16

    public init(type: UInt8, state: UInt8, value: UInt16, delay: UInt16 = 0) {
        self.type = type
        self.state = state
        self.value = value
        self.delay = delay
    }

    var flashBytes: [UInt8] {
        let edge: UInt8 = state == 0 ? 0x80 : (state == 1 ? 0x40 : 0)
        return [edge | (type & 0x0f), UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
    }

    init(flash: ArraySlice<UInt8>, delay: UInt16 = 0) {
        let bytes = Array(flash)
        let edge = bytes[0] & 0xc0
        self.init(type: bytes[0] & 0x0f,
                  state: edge == 0x80 ? 0 : (edge == 0x40 ? 1 : 2),
                  value: UInt16(bytes[1]) | (UInt16(bytes[2]) << 8), delay: delay)
    }
}

public struct M916Macro: Equatable, Codable, Sendable {
    public var name: String
    public var events: [M916Event]
    public var repeatCount: UInt8

    public init(name: String, events: [M916Event], repeatCount: UInt8 = 1) {
        self.name = name
        self.events = events
        self.repeatCount = repeatCount
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.events == rhs.events && lhs.repeatCount == rhs.repeatCount
    }
}

public enum M916Error: LocalizedError, Equatable {
    case invalidSettings(String)
    case invalidReply(UInt8)
    case verifyFailed(Int)
    case receiverSettingsChanged
    case rollbackIncomplete
    case profileMismatch
    case noDevice
    case unsupportedMouse
    case pairingFailed
    case busy

    public var errorDescription: String? {
        switch self {
        case .invalidSettings(let message): message
        case .invalidReply(let command): String(format: "Unexpected mouse response to command %02X.", command)
        case .verifyFailed(let address): String(format: "The mouse did not retain the setting at address %04X. Reload from the device before retrying.", address)
        case .receiverSettingsChanged: "The receiver settings changed. Reload them before retrying."
        case .rollbackIncomplete:
            "A settings write could not be fully reversed. Reconnect the mouse and reload its settings. The original settings are in the backup."
        case .profileMismatch: "The mouse did not confirm the selected profile."
        case .noDevice: "Connect the M916-PRO-4K by USB or through its receiver."
        case .unsupportedMouse: "This connection reports a different mouse model. Connect or pair the M916-PRO-4K."
        case .pairingFailed: "The receiver did not confirm pairing."
        case .busy: "A mouse operation is already in progress."
        }
    }
}

public struct M916Profile: Equatable, Sendable {
    public static let size = 0x1b00
    public static let configSize = 0xc0
    public static let buttonCount = 6
    public static let slots = 16
    public static let rates = [125: UInt8(8), 250: 4, 500: 2, 1000: 1, 2000: 16, 4000: 32]
    public static let mouseConfigOffsets = [0x00, 0x02, 0x04, 0x06, 0x08, 0x0a, 0xa9, 0xab, 0xad, 0xaf, 0xb1, 0xb3, 0xb5, 0xb7, 0xb9]
    public static let dpiLEDOffsets = [0x4c, 0x4e, 0x50, 0x52]

    public private(set) var bytes: [UInt8]

    public init() { bytes = Array(repeating: 0xff, count: Self.size) }

    public init(bytes: [UInt8]) throws {
        guard bytes.count == Self.size else { throw M916Error.invalidSettings("Invalid profile size.") }
        self.bytes = bytes
    }

    public static func checksum(_ bytes: some Sequence<UInt8>) -> UInt8 {
        0x55 &- bytes.reduce(UInt8(0), &+)
    }

    public static func shortcutAddress(_ slot: Int) -> Int { 0x100 + slot * 0x20 }
    public static func macroAddress(_ slot: Int) -> Int { 0x300 + slot * 0x180 }

    public mutating func replace(at address: Int, with data: [UInt8]) {
        bytes.replaceSubrange(address..<(address + data.count), with: data)
    }

    public func record(at address: Int, count: Int) -> [UInt8]? {
        let data = bytes[address..<(address + count)]
        guard Self.checksum(data) == bytes[address + count] else { return nil }
        return Array(data)
    }

    public func byte(at address: Int, default fallback: UInt8) -> UInt8 {
        record(at: address, count: 1)?.first ?? fallback
    }

    public mutating func set(at address: Int, _ data: [UInt8]) {
        replace(at: address, with: data + [Self.checksum(data)])
    }

    public mutating func set(at address: Int, _ value: UInt8) {
        set(at: address, [value])
    }

    public static func dpi(from data: [UInt8]) -> Int {
        let extensionByte = Int(data[2])
        let high = max(extensionByte >> 6, extensionByte >> 2 & 0x03)
        var dpi = ((high << 8 | Int(data[0])) + 1) * 50
        if extensionByte & 0x22 != 0 { dpi *= 2 }
        if extensionByte & 0x11 != 0 { dpi *= 2 }
        return dpi
    }

    public static func dpiBytes(_ dpi: Int) throws -> [UInt8] {
        guard (50...26000).contains(dpi), dpi % 50 == 0 else {
            throw M916Error.invalidSettings("DPI must be between 50 and 26,000 in steps of 50.")
        }
        let code = dpi / 50 - 1
        let low = UInt8(truncatingIfNeeded: code)
        let high = UInt8(code >> 8)
        return [low, low, high << 6 | high << 2]
    }

    public func shortcut(at slot: Int) -> [M916Event]? {
        let address = Self.shortcutAddress(slot)
        let count = Int(bytes[address])
        guard (2...6).contains(count),
              let data = record(at: address, count: 1 + count * 3) else { return nil }
        return stride(from: 1, to: data.count, by: 3).map {
            M916Event(flash: data[$0..<($0 + 3)])
        }
    }

    public mutating func setShortcut(_ events: [M916Event], at slot: Int) throws {
        guard (2...6).contains(events.count), (0..<Self.slots).contains(slot) else {
            throw M916Error.invalidSettings("A shortcut requires one to three keys.")
        }
        set(at: Self.shortcutAddress(slot), [UInt8(events.count)] + events.flatMap(\.flashBytes))
    }

    public mutating func clearShortcut(at slot: Int) {
        replace(at: Self.shortcutAddress(slot), with: [0, 0xff])
    }

    public func macro(at slot: Int) -> M916Macro? {
        let address = Self.macroAddress(slot)
        let nameLength = Int(bytes[address])
        let count = Int(bytes[address + 31])
        guard (1...30).contains(nameLength), (2...70).contains(count),
              let data = record(at: address + 31, count: 1 + count * 5) else { return nil }
        let name = String(decoding: bytes[(address + 1)..<(address + 1 + nameLength)], as: UTF8.self)
        let events = stride(from: 1, to: data.count, by: 5).map { index in
            let delay = UInt16(data[index + 3]) << 8 | UInt16(data[index + 4])
            return M916Event(flash: data[index..<(index + 3)], delay: delay)
        }
        return M916Macro(name: name, events: events)
    }

    public mutating func clearMacro(at slot: Int) {
        setMacroName([], at: slot)
        set(at: Self.macroAddress(slot) + 31, 0)
    }

    mutating func setMacroName(_ name: [UInt8], at slot: Int) {
        let header = [UInt8(name.count)] + name + Array(repeating: UInt8(0xff), count: 30 - name.count)
        replace(at: Self.macroAddress(slot), with: header)
    }

    public mutating func setMacro(_ macro: M916Macro, at slot: Int) throws {
        let name = Array(macro.name.utf8)
        guard (1...30).contains(name.count), (2...70).contains(macro.events.count),
              (0..<Self.slots).contains(slot) else {
            throw M916Error.invalidSettings("A mouse macro needs a name of up to 30 UTF-8 bytes and 2–70 actions.")
        }
        setMacroName(name, at: slot)
        var contexts: [UInt8] = [UInt8(macro.events.count)]
        for event in macro.events {
            contexts += event.flashBytes + [UInt8(event.delay >> 8), UInt8(truncatingIfNeeded: event.delay)]
        }
        set(at: Self.macroAddress(slot) + 31, contexts)
    }
}
