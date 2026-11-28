import Foundation
import XCTest
@testable import M916Core

final class WindowsFilesTests: XCTestCase {
    func testWindowsProfileMatchesKnownWindowsAndFlashOffsets() throws {
        var file = Data(repeating: 0, count: 10_492)
        file.replaceSubrange(0..<9, with: "Compx Inc".utf8)
        file.replaceSubrange(32..<36, with: "3395".utf8)

        let payload = 64
        file[payload] = 32
        file[payload + 1] = 5
        file[payload + 2] = 2
        file.replaceSubrange((payload + 15)..<(payload + 21), with: [0x27, 0x27, 0, 255, 85, 125])
        file.replaceSubrange((payload + 63)..<(payload + 67), with: [2, 128, 3, 1])
        file.replaceSubrange((payload + 74)..<(payload + 77), with: [6, 0, 254])
        file[payload + 124] = 2
        file.replaceSubrange((payload + 128)..<(payload + 132), with: [0, 1, 4, 0])
        file.replaceSubrange((payload + 136)..<(payload + 140), with: [1, 1, 4, 0])
        file.replaceSubrange((payload + 956)..<(payload + 958), with: [1, 0x41])
        file[payload + 987] = 2
        file.replaceSubrange((payload + 988)..<(payload + 994), with: [0, 1, 4, 0, 0x34, 0x12])
        file.replaceSubrange((payload + 996)..<(payload + 1002), with: [1, 1, 4, 0, 0x65, 0x87])

        var baseline = Array(repeating: UInt8(0xff), count: M916Profile.size)
        baseline[0x54] = 0x34
        baseline[0x11a] = 0x56
        let image = try WindowsProfile.decode(file, onto: baseline)

        XCTAssertEqual(Array(image[0..<2]), [32, 0x35])
        XCTAssertEqual(Array(image[0x0c..<0x10]), [0x27, 0x27, 0, 7])
        XCTAssertEqual(Array(image[0x2c..<0x30]), [255, 85, 125, 0x84])
        XCTAssertEqual(Array(image[0x60..<0x64]), [6, 0, 254, 81])
        XCTAssertEqual(Array(image[0x100..<0x108]), [2, 0x81, 4, 0, 0x41, 4, 0, 0x89])
        XCTAssertEqual(Array(image[0x31f..<0x32b]), [2, 0x81, 4, 0, 0x12, 0x34, 0x41, 4, 0, 0x87, 0x65, 0x57])
        XCTAssertEqual(image[0x54], 0x34)
        XCTAssertEqual(image[0x11a], 0x56)
        XCTAssertEqual(try WindowsProfile.encode(image), file)
    }

    func testWindowsProfileRejectsTruncatedAndForeignFiles() throws {
        let file = try WindowsProfile.encode(M916Profile().bytes)
        XCTAssertThrowsError(try WindowsProfile.decode(file.dropLast())) {
            XCTAssertEqual($0 as? WindowsFileError, .profileSize(actual: 10_491))
        }
        var foreign = file
        foreign[32] = 0x30
        XCTAssertThrowsError(try WindowsProfile.decode(foreign)) {
            XCTAssertEqual($0 as? WindowsFileError, .profileSensor)
        }
    }

    func testWindowsMacroUsesTextFileByteOrderAndCycleValues() throws {
        let fixture = "Compx Inc \r\nMacro Name:Tap\r\nMacro Context Count:2\r\nMacro Cycle Times:254\r\n"
            + "01 00 A3 01 34 12 \r\n01 01 04 00 00 00 \r\n"
        let expected = M916Macro(name: "Tap", events: [
            M916Event(type: 1, state: 0, value: 0x01a3, delay: 0x1234),
            M916Event(type: 1, state: 1, value: 4)
        ], repeatCount: 254)
        XCTAssertEqual(try WindowsMacroFile.decode(Data(fixture.utf8)), expected)
        XCTAssertEqual(try WindowsMacroFile.encode(expected), Data(fixture.utf8))

        let utf16File = Data([0xff, 0xfe]) + (try XCTUnwrap(fixture.data(using: .utf16LittleEndian)))
        XCTAssertEqual(try WindowsMacroFile.decode(utf16File), expected)
    }

    func testWindowsMacroRejectsAnIncompleteAction() {
        let fixture = "Compx Inc \nMacro Name:Tap\nMacro Context Count:1\nMacro Cycle Times:1\n01 00 04\n"
        XCTAssertThrowsError(try WindowsMacroFile.decode(Data(fixture.utf8))) {
            XCTAssertEqual($0 as? WindowsFileError, .macroRecord("action 1"))
        }
    }

    func testWindowsMacroAcceptsCompactHexAndWritesStandardSpacing() throws {
        let header = "Compx Inc \r\nMacro Name:Tap\r\nMacro Context Count:2\r\nMacro Cycle Times:1\r\n"
        let compact = header + "0100A3013412\r\n01 010400 0000\r\n"
        let standard = header + "01 00 A3 01 34 12 \r\n01 01 04 00 00 00 \r\n"
        let imported = try WindowsMacroFile.decode(Data(compact.utf8))
        XCTAssertEqual(try WindowsMacroFile.encode(imported), Data(standard.utf8))
    }
}
