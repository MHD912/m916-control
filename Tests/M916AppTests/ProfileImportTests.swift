import M916Core
import XCTest
@testable import M916App

final class ProfileImportTests: XCTestCase {
    func testHighPollingRateIsClampedToConnectionLimit() throws {
        var windowsImage = M916Profile()
        windowsImage.set(at: 0, UInt8(32))
        windowsImage.set(at: 2, UInt8(5))
        let windowsFile = try WindowsProfile.encode(windowsImage.bytes)
        var baseline = M916Profile()
        baseline.replace(at: 0x54, with: [0x73])

        for (allowed, expectedCode): ([Int], UInt8) in [
            ([125, 250, 500, 1000], 1),
            ([125, 250, 500, 1000, 2000], 16),
            ([125, 250, 500, 1000, 2000, 4000], 32),
        ] {
            let imported = try ProfileAdapter.importProfile(windowsFile, onto: baseline, pollingRates: allowed)
            XCTAssertEqual(imported.record(at: 0, count: 1), [expectedCode])
            XCTAssertEqual(imported.record(at: 2, count: 1), [5])
            XCTAssertEqual(imported.bytes[0x54], 0x73)
        }
    }

    func testSupportedLowerPollingRateIsPreserved() throws {
        var image = M916Profile()
        image.set(at: 0, UInt8(8))
        image.set(at: 2, UInt8(5))
        let file = try WindowsProfile.encode(image.bytes)
        let imported = try ProfileAdapter.importProfile(file, onto: nil, pollingRates: [125, 250, 500, 1000])
        XCTAssertEqual(imported.record(at: 0, count: 1), [8])
    }

    func testProfileForMoreThanFiveStagesIsRejected() throws {
        var image = M916Profile()
        image.set(at: 2, UInt8(6))
        let file = try WindowsProfile.encode(image.bytes)
        XCTAssertThrowsError(try ProfileAdapter.importProfile(file, onto: nil, pollingRates: [125, 250, 500, 1000])) {
            XCTAssertEqual($0 as? WindowsFileError, .profileRecord("DPI stage count"))
        }
    }
}
