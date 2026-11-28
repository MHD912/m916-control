import Foundation
import XCTest
@testable import M916Core

@MainActor
final class SettingsTransactionTests: XCTestCase {
    func testApplyingAndRestoringDebounceLeavesOtherBytesIntact() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)
        var draft = original
        draft.set(at: 0xa9, UInt8(9))

        try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
        let applied = await wire.snapshot()
        XCTAssertEqual(applied.image, draft)
        try await mouse.apply(original, comparedTo: draft, activeProfile: 0)
        let result = await wire.snapshot()
        XCTAssertEqual(result.image, original)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0xa9])
    }

    func testApplySavesBothRecordsAndKeepsUnrelatedBytes() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)

        try await mouse.apply(draft, comparedTo: original, activeProfile: 0)

        let result = await wire.snapshot()
        XCTAssertEqual(result.image, draft)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c])
    }

    func testFailedReceiverWriteRestoresCompleteMultiPacketMacroSlot() async throws {
        let (original, _) = profiles()
        var draft = original
        try draft.setMacro(M916Macro(name: "Verification", events: [
            M916Event(type: 0, state: 2, value: 0, delay: 10),
            M916Event(type: 0, state: 2, value: 0, delay: 10)
        ]), at: 4)
        draft.set(at: 0x70, [6, 4, 1])
        let wire = SimulatedMouse(original, failsRangeReadAfterWrite: true)
        let mouse = try await connect(wire)

        do {
            _ = try await mouse.apply(draft, comparedTo: original, activeProfile: 0,
                                      receiverChanges: .init(range: (false, true)))
            XCTFail("The receiver did not confirm the range setting.")
        } catch HIDTransportError.timedOut {}

        let result = await wire.snapshot()
        let count = M916WritePlan.changes(from: original, to: draft).count
        XCTAssertEqual(result.image, original)
        XCTAssertGreaterThan(count, 3)
        XCTAssertEqual(result.writes.count, 2 * count)
        XCTAssertEqual(result.writes[count - 1].address, 0x70)
        XCTAssertEqual(result.writes[count].address, 0x70)
    }

    func testFailedSecondWriteRestoresSuccessfulFirstWrite() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, refuseAddress: 0x0c)
        let mouse = try await connect(wire)

        do {
            try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
            XCTFail("The simulated device discards one record.")
        } catch {
            XCTAssertEqual(error as? M916Error, .verifyFailed(0x0c))
        }

        let result = await wire.snapshot()
        XCTAssertEqual(result.image, original)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c, 0x0c, 0x0c, 0xa9])
    }

    func testRollbackRetriesWhenFirstProfileReadTimesOut() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, rollbackLink: .firstReadTimeout)
        let mouse = try await connect(wire)

        try await expectVerificationFailure(mouse, draft: draft, original: original)

        let result = await wire.snapshot()
        XCTAssertEqual(result.image, original)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c, 0x0c, 0xa9])
    }

    func testRollbackResumesOnTheSameReceiverAfterTransportLoss() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, rollbackLink: .reconnect)
        let mouse = try await connect(wire)

        try await expectVerificationFailure(mouse, draft: draft, original: original)

        let result = await wire.snapshot()
        let connections = await wire.connectionCount
        XCTAssertEqual(connections, 2)
        XCTAssertEqual(result.image, original)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c, 0x0c, 0xa9])
    }

    func testRollbackSkipsReplacementReceiverAndChangedProfile() async throws {
        let (original, draft) = profiles()
        for (link, expectedConnections) in [(RollbackLink.replacement, 1), (.changedProfile, 2)] {
            let wire = SimulatedMouse(original, rollbackLink: link)
            let mouse = try await connect(wire)
            do {
                try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
                XCTFail("Rollback should preserve the different receiver or profile.")
            } catch {
                XCTAssertEqual(error as? M916Error, .rollbackIncomplete)
            }

            let connections = await wire.connectionCount
            let first = await wire.snapshot(profile: 0)
            let second = await wire.snapshot(profile: 1)
            XCTAssertEqual(connections, expectedConnections)
            XCTAssertEqual(first.image, draft)
            XCTAssertEqual(second.image, original)
            XCTAssertEqual(first.writes.map(\.address), [0xa9, 0x0c])
        }
    }

    func testRollbackAfterReconnectPreservesASettingChangedByAnotherController() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, rollbackLink: .changedSetting)
        let mouse = try await connect(wire)
        do {
            try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
            XCTFail("Rollback should report the conflicting setting.")
        } catch {
            XCTAssertEqual(error as? M916Error, .rollbackIncomplete)
        }

        let result = await wire.snapshot()
        var expected = original
        expected.set(at: 0xa9, UInt8(11))
        XCTAssertEqual(result.image, expected)
        XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c, 0x0c])
    }

    private func expectVerificationFailure(_ mouse: M916Mouse, draft: M916Profile, original: M916Profile) async throws {
        do {
            try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
            XCTFail("The simulator rejected the final readback.")
        } catch HIDTransportError.invalidReport {}
    }

    func testExternallyChangedSettingStopsApplyBeforeAnyWrite() async throws {
        let (original, draft) = profiles()
        var active = original
        active.set(at: 0x0c, [12, 12, 0])
        let wire = SimulatedMouse(active)
        let mouse = try await connect(wire)

        do {
            try await mouse.apply(draft, comparedTo: original, activeProfile: 0)
            XCTFail("The DPI record changed after the backup.")
        } catch {
            XCTAssertEqual(error as? M916Error, .verifyFailed(0x0c))
        }

        let result = await wire.snapshot()
        XCTAssertEqual(result.image, active)
        XCTAssertTrue(result.writes.isEmpty)
    }

    func testCombinedApplyReversesAllWritesWhenReceiverReadbackFails() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, failsRangeReadAfterWrite: true)
        let mouse = try await connect(wire)
        let before = try await mouse.status()
        let initialIndicator = try XCTUnwrap(before.receiverLight)
        let changes = M916ReceiverChanges(indicator: (initialIndicator, 1), range: (false, true))

        do {
            _ = try await mouse.apply(draft, comparedTo: original, activeProfile: 0, receiverChanges: changes)
            XCTFail("The receiver did not acknowledge the new range setting.")
        } catch HIDTransportError.timedOut {
            let after = try await mouse.status()
            XCTAssertEqual(after.receiverLight, initialIndicator)
            XCTAssertEqual(after.longRange, false)
            let result = await wire.snapshot()
            XCTAssertEqual(result.image, original)
            XCTAssertEqual(result.writes.map(\.address), [0xa9, 0x0c, 0x0c, 0xa9])
        }
    }

    func testStaleReceiverModeStopsCombinedApplyBeforeAnyWrites() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)
        let status = try await mouse.status()
        var staleIndicator = try XCTUnwrap(status.receiverLight)
        staleIndicator[0] = 3

        do {
            _ = try await mouse.apply(draft, comparedTo: original, activeProfile: 0,
                                      receiverChanges: .init(indicator: (staleIndicator, 1)))
            XCTFail("The saved receiver mode is stale.")
        } catch M916Error.receiverSettingsChanged {
            let result = await wire.snapshot()
            let indicatorWrites = await wire.indicatorWrites()
            XCTAssertTrue(result.writes.isEmpty)
            XCTAssertTrue(indicatorWrites.isEmpty)
        }
    }

    func testCombinedApplyReturnsEffectiveIndicatorAndCommitsAllSettings() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)
        let before = try await mouse.status()
        let initialIndicator = try XCTUnwrap(before.receiverLight)
        let changes = M916ReceiverChanges(indicator: (initialIndicator, 3), range: (false, true))

        let effective = try await mouse.apply(draft, comparedTo: original, activeProfile: 0, receiverChanges: changes)
        let after = try await mouse.status()
        let result = await wire.snapshot()
        XCTAssertEqual(effective, [3] + Array(initialIndicator.dropFirst()))
        XCTAssertEqual(after.receiverLight, effective)
        XCTAssertEqual(after.longRange, true)
        XCTAssertEqual(result.image, draft)
    }

    func testReceiverVersionAndRadioStatusAreIndependent() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)

        let status = try await mouse.status()
        XCTAssertEqual(status.receiverFirmware, "2.15")
        XCTAssertEqual(status.receiverControllerFirmware, "3.24")
        XCTAssertEqual(status.mouseFirmware, "1.06")
        XCTAssertEqual(status.online, true)

        await wire.setOnline(false)
        let sleeping = try await mouse.liveState()
        XCTAssertEqual(sleeping.online, false)
        XCTAssertNil(sleeping.performanceRecords)
        XCTAssertNil(sleeping.battery)

        await wire.setOnline(true)
        let awake = try await mouse.liveState()
        XCTAssertEqual(awake.online, true)
        XCTAssertEqual(awake.battery?.percentage, 75)
        XCTAssertEqual(awake.performanceRecords, Array(original.bytes.prefix(6)))
    }

    func testDriverStatusSendsInactiveAndActiveWithoutWritingProfile() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)

        try await mouse.setDriverActive(false)
        try await mouse.setDriverActive(true)

        let statuses = await wire.driverStatusWrites()
        let result = await wire.snapshot()
        XCTAssertEqual(statuses, [1, 0, 1])
        XCTAssertEqual(result.image, original)
        XCTAssertTrue(result.writes.isEmpty)
    }

    func testReceiverModeAndRangeUseReadback() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)
        let before = try await mouse.status()
        let originalLight = try XCTUnwrap(before.receiverLight)
        var light = originalLight
        light[0] = 3

        let resultLight = try await mouse.apply(original, comparedTo: original, activeProfile: 0,
                                                receiverChanges: .init(indicator: (originalLight, 3), range: (false, true)))

        let after = try await mouse.status()
        XCTAssertEqual(after.receiverLight, light)
        XCTAssertEqual(resultLight, light)
        XCTAssertEqual(after.longRange, true)
        let result = await wire.snapshot()
        XCTAssertEqual(result.image, original)
        XCTAssertTrue(result.writes.isEmpty)
    }

    func testReceiverModeUsesWindowsPayloadAndReturnsActualPalette() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original)
        let mouse = try await connect(wire)
        let before = try await mouse.status()
        var existing = try XCTUnwrap(before.receiverLight)
        let palette = Array(existing.dropFirst())

        for mode: UInt8 in [1, 2, 3] {
            let result = try await mouse.apply(original, comparedTo: original, activeProfile: 0,
                                               receiverChanges: .init(indicator: (existing, mode)))
            XCTAssertEqual(result, [mode] + palette)
            existing = try XCTUnwrap(result)
            let requests = await wire.indicatorWrites()
            XCTAssertEqual(requests.last, [0x08, 0x14, 0, 0, 0, 10, mode]
                           + Array(repeating: 0, count: 9) + [0x2f - mode])
        }
    }

    func testProfileSwitchAndFactoryRestoreReadSelectedSettings() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(draft, factoryImage: original)
        let mouse = try await connect(wire)

        let switched = try await mouse.selectProfile(2)
        let status = try await mouse.status()
        XCTAssertEqual(status.currentProfile, 2)
        XCTAssertEqual(switched.record(at: 0xa9, count: 1), [9])

        let restored = try await mouse.resetSettings()
        XCTAssertEqual(restored.record(at: 0xa9, count: 1), [8])
        let resetStatus = try await mouse.status()
        XCTAssertEqual(resetStatus.longRange, true)
        XCTAssertEqual(resetStatus.receiverLight, status.receiverLight)
    }

    func testWiredResetSkipsWirelessDefaults() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(draft, factoryImage: original, productID: 0xf54d)
        let mouse = try await connect(wire)

        let restored = try await mouse.resetSettings(activeProfile: 0)
        XCTAssertEqual(restored.record(at: 0xa9, count: 1), [8])
        let resetStatus = try await mouse.status()
        XCTAssertNil(resetStatus.longRange)
    }

    func testUnconfirmedResetDoesNotWriteReceiverDefaults() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(draft, factoryImage: original, acknowledgesReset: false)
        let mouse = try await connect(wire)
        do {
            _ = try await mouse.resetSettings(activeProfile: 0)
            XCTFail("The driver reported an unacknowledged reset.")
        } catch HIDTransportError.timedOut {
            let status = try await mouse.status()
            XCTAssertEqual(status.longRange, false)
        }
    }

    func testStandardReceiverReportsAndResetsLongRangeWithout4KLighting() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(draft, factoryImage: original, productID: 0xf54c)
        let mouse = try await connect(wire)
        let before = try await mouse.status()
        XCTAssertEqual(before.longRange, false)
        XCTAssertNil(before.receiverLight)

        _ = try await mouse.resetSettings(activeProfile: 0)
        let restored = try await mouse.status()
        XCTAssertEqual(restored.longRange, true)
        XCTAssertNil(restored.receiverLight)
        _ = try await mouse.apply(original, comparedTo: original, activeProfile: 0,
                                  receiverChanges: .init(range: (true, false)))
        let changed = try await mouse.status()
        XCTAssertEqual(changed.longRange, false)
    }

    func testStandardReceiverKeepsFirmwareVisibleWithMouseOffline() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, productID: 0xf54c)
        let mouse = try await connect(wire)
        await wire.setOnline(false)

        let status = try await mouse.status()
        let commands = await wire.reportCommands()

        XCTAssertEqual(status.receiverFirmware, "2.15")
        XCTAssertEqual(status.online, false)
        XCTAssertNil(status.battery)
        XCTAssertNil(status.currentProfile)
        XCTAssertNil(status.mouseFirmware)
        XCTAssertEqual(commands, [0x02, 0x02, 0x03])
    }

    func testStandardReceiverPairsAndRestoresSettingsWithout4KReports() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, productID: 0xf54c, pairingStates: [1, 2])
        let mouse = try await connect(wire)
        let devices = await mouse.devices()
        let receiver = try XCTUnwrap(devices.first)
        XCTAssertEqual(receiver.pollingRates, [125, 250, 500, 1000])

        try await mouse.pair()
        let status = try await mouse.status()
        let profile = try await mouse.backupFlash(activeProfile: 0)
        _ = try await mouse.apply(draft, comparedTo: profile, activeProfile: 0,
                                  receiverChanges: .init(range: (false, true)))
        let enabled = try await mouse.status()
        _ = try await mouse.apply(profile, comparedTo: draft, activeProfile: 0,
                                  receiverChanges: .init(range: (true, false)))
        let restored = try await mouse.status()
        let snapshot = await wire.snapshot()
        let commands = await wire.reportCommands()

        XCTAssertEqual(status.online, true)
        XCTAssertEqual(status.currentProfile, 0)
        XCTAssertEqual(status.mouseFirmware, "1.06")
        XCTAssertNil(status.receiverLight)
        XCTAssertNil(status.receiverControllerFirmware)
        XCTAssertEqual(profile, original)
        XCTAssertEqual(snapshot.writes.map(\.address), [0xa9, 0x0c, 0xa9, 0x0c])
        XCTAssertEqual(snapshot.image, original)
        XCTAssertEqual(enabled.longRange, true)
        XCTAssertEqual(restored.longRange, status.longRange)
        XCTAssertEqual(restored.currentProfile, status.currentProfile)
        XCTAssertEqual(restored.receiverFirmware, status.receiverFirmware)
        XCTAssertEqual(commands.filter { $0 == 0x05 || $0 == 0x06 }, [0x05, 0x06, 0x06])
        XCTAssertEqual(commands.filter { $0 == 0x16 }, [0x16, 0x16])
        XCTAssertTrue(Set(commands).isDisjoint(with: [0x14, 0x15, 0xb3]))
    }

    func testDifferentPairedMouseCannotReadOrChangeM916Settings() async throws {
        let (original, draft) = profiles()
        let wire = SimulatedMouse(original, mouseIdentity: [0x17, 0x07, 1, 0])
        let mouse = try await connect(wire)

        let operations: [() async throws -> Void] = [
            { _ = try await mouse.status() },
            { _ = try await mouse.liveState() },
            { _ = try await mouse.readProfile() },
            { _ = try await mouse.backupFlash(activeProfile: 0) },
            { _ = try await mouse.backupProfiles(activeProfile: 0) },
            { try await mouse.apply(draft, comparedTo: original, activeProfile: 0) },
            { _ = try await mouse.selectProfile(1) },
            { _ = try await mouse.resetSettings(activeProfile: 0) }
        ]
        for operation in operations {
            do {
                try await operation()
                XCTFail("A different mouse passed the model check.")
            } catch {
                XCTAssertEqual(error as? M916Error, .unsupportedMouse)
            }
        }
        let commands = await wire.reportCommands()
        XCTAssertEqual(commands.filter { $0 == 0x01 }.count, operations.count)
        XCTAssertTrue(Set(commands).isSubset(of: [0x01, 0x02, 0x03]))

        try await mouse.pair()
        let snapshot = await wire.snapshot()
        XCTAssertEqual(snapshot.image, original)
        XCTAssertTrue(snapshot.writes.isEmpty)
    }

    func testEmptyIdentityRetriesWithoutReadingSettings() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, mouseIdentity: [0, 0, 0, 0])
        let mouse = try await connect(wire)

        let live = try await mouse.liveState()
        let commands = await wire.reportCommands()

        XCTAssertNil(live.online)
        XCTAssertEqual(commands, [0x02, 0x02, 0x03, 0x01, 0x02, 0x01])
    }

    func testFactoryBackupReadsEveryProfileAndRestoresSelection() async throws {
        let (original, second) = profiles()
        var third = original
        third.set(at: 0xa9, UInt8(10))
        var fourth = original
        fourth.set(at: 0xa9, UInt8(11))
        let images = [0: original, 1: second, 2: third, 3: fourth]
        let wire = SimulatedMouse(original, profileImages: images)
        let mouse = try await connect(wire)
        _ = try await mouse.selectProfile(2)

        let backups = try await mouse.backupProfiles(activeProfile: 2)
        let status = try await mouse.status()
        XCTAssertEqual(backups, images)
        XCTAssertEqual(status.currentProfile, 2)
    }

    func testFactoryBackupRestoresSelectionWhenAnotherProfileCannotBeRead() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, refusedProfileRead: 1)
        let mouse = try await connect(wire)
        _ = try await mouse.selectProfile(2)

        do {
            _ = try await mouse.backupProfiles(activeProfile: 2)
            XCTFail("The unavailable profile was backed up.")
        } catch HIDTransportError.invalidReport {
            let status = try await mouse.status()
            XCTAssertEqual(status.currentProfile, 2)
            let snapshot = await wire.snapshot()
            XCTAssertEqual(snapshot.image, original)
            XCTAssertTrue(snapshot.writes.isEmpty)
        }
    }

    func testPairingChecksTheReceiverResult() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, pairingStates: Array(repeating: 1, count: 31) + [2])
        let mouse = try await connect(wire)
        try await mouse.pair(pollEvery: .zero)
        let result = await wire.snapshot()
        let commands = await wire.reportCommands()
        XCTAssertEqual(commands.filter { $0 == 0x06 }.count, 32)
        XCTAssertEqual(result.image, original)
        XCTAssertTrue(result.writes.isEmpty)
    }

    func testPairingCancellationStopsOnlyTheHostWait() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, pairingStates: [1, 2])
        let mouse = try await connect(wire)
        let task = Task { try await mouse.pair(pollEvery: .seconds(60)) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await wire.reportCommands()).contains(0x05), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("Pairing kept waiting after cancellation.")
        } catch is CancellationError {
            let commands = await wire.reportCommands()
            XCTAssertEqual(commands, [0x02, 0x05])
        }
        let status = try await mouse.status()
        XCTAssertEqual(status.online, true)
    }

    func testPairingSurfacesReceiverFailure() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, pairingStates: [1, 3])
        let mouse = try await connect(wire)
        do {
            try await mouse.pair(pollEvery: .zero)
            XCTFail("The receiver reported pairing failure.")
        } catch {
            XCTAssertEqual(error as? M916Error, .pairingFailed)
        }
    }

    func testPairingSurfacesReceiverRemoval() async throws {
        let (original, _) = profiles()
        let wire = SimulatedMouse(original, pairingPollError: .disconnected)
        let mouse = try await connect(wire)
        do {
            try await mouse.pair()
            XCTFail("Pairing completed despite receiver removal.")
        } catch HIDTransportError.disconnected {
            let result = await wire.snapshot()
            XCTAssertEqual(result.image, original)
        }
    }

    private func profiles() -> (M916Profile, M916Profile) {
        var original = M916Profile()
        original.set(at: 0xa9, UInt8(8))
        original.set(at: 0x0c, [8, 8, 0])
        var draft = original
        draft.set(at: 0xa9, UInt8(9))
        draft.set(at: 0x0c, [10, 10, 0])
        return (original, draft)
    }

    private func connect(_ wire: SimulatedMouse) async throws -> M916Mouse {
        let mouse = M916Mouse(transport: wire)
        let devices = await mouse.devices()
        let device = try XCTUnwrap(devices.first)
        try await mouse.connect(device)
        return mouse
    }

}

private enum RollbackLink {
    case normal
    case firstReadTimeout
    case reconnect
    case replacement
    case changedProfile
    case changedSetting
}

private actor SimulatedMouse: M916ReportTransport {
    private var images: [M916Profile]
    private var image: M916Profile {
        get { images[Int(profile)] }
        set { images[Int(profile)] = newValue }
    }
    private let factoryImage: M916Profile
    private let refuseAddress: Int?
    private let refusedProfileRead: Int?
    private var writes: [M916Report] = []
    private var online = true
    private var profile: UInt8 = 0
    private var light: [UInt8] = [2, 0, 255, 0, 255, 255, 0, 255, 0, 0]
    private var lightReports: [[UInt8]] = []
    private var driverStatuses: [UInt8] = []
    private var commands: [UInt8] = []
    private let mouseIdentity: [UInt8]
    private var longRange = false
    private var paired = false
    private let device: HIDDeviceInfo
    private let acknowledgesReset: Bool
    private var pairingStates: [UInt8]
    private let pairingPollError: HIDTransportError?
    private let failsRangeReadAfterWrite: Bool
    private var rangeReadShouldFail = false
    private let rollbackLink: RollbackLink
    private var profileReadsAfterWrites = 0
    private var connectionLost = false
    private(set) var connectionCount = 0

    init(_ image: M916Profile, refuseAddress: Int? = nil, factoryImage: M916Profile? = nil,
         profileImages: [Int: M916Profile] = [:], refusedProfileRead: Int? = nil,
         productID: UInt16 = 0xf54f, acknowledgesReset: Bool = true, pairingStates: [UInt8] = [2],
         pairingPollError: HIDTransportError? = nil, failsRangeReadAfterWrite: Bool = false,
         rollbackLink: RollbackLink = .normal, mouseIdentity: [UInt8] = [0x17, 0x06, 1, 0]) {
        images = (0..<4).map { profileImages[$0] ?? image }
        self.refuseAddress = refuseAddress
        self.factoryImage = factoryImage ?? image
        self.refusedProfileRead = refusedProfileRead
        self.acknowledgesReset = acknowledgesReset
        self.pairingStates = pairingStates
        self.pairingPollError = pairingPollError
        self.failsRangeReadAfterWrite = failsRangeReadAfterWrite
        self.rollbackLink = rollbackLink
        self.mouseIdentity = mouseIdentity
        device = HIDDeviceInfo(id: 1, productID: productID, locationID: nil, usbVersionNumber: 0x0215)
    }

    func devices() -> [HIDDeviceInfo] {
        if connectionLost, rollbackLink == .replacement {
            return [HIDDeviceInfo(id: 2, productID: device.productID,
                                  locationID: device.locationID, usbVersionNumber: device.usbVersionNumber)]
        }
        return [device]
    }

    func setOnline(_ online: Bool) { self.online = online }

    func connect(to info: HIDDeviceInfo) throws {
        guard info == device, devices().contains(info) else { throw HIDTransportError.unavailable }
        connectionCount += 1
        if connectionLost, rollbackLink == .changedProfile { profile = 1 }
        if connectionLost, rollbackLink == .changedSetting { image.set(at: 0xa9, UInt8(11)) }
        connectionLost = false
    }

    func sendOutput(_ report: [UInt8]) throws {
        guard !connectionLost else { throw HIDTransportError.disconnected }
        guard let request = M916Report(bytes: report) else { throw HIDTransportError.invalidReport }
        commands.append(request.command)
        switch request.command {
        case 0x02 where request.payload == [0] || request.payload == [1]:
            driverStatuses.append(request.payload[0])
        case 0x05 where report == [8, 5, 0, 0, 0, 2, 0, 0, 23, 0, 0, 0, 0, 0, 0, 0, 0x2f]:
            paired = true
        case 0x0f where request.payload.count == 1 && request.payload[0] < 4:
            profile = request.payload[0]
        case 0x14 where request.payload.count == 10 && (1...3).contains(request.payload[0]):
            lightReports.append(report)
            if request.payload.dropFirst().allSatisfy({ $0 == 0 }) {
                light[0] = request.payload[0]
            } else {
                light = request.payload
            }
        case 0x16 where !device.isWired && request.payload.count == 10 && request.payload[0] <= 1:
            longRange = request.payload[0] == 1
            rangeReadShouldFail = failsRangeReadAfterWrite && longRange
        default:
            throw HIDTransportError.invalidReport
        }
    }

    func exchangeOutput(
        _ report: [UInt8], responseID: UInt8,
        matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval
    ) throws -> [UInt8] {
        guard !connectionLost else { throw HIDTransportError.disconnected }
        guard let request = M916Report(bytes: report), responseID == 8 else {
            throw HIDTransportError.invalidReport
        }
        commands.append(request.command)
        let range = request.address..<(request.address + request.payload.count)
        let reply: M916Report
        switch request.command {
        case 0x01 where request.address == 0 && request.payload.count == 8 &&
            request.payload.suffix(4).allSatisfy({ $0 == 0 }):
            reply = M916Report(command: request.command, payload: Array(request.payload.prefix(4)) + mouseIdentity)
        case 0x03:
            reply = M916Report(command: request.command, payload: [online ? 1 : 0])
        case 0x04:
            reply = M916Report(command: request.command, payload: [75, 0, 0, 0])
        case 0x06 where report == [8, 6] + Array(repeating: 0, count: 14) + [0x47]:
            if let pairingPollError { throw pairingPollError }
            let state = paired && !pairingStates.isEmpty ? pairingStates.removeFirst() : 3
            reply = M916Report(command: request.command, payload: [state])
        case 0x0e:
            if rollbackLink != .normal, !writes.isEmpty {
                profileReadsAfterWrites += 1
                if profileReadsAfterWrites == 2 {
                    if rollbackLink == .firstReadTimeout { throw HIDTransportError.timedOut }
                    connectionLost = true
                    throw HIDTransportError.disconnected
                }
            }
            reply = M916Report(command: request.command, payload: [profile])
        case 0x12:
            reply = M916Report(command: request.command, payload: [1, 0x06])
        case 0x15 where device.productID == 0xf54f:
            reply = M916Report(command: request.command, payload: light)
        case 0x17 where !device.isWired:
            if rangeReadShouldFail {
                rangeReadShouldFail = false
                throw HIDTransportError.timedOut
            }
            reply = M916Report(command: request.command, payload: [longRange ? 1 : 0])
        case 0xb3 where device.productID == 0xf54f:
            reply = M916Report(command: request.command, payload: [3, 0x24])
        case 0x09 where report == [8, 9] + Array(repeating: 0, count: 14) + [0x44]:
            image = factoryImage
            guard acknowledgesReset else { throw HIDTransportError.timedOut }
            reply = M916Report(command: request.command)
        case 0x08:
            if Int(profile) == refusedProfileRead { throw HIDTransportError.invalidReport }
            if rollbackLink != .normal, profileReadsAfterWrites == 1 { throw HIDTransportError.invalidReport }
            reply = M916Report(command: request.command, address: request.address, payload: Array(image.bytes[range]))
        case 0x07:
            writes.append(request)
            if request.address != refuseAddress {
                image.replace(at: request.address, with: request.payload)
            }
            reply = M916Report(command: 0, address: request.address)
        default:
            throw HIDTransportError.invalidReport
        }
        guard matching(reply.bytes) else { throw HIDTransportError.timedOut }
        return reply.bytes
    }

    func snapshot(profile: Int? = nil) -> (image: M916Profile, writes: [M916Report]) {
        (images[profile ?? Int(self.profile)], writes)
    }
    func indicatorWrites() -> [[UInt8]] { lightReports }
    func driverStatusWrites() -> [UInt8] { driverStatuses }
    func reportCommands() -> [UInt8] { commands }
}
