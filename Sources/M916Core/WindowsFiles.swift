import Foundation

public enum WindowsFileError: LocalizedError, Equatable {
    case profileSize(actual: Int)
    case profileSignature
    case profileSensor
    case invalidFlashSize(actual: Int)
    case profileRecord(String)
    case macroText
    case macroSignature
    case macroRecord(String)

    public var errorDescription: String? {
        switch self {
        case .profileSize(let actual):
            "The Windows profile is \(actual) bytes. An M916 profile must be 10,492 bytes."
        case .profileSignature:
            "The file does not have the Windows profile signature."
        case .profileSensor:
            "This profile belongs to a mouse with a different sensor."
        case .invalidFlashSize(let actual):
            "The mouse profile image has \(actual) bytes. It must have 6,912 bytes."
        case .profileRecord(let detail):
            "The Windows profile contains an invalid \(detail) record."
        case .macroText:
            "The Windows macro file is not valid Unicode text."
        case .macroSignature:
            "The file does not have the Windows macro signature."
        case .macroRecord(let detail):
            "The Windows macro file contains an invalid \(detail)."
        }
    }
}

/// Converts between the Windows marshaled FlashDataMap and the mouse's flash layout.
public enum WindowsProfile {
    public static let fileSize = 10_492
    public static let flashSize = M916Profile.size

    private static let headerSize = 64
    private static let company = Array("Compx Inc".utf8)
    private static let sensor = Array("3395".utf8)
    private static let mouseDefaults: [UInt8] = [1, 6, 2, 0, 0, 0, 8, 1, 6, 0, 0, 0, 0, 6, 0]
    private static let booleanFields: Set<Int> = [7, 9, 10, 11, 12]
    private static let dpiLightDefaults: [UInt8] = [2, 128, 3, 1]
    private static let stripLightDefaults: [UInt8] = [1, 255, 255, 255, 8, 9]

    /// Pass the current device image to preserve reserved bytes that the Windows file does not describe.
    public static func decode(_ data: Data, onto baseline: [UInt8]? = nil) throws -> [UInt8] {
        guard data.count == fileSize else { throw WindowsFileError.profileSize(actual: data.count) }
        let file = Array(data)
        guard file.prefix(company.count).elementsEqual(company) else { throw WindowsFileError.profileSignature }
        guard file[32..<(32 + sensor.count)].elementsEqual(sensor) else { throw WindowsFileError.profileSensor }
        let payload = Array(file.dropFirst(headerSize))
        var profile = try baseline.map(makeProfile) ?? M916Profile()

        for (index, address) in M916Profile.mouseConfigOffsets.enumerated() {
            profile.set(at: address, normalizedMouseValue(payload[index], at: index))
        }
        for stage in 0..<8 {
            let start = 15 + stage * 6
            profile.set(at: 0x0c + stage * 4, Array(payload[start..<(start + 3)]))
            profile.set(at: 0x2c + stage * 4, Array(payload[(start + 3)..<(start + 6)]))
        }
        for (field, address) in M916Profile.dpiLEDOffsets.enumerated() {
            profile.set(at: address, payload[63 + field])
        }
        profile.set(at: 0xa0, Array(payload[67..<73]))
        profile.set(at: 0xa7, payload[73])

        for slot in 0..<M916Profile.slots {
            let key = 74 + slot * 3
            profile.set(at: 0x60 + slot * 4, Array(payload[key..<(key + 3)]))

            let shortcut = 124 + slot * 52
            let shortcutAddress = M916Profile.shortcutAddress(slot)
            let shortcutCount = Int(payload[shortcut])
            guard shortcutCount == 0 || (2...6).contains(shortcutCount) else {
                throw WindowsFileError.profileRecord("shortcut \(slot + 1)")
            }
            if shortcutCount == 0 {
                if (2...6).contains(profile.bytes[shortcutAddress]) {
                    profile.clearShortcut(at: slot)
                }
            } else {
                var record = [UInt8(shortcutCount)]
                for index in 0..<shortcutCount {
                    let context = shortcut + 4 + index * 8
                    record += try packContext(payload, at: context, withDelay: false)
                }
                profile.set(at: shortcutAddress, record)
            }

            let macro = 956 + slot * 592
            let macroAddress = M916Profile.macroAddress(slot)
            let nameLength = Int(payload[macro])
            let eventCount = Int(payload[macro + 31])
            guard nameLength <= 30, eventCount <= 70 else {
                throw WindowsFileError.profileRecord("macro \(slot + 1)")
            }
            if nameLength == 0 && eventCount == 0 &&
                profile.bytes[macroAddress] == 0xff && profile.bytes[macroAddress + 31] == 0xff { continue }
            profile.setMacroName(Array(payload[(macro + 1)..<(macro + 1 + nameLength)]), at: slot)
            var record = [UInt8(eventCount)]
            for index in 0..<eventCount {
                record += try packContext(payload, at: macro + 32 + index * 8, withDelay: true)
            }
            profile.set(at: macroAddress + 31, record)
        }
        return profile.bytes
    }

    public static func encode(_ image: [UInt8]) throws -> Data {
        let profile = try makeProfile(image)
        var payload = Array(repeating: UInt8(0), count: fileSize - headerSize)

        for (index, address) in M916Profile.mouseConfigOffsets.enumerated() {
            var value = profile.byte(at: address, default: mouseDefaults[index])
            if index == 2 && value >= payload[1] { value = mouseDefaults[2] }
            payload[index] = normalizedMouseValue(value, at: index)
        }
        for stage in 0..<8 {
            let start = 15 + stage * 6
            let dpi = profile.record(at: 0x0c + stage * 4, count: 3) ?? [0xff, 0xff, 0]
            let rgb = profile.record(at: 0x2c + stage * 4, count: 3) ?? [0xff, 0xff, 0xff]
            payload.replaceSubrange(start..<(start + 3), with: dpi)
            payload.replaceSubrange((start + 3)..<(start + 6), with: rgb)
        }
        for (field, address) in M916Profile.dpiLEDOffsets.enumerated() {
            payload[63 + field] = profile.byte(at: address, default: dpiLightDefaults[field])
        }
        payload.replaceSubrange(67..<73, with: profile.record(at: 0xa0, count: 6) ?? stripLightDefaults)
        payload[73] = profile.byte(at: 0xa7, default: 1)

        for slot in 0..<M916Profile.slots {
            let key = 74 + slot * 3
            let keyWire = profile.record(at: 0x60 + slot * 4, count: 3) ?? [0, 0, 0]
            payload.replaceSubrange(key..<(key + 3), with: keyWire)

            let shortcut = 124 + slot * 52
            let shortcutAddress = M916Profile.shortcutAddress(slot)
            let shortcutCount = Int(image[shortcutAddress])
            if (2...6).contains(shortcutCount),
               profile.record(at: shortcutAddress, count: 1 + shortcutCount * 3) != nil {
                payload[shortcut] = UInt8(shortcutCount)
                for index in 0..<shortcutCount {
                    let packed = shortcutAddress + 1 + index * 3
                    let context = shortcut + 4 + index * 8
                    payload.replaceSubrange(context..<(context + 8), with: unpackContext(image, at: packed, withDelay: false))
                }
            }

            let macro = 956 + slot * 592
            let macroAddress = M916Profile.macroAddress(slot)
            let nameLength = Int(image[macroAddress])
            let eventCount = Int(image[macroAddress + 31])
            if (1...30).contains(nameLength) {
                payload[macro] = UInt8(nameLength)
                payload.replaceSubrange(
                    (macro + 1)..<(macro + 1 + nameLength),
                    with: image[(macroAddress + 1)..<(macroAddress + 1 + nameLength)]
                )
            }
            if (1...70).contains(eventCount),
               profile.record(at: macroAddress + 31, count: 1 + eventCount * 5) != nil {
                payload[macro + 31] = UInt8(eventCount)
                for index in 0..<eventCount {
                    let packed = macroAddress + 32 + index * 5
                    let context = macro + 32 + index * 8
                    payload.replaceSubrange(context..<(context + 8), with: unpackContext(image, at: packed, withDelay: true))
                }
            }
        }

        var header = Array(repeating: UInt8(0), count: headerSize)
        header.replaceSubrange(0..<company.count, with: company)
        header.replaceSubrange(32..<(32 + sensor.count), with: sensor)
        return Data(header + payload)
    }

    private static func makeProfile(_ image: [UInt8]) throws -> M916Profile {
        guard image.count == flashSize else { throw WindowsFileError.invalidFlashSize(actual: image.count) }
        return try M916Profile(bytes: image)
    }

    private static func normalizedMouseValue(_ value: UInt8, at index: Int) -> UInt8 {
        if index == 0 && !M916Profile.rates.values.contains(value) { return mouseDefaults[0] }
        if booleanFields.contains(index) { return value == 0 ? 0 : 1 }
        return value
    }

    private static func packContext(_ payload: [UInt8], at offset: Int, withDelay: Bool) throws -> [UInt8] {
        let state = payload[offset]
        let type = payload[offset + 1]
        guard state <= 2, type <= 0x0f else { throw WindowsFileError.profileRecord("key event") }
        let value = UInt16(payload[offset + 2]) | (UInt16(payload[offset + 3]) << 8)
        var bytes = M916Event(type: type, state: state, value: value).flashBytes
        if withDelay {
            guard payload[offset + 6] == 0 && payload[offset + 7] == 0 else {
                throw WindowsFileError.profileRecord("key event delay")
            }
            bytes += [payload[offset + 5], payload[offset + 4]]
        }
        return bytes
    }

    private static func unpackContext(_ image: [UInt8], at offset: Int, withDelay: Bool) -> [UInt8] {
        let event = M916Event(flash: image[offset..<(offset + 3)])
        return [
            event.state, event.type, image[offset + 1], image[offset + 2],
            withDelay ? image[offset + 4] : 0, withDelay ? image[offset + 3] : 0, 0, 0
        ]
    }
}

/// Reads and writes the single-macro text format exposed by the Windows app.
public enum WindowsMacroFile {
    private static let signature = "Compx Inc "
    private static let motionSignature = "Compx Inc Move-XY"
    private static let namePrefix = "Macro Name:"
    private static let countPrefix = "Macro Context Count:"
    private static let cyclesPrefix = "Macro Cycle Times:"

    public static func decode(_ data: Data) throws -> M916Macro {
        let text: String?
        if data.starts(with: [0xff, 0xfe]) {
            text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else if data.starts(with: [0xfe, 0xff]) {
            text = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else if data.starts(with: [0xef, 0xbb, 0xbf]) {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else {
            text = String(data: data, encoding: .utf8)
        }
        guard let text else { throw WindowsFileError.macroText }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        guard let header = lines.first, header == signature || header == motionSignature else {
            throw WindowsFileError.macroSignature
        }
        guard lines.count >= 4,
              let name = readValue(lines[1], prefix: namePrefix),
              let countText = readValue(lines[2], prefix: countPrefix),
              let cycleText = readValue(lines[3], prefix: cyclesPrefix),
              let count = Int(countText), (0...70).contains(count),
              let repeatCount = UInt8(cycleText), validRepeatCount(repeatCount),
              lines.count == 4 + count else {
            throw WindowsFileError.macroRecord("header or action count")
        }
        try validateName(name)
        let events = try lines.dropFirst(4).enumerated().map { index, row in
            let hex = Array(row.split(whereSeparator: \.isWhitespace).joined().utf8)
            guard hex.count == 12 else { throw WindowsFileError.macroRecord("action \(index + 1)") }
            let bytes = stride(from: 0, to: hex.count, by: 2).compactMap { offset in
                UInt8(String(decoding: hex[offset..<(offset + 2)], as: UTF8.self), radix: 16)
            }
            guard bytes.count == 6, bytes[0] <= 0x0f, bytes[1] <= 2 else {
                throw WindowsFileError.macroRecord("action \(index + 1)")
            }
            return M916Event(
                type: bytes[0], state: bytes[1],
                value: UInt16(bytes[2]) | (UInt16(bytes[3]) << 8),
                delay: UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
            )
        }
        guard header == motionSignature || !events.contains(where: { $0.type == 5 }) else {
            throw WindowsFileError.macroSignature
        }
        return M916Macro(name: name, events: events, repeatCount: repeatCount)
    }

    public static func encode(_ macro: M916Macro) throws -> Data {
        try validateName(macro.name)
        guard macro.events.count <= 70, validRepeatCount(macro.repeatCount) else {
            throw WindowsFileError.macroRecord("action count or repeat mode")
        }
        let header = macro.events.contains { $0.type == 5 } ? motionSignature : signature
        var lines = [
            header, namePrefix + macro.name, countPrefix + String(macro.events.count),
            cyclesPrefix + String(macro.repeatCount)
        ]
        for (index, event) in macro.events.enumerated() {
            guard event.type <= 0x0f, event.state <= 2 else {
                throw WindowsFileError.macroRecord("action \(index + 1)")
            }
            let bytes = [
                event.type, event.state, UInt8(truncatingIfNeeded: event.value), UInt8(event.value >> 8),
                UInt8(truncatingIfNeeded: event.delay), UInt8(event.delay >> 8)
            ]
            lines.append(bytes.map { String(format: "%02X", Int($0)) }.joined(separator: " ") + " ")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func readValue(_ line: String, prefix: String) -> String? {
        line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
    }

    package static func validateName(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 30,
              name.rangeOfCharacter(from: .newlines) == nil, !name.utf8.contains(0) else {
            throw WindowsFileError.macroRecord("name")
        }
    }

    private static func validRepeatCount(_ value: UInt8) -> Bool {
        (1...250).contains(value) || value >= 253
    }
}
