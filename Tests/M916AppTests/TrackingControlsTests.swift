import M916Core
import SwiftUI
import XCTest
@testable import M916App

final class TrackingControlsTests: XCTestCase {
    func testHighPollingForcesCordedDisplayAndPreservesProfilePowerMode() throws {
        var image = M916Profile()
        image.set(at: 0, UInt8(1))
        image.set(at: 0xb9, UInt8(1))
        let (original, _) = ProfileAdapter.dashboard(from: image, wired: false, library: [])
        XCTAssertFalse(original.usesCordedSensorMode)

        for rate in [2000, 4000] {
            var highPolling = original
            highPolling.pollingRate = rate
            XCTAssertTrue(highPolling.usesCordedSensorMode)
            XCTAssertEqual(highPolling.displayedPollingRate, rate)

            let draft = try ProfileAdapter.draft(highPolling, comparedTo: original, macros: [], oldMacros: [], original: image)
            XCTAssertEqual(draft.record(at: 0xb9, count: 1), [1])

            let (wired, _) = ProfileAdapter.dashboard(from: draft, wired: true, library: [])
            XCTAssertTrue(wired.usesCordedSensorMode)
            XCTAssertEqual(wired.displayedPollingRate, 1000)
            XCTAssertEqual(wired.pollingRate, rate)

            highPolling.pollingRate = 1000
            XCTAssertFalse(highPolling.usesCordedSensorMode)
            XCTAssertEqual(highPolling.powerMode, 1)
        }
    }

    func testDPIIndicatorExposesOnlyItsActiveEffectControl() {
        var profile = DashboardProfile()
        for (effect, brightness, speed) in [(0, false, false), (1, true, false), (2, false, true)] {
            profile.dpiEffect = effect
            XCTAssertEqual(profile.adjustsDPIBrightness, brightness)
            XCTAssertEqual(profile.adjustsDPISpeed, speed)
        }
    }

    @MainActor
    func testDPIIndicatorSelectionCommitsEffectAndDirtyFlagTogether() throws {
        var image = M916Profile()
        image.set(at: 0x4c, UInt8(2))
        image.set(at: 0x52, UInt8(0))
        let (original, _) = ProfileAdapter.dashboard(from: image, wired: false, library: [])
        var state = DashboardState()
        state.profile = original
        let snapshot = state

        for effect in [1, 2] {
            var edits: [DashboardState] = []
            let dashboard = M916Dashboard(state: Binding(get: { snapshot }, set: { edits.append($0) }), perform: { _ in })
            dashboard.profile.dpiEffect.wrappedValue = effect

            XCTAssertEqual(edits.count, 1)
            let edited = try XCTUnwrap(edits.last)
            XCTAssertTrue(edited.dirty)
            XCTAssertEqual(edited.profile.dpiEffect, effect)
            let draft = try ProfileAdapter.draft(edited.profile, comparedTo: original, macros: [], oldMacros: [], original: image)
            XCTAssertEqual(draft.record(at: 0x4c, count: 1), [UInt8(effect)])
            XCTAssertEqual(draft.record(at: 0x52, count: 1), [1])
        }
    }

    func testPeakPerformancePreservesTheSeparateLightingTimer() throws {
        var image = M916Profile()
        image.set(at: 0xad, UInt8(30))
        image.set(at: 0xb5, UInt8(0))
        image.set(at: 0xb7, UInt8(6))
        image.set(at: 0xb9, UInt8(1))
        let (original, _) = ProfileAdapter.dashboard(from: image, wired: false, library: [])

        for duration in [3, 6, 12, 30, 60, 90] {
            var enabled = original
            enabled.peakPerformanceEnabled = true
            enabled.peakPerformance = duration
            let draft = try ProfileAdapter.draft(enabled, comparedTo: original, macros: [], oldMacros: [], original: image)
            var expected = image
            expected.set(at: 0xb5, UInt8(1))
            expected.set(at: 0xb7, UInt8(duration))
            XCTAssertEqual(draft, expected)

            let imported = try WindowsProfile.decode(WindowsProfile.encode(draft.bytes), onto: image.bytes)
            for address in [0xad, 0xb5, 0xb7, 0xb9] {
                XCTAssertEqual(imported[address..<(address + 2)], expected.bytes[address..<(address + 2)])
            }
            let (readback, _) = ProfileAdapter.dashboard(from: draft, wired: false, library: [])
            XCTAssertTrue(readback.peakPerformanceEnabled)
            XCTAssertEqual(readback.peakPerformance, duration)

            var disabled = readback
            disabled.peakPerformanceEnabled = false
            let after = try ProfileAdapter.draft(disabled, comparedTo: readback, macros: [], oldMacros: [], original: draft)
            expected.set(at: 0xb5, UInt8(0))
            XCTAssertEqual(after, expected)
        }
    }
}
