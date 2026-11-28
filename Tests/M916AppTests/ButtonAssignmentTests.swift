import M916Core
import XCTest
@testable import M916App

final class ButtonAssignmentTests: XCTestCase {
    func testOnlyEditableLeftClickIsProtected() {
        var assignments = DashboardProfile().bindings
        XCTAssertTrue(DashboardAssignment.protectsLeftClick(at: 0, in: assignments))
        XCTAssertFalse(DashboardAssignment.protectsLeftClick(at: 1, in: assignments))

        assignments[5] = assignments[0]
        XCTAssertTrue(DashboardAssignment.protectsLeftClick(at: 0, in: assignments))
        assignments[1] = assignments[0]
        XCTAssertFalse(DashboardAssignment.protectsLeftClick(at: 0, in: assignments))
        XCTAssertFalse(DashboardAssignment.protectsLeftClick(at: 1, in: assignments))

        assignments[0] = .init(kind: 0, value: 0)
        XCTAssertTrue(DashboardAssignment.protectsLeftClick(at: 1, in: assignments))
        assignments[1] = .init(kind: 0, value: 0)
        XCTAssertFalse(DashboardAssignment.hasLeftClick(in: assignments))
    }

    func testRapidFireDefaultMatchesWindowsMappingBytes() throws {
        let image = M916Profile()
        let (original, _) = ProfileAdapter.dashboard(from: image, wired: false, library: [])
        var profile = original
        profile.bindings[3] = .rapidFire

        let written = try ProfileAdapter.draft(profile, comparedTo: original, macros: [],
                                               oldMacros: [], original: image)
        XCTAssertEqual(Array(written.bytes[0x6c..<0x70]), [4, 10, 3, 0x44])
    }
}
