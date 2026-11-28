import CoreGraphics
import IOKit
import M916Core
import XCTest
@testable import M916App

final class MacroRecordingTests: XCTestCase {
    func testMacroNameValidationUsesWindowsDuplicateAndByteRules() {
        let existing = DashboardMacro(name: "Repeat")
        let library = [existing, DashboardMacro(name: "\u{00E9}")]
        XCTAssertNotNil(DashboardMacro.nameError("Repeat", excluding: nil, in: library))
        XCTAssertNil(DashboardMacro.nameError("Repeat", excluding: existing.id, in: library))
        XCTAssertNil(DashboardMacro.nameError("repeat", excluding: nil, in: library))
        XCTAssertNil(DashboardMacro.nameError("e\u{0301}", excluding: nil, in: library))
        XCTAssertNil(DashboardMacro.nameError(String(repeating: "測", count: 10), excluding: nil, in: library))
        for name in ["", "bad\nname", "bad\0name", String(repeating: "測", count: 11)] {
            XCTAssertNotNil(DashboardMacro.nameError(name, excluding: nil, in: library))
        }
    }

    func testRenamingAssignedMacroKeepsAssignmentAndWritesExactNameBytes() throws {
        let keySequence = [M916Event(type: 1, state: 0, value: 13), .init(type: 1, state: 1, value: 13)]
        var image = M916Profile()
        try image.setMacro(M916Macro(name: "\u{00E9}", events: keySequence), at: 3)
        image.set(at: 0x6c, [6, 3, 254])
        let (profile, library) = ProfileAdapter.dashboard(from: image, wired: false, library: [])
        var state = DashboardState()
        state.profile = profile
        state.macros = library

        var renamed = library
        renamed[0].name = "e\u{0301}"
        XCTAssertNotEqual(renamed, library)
        state.editMacroLibrary(renamed)
        XCTAssertTrue(state.dirty)
        XCTAssertEqual(state.profile.bindings[3], profile.bindings[3])

        let draft = try ProfileAdapter.draft(state.profile, comparedTo: profile, macros: state.macros,
                                              oldMacros: library, original: image)
        XCTAssertEqual(draft.record(at: 0x6c, count: 3), [6, 3, 254])
        let saved = try XCTUnwrap(draft.macro(at: 3))
        XCTAssertEqual(Array(saved.name.utf8), [0x65, 0xcc, 0x81])
        XCTAssertEqual(saved.events, keySequence)
    }

    func testOnlyChangesToAssignedMacroContentsRequireApply() {
        let assigned = DashboardMacro(name: "Assigned", events: [.init(kind: .keyDown, value: 4)])
        let unassigned = DashboardMacro(name: "Local only")
        var state = DashboardState()
        state.profile.bindings[3] = .init(kind: 6, value: 0x0103, macroID: assigned.id)
        state.macros = [assigned]

        state.editMacroLibrary([assigned, unassigned])
        XCTAssertEqual(state.macros, [assigned, unassigned])
        XCTAssertFalse(state.dirty)

        var rerecorded = assigned
        rerecorded.events[0].id = UUID()
        state.editMacroLibrary([rerecorded])
        XCTAssertFalse(state.dirty)

        rerecorded.events[0].delayAfter = 20
        state.editMacroLibrary([rerecorded])
        XCTAssertTrue(state.dirty)

        state.dirty = false
        state.editMacroLibrary([])
        XCTAssertTrue(state.dirty)
    }

    func testRemappingAndDeletingAssignedMacrosPreserveWindowsProfileRecords() throws {
        let keySequence = [M916Event(type: 1, state: 0, value: 13), .init(type: 1, state: 1, value: 13)]
        var image = M916Profile()
        try image.setMacro(M916Macro(name: "Back macro", events: keySequence), at: 3)
        try image.setShortcut(keySequence, at: 4)
        image.set(at: 0x6c, [6, 3, 1])
        image.set(at: 0x70, [5, 0, 0])
        let (profile, library) = ProfileAdapter.dashboard(from: image, wired: false, library: [])
        let defaults = DashboardProfile().bindings
        var expected = image
        expected.set(at: 0x6c, [1, 8, 0])
        expected.set(at: 0x70, [1, 16, 0])

        for deleteAssignedMacro in [false, true] {
            var edited = profile
            if !deleteAssignedMacro { edited.bindings[3] = defaults[3] }
            edited.bindings[4] = defaults[4]
            let imported = deleteAssignedMacro ? [] : library
            let draft = try ProfileAdapter.draft(edited, comparedTo: profile, macros: imported,
                                                  oldMacros: library, original: image)
            XCTAssertEqual(draft, expected)

            let exported = try WindowsProfile.encode(draft.bytes)
            let reloaded = try M916Profile(bytes: WindowsProfile.decode(exported, onto: image.bytes))
            XCTAssertEqual(reloaded.macro(at: 3), image.macro(at: 3))
            XCTAssertEqual(reloaded.shortcut(at: 4), keySequence)
            let (reloadedProfile, _) = ProfileAdapter.dashboard(from: reloaded, wired: false, library: [])
            XCTAssertEqual(reloadedProfile.bindings[3...4], defaults[3...4])
        }
    }

    func testWindowsPointerMovementRemainsEditableAndRoundTrips() throws {
        let fixture = "Compx Inc Move-XY\r\nMacro Name:Movement\r\nMacro Context Count:2\r\nMacro Cycle Times:1\r\n"
            + "05 02 F8 06 14 00 \r\n05 02 00 00 00 00 \r\n"
        let original = try WindowsMacroFile.decode(Data(fixture.utf8))
        var macro = ProfileAdapter.dashboardMacro(original)
        XCTAssertEqual(macro.events.map(\.editableKind), [.move, .move])
        XCTAssertEqual(macro.events[0].movementX, -8)
        XCTAssertEqual(macro.events[0].movementY, 6)
        XCTAssertEqual(try WindowsMacroFile.encode(ProfileAdapter.wireMacro(macro)), Data(fixture.utf8))

        macro.events[0].movementX = -128
        macro.events[0].movementY = 127
        let changed = ProfileAdapter.wireMacro(macro)
        XCTAssertEqual(changed.events, [
            .init(type: 5, state: 2, value: 0x7f81, delay: 20),
            .init(type: 5, state: 2, value: 0)
        ])

        let profile = M916Profile()
        let (originalBindings, _) = ProfileAdapter.dashboard(from: profile, wired: false, library: [])
        var bindings = originalBindings
        bindings.bindings[3] = .init(kind: 6, value: 0, macroID: macro.id)
        let edited = try ProfileAdapter.draft(bindings, comparedTo: originalBindings, macros: [macro],
                                              oldMacros: [], original: profile)
        XCTAssertEqual(edited.macro(at: 3), changed)
        XCTAssertEqual(edited.record(at: 0x6c, count: 3), [6, 3, 1])
    }

    func testPointerInputsMatchWindowsWhilePreservingImportedSignedBytes() {
        let stored = M916Macro(name: "Stored movement", events: [.init(type: 5, state: 2, value: 0x0080)])
        var macro = ProfileAdapter.dashboardMacro(stored)
        XCTAssertEqual(macro.events[0].movementX, -128)
        macro.events[0].movementX = -128
        XCTAssertEqual(ProfileAdapter.wireMacro(macro).events, stored.events)

        macro.events[0].movementX = 0
        XCTAssertEqual(macro.events[0].movementX, -128)
        macro.events[0].movementY = -500
        XCTAssertEqual(macro.events[0].movementY, -127)
        macro.events[0].movementX = 0
        macro.events[0].movementY = 0
        XCTAssertEqual(macro.events[0].value, 0x8100)
        macro.events[0].movementY = 500
        XCTAssertEqual(macro.events[0].value, 0x7f00)
    }

    func testLegacyPointerMovementAndEditedModifierUseTheirWireTypes() {
        let legacy = DashboardMacroEvent(kind: .keyDown, value: 0xff02, rawType: 5, rawState: 2)
        var macro = ProfileAdapter.dashboardMacro(M916Macro(name: "Change key", events: [
            .init(type: 1, state: 1, value: 4)
        ]))
        macro.events[0].keyboardUsage = 0xe1
        macro.events.append(legacy)
        XCTAssertEqual(legacy.editableKind, .move)
        XCTAssertEqual(legacy.movementX, 2)
        XCTAssertEqual(legacy.movementY, -1)
        XCTAssertEqual(ProfileAdapter.wireMacro(macro).events, [
            .init(type: 0, state: 1, value: 2),
            .init(type: 5, state: 2, value: 0xff02)
        ])
    }

    func testMacroEditorMovesAndDeletesTheWholePointerAction() {
        let key = DashboardMacroEvent(kind: .keyDown, value: 4)
        let move = DashboardMacroEvent(kind: .move, value: 0xff02)
        let reset = DashboardMacroEvent(kind: .move, value: 0, delayAfter: 20)
        let legacy = DashboardMacroEvent(kind: .keyDown, value: 0x0101, rawType: 5, rawState: 2)
        var events = [key, move, reset, legacy]
        let actions = DashboardMacroEvent.editorActions(in: events)
        XCTAssertEqual(actions, [0..<1, 1..<3, 3..<4])

        DashboardMacroEvent.swapEditorActions(actions[0], actions[1], in: &events)
        XCTAssertEqual(events, [move, reset, key, legacy])
        let reordered = DashboardMacroEvent.editorActions(in: events)
        DashboardMacroEvent.swapEditorActions(reordered[1], reordered[0], in: &events)
        XCTAssertEqual(events, [key, move, reset, legacy])

        events.removeSubrange(DashboardMacroEvent.editorActions(in: events)[1])
        XCTAssertEqual(events, [key, legacy])
        XCTAssertEqual(DashboardMacroEvent.editorActions(in: [reset, key]), [0..<1, 1..<2])
    }

    func testInsertedMouseButtonsMatchWindowsPressAndReleaseRecords() {
        XCTAssertEqual(DashboardMacroEvent.mouseButtons.map(\.value), [1, 2, 4, 16, 8])
        for button in DashboardMacroEvent.mouseButtons {
            let actions = DashboardMacroEvent.mouseClick(button.value, delay: 10)
            let macro = DashboardMacro(name: button.name, events: actions)
            XCTAssertEqual(ProfileAdapter.wireMacro(macro).events, [
                .init(type: 4, state: 0, value: UInt16(button.value), delay: 10),
                .init(type: 4, state: 1, value: UInt16(button.value), delay: 10)
            ])
        }
    }

    func testKeyDownAndUpDecodeWithoutAutorepeat() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        event.timestamp = 1_250_000_000
        XCTAssertEqual(CapturedMacroKey.decode(event, type: .keyDown),
                       [.init(usage: 4, isDown: true, time: 1.25)])
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertTrue(CapturedMacroKey.decode(event, type: .keyDown).isEmpty)
        XCTAssertEqual(CapturedMacroKey.decode(event, type: .keyUp),
                       [.init(usage: 4, isDown: false, time: 1.25)])
    }

    func testReleasingOneShiftWhileTheOtherRemainsPressed() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))
        event.timestamp = 1_000_000_000
        event.flags = [.maskShift, CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK))]
        XCTAssertEqual(CapturedMacroKey.decode(event, type: .flagsChanged),
                       [.init(usage: 225, isDown: true, time: 1)])
        event.flags = [.maskShift, CGEventFlags(rawValue: UInt64(NX_DEVICERSHIFTKEYMASK))]
        XCTAssertEqual(CapturedMacroKey.decode(event, type: .flagsChanged),
                       [.init(usage: 225, isDown: false, time: 1)])
    }

    func testCapsLockRecordsOnePressAndRelease() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true))
        event.timestamp = 2_000_000_000
        XCTAssertEqual(CapturedMacroKey.decode(event, type: .flagsChanged), [
            .init(usage: 57, isDown: true, time: 2),
            .init(usage: 57, isDown: false, time: 2),
        ])
    }

    func testRecordingPreservesTimingAndStopsAtDeviceLimit() {
        var recording = MacroRecording(limit: 3, delayStyle: .measured, fixedDelay: 0)
        XCTAssertFalse(recording.append(.init(kind: .keyDown, value: 4), at: 1))
        XCTAssertFalse(recording.append(.init(kind: .keyUp, value: 4), at: 1.125))
        XCTAssertTrue(recording.append(.init(kind: .mouseDown, value: 1), at: 100))
        XCTAssertTrue(recording.append(.init(kind: .mouseUp, value: 1), at: 101))
        XCTAssertEqual(recording.events.map(\.delayAfter), [125, 65_535, 0])
        XCTAssertEqual(recording.events.map(\.kind), [.keyDown, .keyUp, .mouseDown])
    }

    func testFixedAndDisabledDelays() {
        for (mode, input, expected) in [
            (MacroDelayStyle.fixed, 13, 13), (.fixed, 1, 10), (.fixed, 70_000, 65_535), (.none, 50, 0)
        ] {
            var recording = MacroRecording(limit: 2, delayStyle: mode, fixedDelay: input)
            _ = recording.append(.init(kind: .keyDown, value: 4), at: 1)
            _ = recording.append(.init(kind: .keyUp, value: 4), at: 3)
            XCTAssertEqual(recording.events.map(\.delayAfter), [expected, 0])
        }
    }

    func testMeasuredTimingUsesWholeElapsedMilliseconds() {
        var recording = MacroRecording(limit: 2, delayStyle: .measured, fixedDelay: 0)
        _ = recording.append(.init(kind: .keyDown, value: 4), at: 1)
        _ = recording.append(.init(kind: .keyUp, value: 4), at: 1.1259)
        XCTAssertEqual(recording.events.map(\.delayAfter), [125, 0])
    }

    func testAssignedMacroDelayKeepsItsActionCountAndRepeatMode() throws {
        let actions = [
            M916Event(type: 1, state: 0, value: 4),
            M916Event(type: 1, state: 1, value: 4)
        ]
        for cycleByte: UInt8 in [1, 250, 253, 254, 255] {
            var original = M916Profile()
            let macro = M916Macro(name: "Timing", events: actions, repeatCount: cycleByte)
            try original.setMacro(macro, at: 3)
            original.set(at: 0x6c, [6, 3, cycleByte])
            let (profile, library) = ProfileAdapter.dashboard(from: original, wired: false, library: [])

            var edited = library
            edited[0].events[0].delayAfter = 13
            let updated = try ProfileAdapter.draft(profile, comparedTo: profile, macros: edited,
                                                    oldMacros: library, original: original)
            let saved = try XCTUnwrap(updated.macro(at: 3))
            let file = try WindowsMacroFile.encode(ProfileAdapter.wireMacro(edited[0]))

            XCTAssertEqual(saved.events.count, 2)
            XCTAssertEqual(saved.events.map(\.delay), [13, 0])
            XCTAssertEqual(updated.record(at: 0x6c, count: 3), [6, 3, cycleByte])
            XCTAssertEqual(try WindowsMacroFile.decode(file).repeatCount, cycleByte)
        }
    }
}
