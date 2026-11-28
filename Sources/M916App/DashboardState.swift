import Foundation
import M916Core

enum DashboardAction {
    case rescan
    case connect(String)
    case reload
    case apply
    case restore
    case backup
    case inputMonitoring
    case importProfile
    case exportProfile
    case importMacros
    case exportMacro(UUID)
    case pair
    case stopPairingWait
    case checkForUpdates
    case setProfile(Int)
}

struct DashboardDevice: Identifiable, Equatable {
    var id: String
    var name: String
    var connection: String
}

struct DashboardState: Equatable {
    var devices: [DashboardDevice] = []
    var selectedDevice: String?
    var deviceStatus = "Connect the mouse by USB or plug in its wireless receiver."
    var error: String?
    var busy = false
    var batteryPercent: Int?
    var batteryCharging = false
    var firmware: String?
    var receiverFirmware: String?
    var loaded = false
    var dirty = false
    var needsInputMonitoring = false
    var canPair = false
    var waitingForPairing = false
    var canSetReceiverLight = false
    var canSetLongRange = false
    var canCheckForUpdates = false
    var canCalibrate = false
    var canRestore = false
    var profileOptions: [Int] = [0]
    var activeProfile = 0
    var pollingRates: [Int] = [125, 250, 500, 1000]
    var profile = DashboardProfile()
    var macros: [DashboardMacro] = []
    var macroEventLimit = 0

    mutating func editMacroLibrary(_ updated: [DashboardMacro]) {
        if !dirty {
            dirty = profile.bindings.compactMap(\.macroID).contains { id in
                let previous = macros.first { $0.id == id }.map(ProfileAdapter.wireMacro)
                let edited = updated.first { $0.id == id }.map(ProfileAdapter.wireMacro)
                return previous != edited
            }
        }
        macros = updated
    }
}

struct DashboardProfile: Equatable {
    static let cordedPowerMode = 10
    static let configurableButtonCount = 5

    var dpi: [DPIStage] = [
        DPIStage(value: 500, color: DashboardRGB(r: 255, g: 0, b: 0)),
        DPIStage(value: 1000, color: DashboardRGB(r: 0, g: 0, b: 255)),
        DPIStage(value: 2000, color: DashboardRGB(r: 0, g: 255, b: 0)),
        DPIStage(value: 4000, color: DashboardRGB(r: 255, g: 0, b: 255)),
        DPIStage(value: 8000, color: DashboardRGB(r: 255, g: 255, b: 0))
    ]
    var stageCount = 5
    var activeStage = 2
    var dpiEffect = 1
    var dpiBrightness = 9
    var dpiSpeed = 7
    var pollingRate = 1000
    var debounce = 8
    var motionSync = false
    var angleSnapping = false
    var rippleControl = false
    var liftOff = 1
    var powerMode = 0
    var peakPerformance = 3
    var peakPerformanceEnabled = false
    var bindings: [DashboardAssignment] = [
        .init(kind: 1, value: 1), .init(kind: 1, value: 2), .init(kind: 1, value: 4),
        .init(kind: 1, value: 8), .init(kind: 1, value: 16), .init(kind: 2, value: 1)
    ]
    var receiverLED = 0
    var longRange = false

    var usesCordedSensorMode: Bool { powerMode == Self.cordedPowerMode || usesHighPollingRate }
    var displayedPollingRate: Int {
        powerMode == Self.cordedPowerMode && usesHighPollingRate ? 1000 : pollingRate
    }
    var adjustsDPIBrightness: Bool { dpiEffect == 1 }
    var adjustsDPISpeed: Bool { dpiEffect == 2 }

    private var usesHighPollingRate: Bool { pollingRate == 2000 || pollingRate == 4000 }
}

struct DPIStage: Equatable {
    var value: Int
    var color: DashboardRGB
}

struct DashboardRGB: Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    var hex: String { String(format: "#%02X%02X%02X", r, g, b) }
}

struct DashboardAssignment: Equatable {
    static let rapidFire = Self(kind: 4, value: 0x030a)

    var kind: UInt8
    var value: UInt16
    var shortcut: [UInt8] = []
    var macroID: UUID?

    var isLeftClick: Bool { kind == 1 && value == 1 }

    static func hasLeftClick(in assignments: [Self]) -> Bool {
        assignments.prefix(DashboardProfile.configurableButtonCount).contains(where: \.isLeftClick)
    }

    static func protectsLeftClick(at index: Int, in assignments: [Self]) -> Bool {
        let editable = assignments.prefix(DashboardProfile.configurableButtonCount)
        guard editable.indices.contains(index), editable[index].isLeftClick else { return false }
        return editable.filter(\.isLeftClick).count == 1
    }
}

struct DashboardMacro: Identifiable, Equatable, Codable {
    var id = UUID()
    var name: String
    var repeatMode = 0
    var repeatCount = 1
    var events: [DashboardMacroEvent] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.repeatMode == rhs.repeatMode &&
            lhs.repeatCount == rhs.repeatCount && lhs.events == rhs.events
    }

    static func nameError(_ name: String, excluding id: UUID?, in library: [Self]) -> String? {
        guard (try? WindowsMacroFile.validateName(name)) != nil else {
            return "Enter a one-line macro name with 1–30 UTF-8 bytes."
        }
        if library.contains(where: { $0.id != id && $0.name.utf8.elementsEqual(name.utf8) }) {
            return "This macro name is already in use."
        }
        return nil
    }
}

struct DashboardMacroEvent: Identifiable, Equatable, Codable {
    static let mouseButtons = [
        (name: "Left", value: 1), (name: "Right", value: 2), (name: "Wheel", value: 4),
        (name: "Forward", value: 16), (name: "Back", value: 8)
    ]

    var id = UUID()
    var kind: Kind
    var value: Int
    var delayAfter = 0
    var rawType: UInt8?
    var rawState: UInt8?

    static func mouseClick(_ button: Int, delay: Int) -> [Self] {
        [.init(kind: .mouseDown, value: button, delayAfter: delay),
         .init(kind: .mouseUp, value: button, delayAfter: delay)]
    }

    var editableKind: Kind {
        // Older libraries saved Windows movement events as key rows with raw type 5.
        rawType == 5 && kind != .delay ? .move : kind
    }

    static func editorActions(in events: [Self]) -> [Range<Int>] {
        var actions: [Range<Int>] = []
        var index = events.startIndex
        while index < events.endIndex {
            var end = index + 1
            if events[index].editableKind == .move, end < events.endIndex {
                let next = events[end]
                // Windows follows a movement with a zero-axis record.
                if next.editableKind == .move && next.value == 0 && (next.rawState ?? 2) == 2 {
                    end += 1
                }
            }
            actions.append(index..<end)
            index = end
        }
        return actions
    }

    static func swapEditorActions(_ first: Range<Int>, _ second: Range<Int>, in events: inout [Self]) {
        let (earlier, later) = first.lowerBound < second.lowerBound ? (first, second) : (second, first)
        guard earlier.upperBound == later.lowerBound, later.upperBound <= events.endIndex else { return }
        let reordered = Array(events[later]) + Array(events[earlier])
        events.replaceSubrange(earlier.lowerBound..<later.upperBound, with: reordered)
    }

    var keyboardUsage: Int {
        get { value }
        set {
            guard newValue != value else { return }
            value = newValue
            rawType = nil
            rawState = nil
        }
    }

    var movementX: Int {
        get { Int(Int8(bitPattern: UInt8(truncatingIfNeeded: value))) }
        set {
            guard newValue != movementX, newValue != 0 || movementY != 0 else { return }
            value = (value & 0xff00) | Self.movementByte(newValue)
        }
    }

    var movementY: Int {
        get { Int(Int8(bitPattern: UInt8(truncatingIfNeeded: value >> 8))) }
        set {
            guard newValue != movementY, newValue != 0 || movementX != 0 else { return }
            value = (value & 0xff) | (Self.movementByte(newValue) << 8)
        }
    }

    private static func movementByte(_ value: Int) -> Int {
        Int(UInt8(bitPattern: Int8(min(127, max(-127, value)))))
    }

    enum Kind: String, CaseIterable, Identifiable, Codable {
        case keyDown = "Key down"
        case keyUp = "Key up"
        case mouseDown = "Mouse down"
        case mouseUp = "Mouse up"
        case move = "Move pointer"
        case delay = "Delay"

        var id: Self { self }
    }
}
