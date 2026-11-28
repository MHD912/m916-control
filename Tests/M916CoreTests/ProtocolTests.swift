import XCTest
@testable import M916Core

final class ProtocolTests: XCTestCase {
    func testReportFramingMatchesDriverCommands() {
        XCTAssertEqual(M916Report(command: 0x04).bytes,
                       [0x08, 0x04] + Array(repeating: 0, count: 14) + [0x49])
        XCTAssertEqual(M916Report(command: 0x08, address: 0x03a0, payload: [0, 0, 0]).bytes,
                       [0x08, 0x08, 0, 3, 0xa0, 3] + Array(repeating: 0, count: 10) + [0x9f])
        XCTAssertEqual(M916Report(command: 0x02, payload: [1]).bytes,
                       [0x08, 0x02, 0, 0, 0, 1, 1] + Array(repeating: 0, count: 9) + [0x49])
        XCTAssertEqual(M916Report(command: 0x09).bytes.last, 0x44)
        XCTAssertEqual(M916Report.receiverPairing(cid: 23),
                       [0x08, 0x05, 0, 0, 0, 2, 0, 0, 23] + Array(repeating: 0, count: 7) + [0x2f])
        XCTAssertEqual(M916Report(command: 0x17).bytes,
                       [0x08, 0x17] + Array(repeating: 0, count: 14) + [0x36])
        for mode: UInt8 in [0, 1] {
            XCTAssertEqual(M916Report(command: 0x16, payload: [mode] + Array(repeating: 0, count: 9)).bytes,
                           [0x08, 0x16, 0, 0, 0, 10, mode] + Array(repeating: 0, count: 9) + [0x2d - mode])
        }
    }

    func testReportRejectsCorruptionAndOversizedLength() {
        let expected = M916Report(command: 0x08, address: 0x12ab, payload: [1, 4, 9, 16])
        XCTAssertEqual(M916Report(bytes: expected.bytes), expected)
        var corrupt = expected.bytes
        corrupt[7] ^= 1
        XCTAssertNil(M916Report(bytes: corrupt))
        corrupt[5] = 11
        corrupt[16] = M916Profile.checksum(corrupt.prefix(16))
        XCTAssertNil(M916Report(bytes: corrupt))
        XCTAssertNil(M916Report(bytes: Array(corrupt.dropLast())))
    }

    func testAllPAW3395SensitivityCodesRoundTrip() throws {
        for dpi in stride(from: 50, through: 26_000, by: 50) {
            XCTAssertEqual(M916Profile.dpi(from: try M916Profile.dpiBytes(dpi)), dpi)
        }
        XCTAssertThrowsError(try M916Profile.dpiBytes(999))
    }

    func testPAW3395SensitivityMatchesWindowsAtRegisterBoundaries() throws {
        let windowsValues: [(Int, [UInt8])] = [
            (50, [0, 0, 0]),
            (12_800, [0xff, 0xff, 0]),
            (12_850, [0, 0, 0x44]),
            (25_600, [0xff, 0xff, 0x44]),
            (25_650, [0, 0, 0x88]),
            (26_000, [7, 7, 0x88])
        ]
        for (dpi, registers) in windowsValues {
            XCTAssertEqual(try M916Profile.dpiBytes(dpi), registers)
            XCTAssertEqual(M916Profile.dpi(from: registers), dpi)
        }
    }

    func testMacroRecordAndChecksumPreserveEndianness() throws {
        let press = M916Event(type: 1, state: 0, value: 0x04, delay: 0x1234)
        let release = M916Event(type: 1, state: 1, value: 0x04, delay: 0x0080)
        let macro = M916Macro(name: "A", events: [press, release])
        var image = M916Profile()
        try image.setMacro(macro, at: 15)
        let start = M916Profile.macroAddress(15)
        let contexts: [UInt8] = [2, 0x81, 4, 0, 0x12, 0x34, 0x41, 4, 0, 0, 0x80]
        XCTAssertEqual(Array(image.bytes[start..<(start + 31)]), [1, 0x41] + Array(repeating: 0xff, count: 29))
        XCTAssertEqual(Array(image.bytes[(start + 31)..<(start + 42)]), contexts)
        XCTAssertEqual(image.bytes[start + 42], M916Profile.checksum(contexts))
        XCTAssertEqual(image.macro(at: 15), macro)
        let lastByte = image.bytes[start + 42]
        image.clearMacro(at: 15)
        XCTAssertNil(image.macro(at: 15))
        XCTAssertEqual(Array(image.bytes[start..<(start + 33)]),
                       [0] + Array(repeating: 0xff, count: 30) + [0, 0x55])
        XCTAssertEqual(image.bytes[start + 42], lastByte)
    }

    func testClearWritesWindowsShortcutAndMacroHeaders() throws {
        var original = M916Profile()
        let events = [
            M916Event(type: 1, state: 0, value: 13),
            M916Event(type: 1, state: 1, value: 13)
        ]
        let slot = 3
        let shortcut = M916Profile.shortcutAddress(slot)
        let macro = M916Profile.macroAddress(slot)
        try original.setShortcut(events, at: slot)
        try original.setMacro(M916Macro(name: "A", events: events), at: slot)
        var draft = original
        draft.clearShortcut(at: slot)
        draft.clearMacro(at: slot)

        XCTAssertEqual(M916WritePlan.changes(from: original, to: draft), [
            M916Write(address: shortcut, bytes: [0, 0xff]),
            M916Write(address: macro, bytes: [0] + Array(repeating: 0xff, count: 9)),
            M916Write(address: macro + 30, bytes: [0xff, 0, 0x55])
        ])
        XCTAssertEqual(draft.bytes[shortcut + 2], original.bytes[shortcut + 2])
        XCTAssertEqual(draft.bytes[macro + 33], original.bytes[macro + 33])
    }

    func testWritePlanWritesCompleteSettingsAndLeavesReservedBytesAlone() {
        var old = M916Profile()
        old.set(at: 0xa9, UInt8(8))
        old.set(at: 0x0c, [9, 9, 0])
        var draft = old
        draft.set(at: 0xa9, UInt8(9))
        // This changes the DPI bytes while leaving the checksum unchanged.
        draft.set(at: 0x0c, [10, 8, 0])
        draft.replace(at: 0x5a, with: [0])
        XCTAssertEqual(M916WritePlan.changes(from: old, to: draft), [
            M916Write(address: 0xa9, bytes: [9, 0x4c]),
            M916Write(address: 0x0c, bytes: [10, 8, 0, 0x43])
        ])
    }
}
