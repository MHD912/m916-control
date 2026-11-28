import Foundation
import M916Core

enum ProfileAdapter {
    static let brightnessCodes: [UInt8] = [16, 30, 60, 90, 128, 150, 180, 210, 230, 255]
    private static let maxDPIStages = 5

    static func importProfile(_ data: Data, onto baseline: M916Profile?,
                              pollingRates: [Int]) throws -> M916Profile {
        var image = try M916Profile(bytes: WindowsProfile.decode(data, onto: baseline?.bytes))
        guard image.byte(at: 2, default: 0) <= maxDPIStages else {
            throw WindowsFileError.profileRecord("DPI stage count")
        }
        let storedCode = image.byte(at: 0, default: 1)
        if let maximumRate = pollingRates.max(), let maximumCode = M916Profile.rates[maximumRate],
           let storedRate = M916Profile.rates.first(where: { $0.value == storedCode })?.key,
           storedRate > maximumRate {
            image.set(at: 0, maximumCode)
        }
        return image
    }

    static func dashboard(from image: M916Profile, wired: Bool,
                          library: [DashboardMacro]) -> (DashboardProfile, [DashboardMacro]) {
        var profile = DashboardProfile()
        func read(_ offset: Int, _ fallback: UInt8) -> Int { Int(image.byte(at: offset, default: fallback)) }

        let stage = read(4, 2)
        profile.stageCount = min(maxDPIStages, max(1, read(2, UInt8(maxDPIStages))))
        profile.activeStage = min(profile.stageCount - 1, stage)
        let mode = read(0x4c, 2)
        profile.dpiEffect = read(0x52, 1) == 0 ? 0 : (mode == 1 ? 1 : 2)
        let brightness = image.byte(at: 0x4e, default: 128)
        profile.dpiBrightness = (brightnessCodes.firstIndex(of: brightness) ?? 4) + 1
        profile.dpiSpeed = min(7, max(1, read(0x50, 3)))
        profile.pollingRate = M916Profile.rates.first(where: { Int($0.value) == read(0, 1) })?.key ?? 1000
        profile.debounce = min(20, read(0xa9, 8))
        profile.motionSync = read(0xab, 1) != 0
        profile.angleSnapping = read(0xaf, 0) != 0
        profile.rippleControl = read(0xb1, 0) != 0
        profile.liftOff = read(0x0a, 1) == 2 ? 2 : 1
        profile.powerMode = wired ? DashboardProfile.cordedPowerMode : min(read(0xb9, 0), 1)
        profile.peakPerformance = read(0xb7, 6)
        profile.peakPerformanceEnabled = read(0xb5, 0) != 0

        for index in profile.dpi.indices {
            if let dpi = image.record(at: 0x0c + index * 4, count: 3) {
                profile.dpi[index].value = min(M916Profile.dpi(from: dpi), 26000)
            }
            if let rgb = image.record(at: 0x2c + index * 4, count: 3) {
                profile.dpi[index].color = DashboardRGB(r: rgb[0], g: rgb[1], b: rgb[2])
            }
        }

        var macros = library
        for index in profile.bindings.indices {
            guard let bytes = image.record(at: 0x60 + 4 * index, count: 3) else { continue }
            let value = UInt16(bytes[1]) | UInt16(bytes[2]) << 8
            var assignment = DashboardAssignment(kind: bytes[0], value: value)
            if bytes[0] == 5, value == 0, let shortcut = image.shortcut(at: index) {
                assignment.shortcut = shortcut.filter { $0.state == 0 }.compactMap {
                    guard $0.type <= 1, $0.value <= 255 else { return nil }
                    if $0.type == 1 { return UInt8($0.value) }
                    guard $0.value.nonzeroBitCount == 1 else { return nil }
                    return 0xe0 + UInt8($0.value.trailingZeroBitCount)
                }
            } else if bytes[0] == 6, Int(bytes[1]) < M916Profile.slots,
                      var macro = image.macro(at: Int(bytes[1])) {
                macro.repeatCount = bytes[2]
                if let existing = macros.first(where: { wireMacro($0) == macro }) {
                    assignment.macroID = existing.id
                } else {
                    let row = dashboardMacro(macro)
                    macros.append(row)
                    assignment.macroID = row.id
                }
            }
            profile.bindings[index] = assignment
        }
        return (profile, macros)
    }

    static func draft(_ profile: DashboardProfile, comparedTo old: DashboardProfile,
                      macros: [DashboardMacro], oldMacros: [DashboardMacro],
                      original: M916Profile) throws -> M916Profile {
        var image = original
        func setting(_ address: Int, _ value: Int, _ previous: Int) {
            if value != previous { image.set(at: address, UInt8(clamping: value)) }
        }
        if profile.pollingRate != old.pollingRate, let rate = M916Profile.rates[profile.pollingRate] {
            image.set(at: 0, rate)
        }
        setting(2, profile.stageCount, old.stageCount)
        setting(4, profile.activeStage, old.activeStage)
        setting(0x0a, profile.liftOff, old.liftOff)
        setting(0xa9, profile.debounce, old.debounce)
        setting(0xab, profile.motionSync ? 1 : 0, old.motionSync ? 1 : 0)
        setting(0xaf, profile.angleSnapping ? 1 : 0, old.angleSnapping ? 1 : 0)
        setting(0xb1, profile.rippleControl ? 1 : 0, old.rippleControl ? 1 : 0)
        setting(0xb5, profile.peakPerformanceEnabled ? 1 : 0, old.peakPerformanceEnabled ? 1 : 0)
        setting(0xb7, profile.peakPerformance, old.peakPerformance)
        if profile.powerMode != DashboardProfile.cordedPowerMode { setting(0xb9, profile.powerMode, old.powerMode) }
        if profile.dpiEffect != old.dpiEffect {
            image.set(at: 0x52, profile.dpiEffect == 0 ? 0 : 1)
            if profile.dpiEffect != 0 { image.set(at: 0x4c, UInt8(clamping: profile.dpiEffect)) }
        }
        if profile.dpiBrightness != old.dpiBrightness, (1...10).contains(profile.dpiBrightness) {
            image.set(at: 0x4e, brightnessCodes[profile.dpiBrightness - 1])
        }
        setting(0x50, profile.dpiSpeed, old.dpiSpeed)
        for index in profile.dpi.indices {
            let item = profile.dpi[index]
            if item.value != old.dpi[index].value {
                image.set(at: 0x0c + index * 4, try M916Profile.dpiBytes(item.value))
            }
            if item.color != old.dpi[index].color {
                image.set(at: 0x2c + index * 4, [item.color.r, item.color.g, item.color.b])
            }
        }

        for index in profile.bindings.indices {
            let previous = old.bindings[index]
            var assignment = profile.bindings[index]
            if assignment.kind == 6, let id = assignment.macroID,
               !macros.contains(where: { $0.id == id }) {
                assignment = DashboardProfile().bindings[index]
            }
            var value = assignment.value
            if assignment.kind == 5, assignment != previous {
                if value != 0 {
                    let events = [
                        M916Event(type: 2, state: 0, value: value),
                        M916Event(type: 2, state: 1, value: value)
                    ]
                    try image.setShortcut(events, at: index)
                } else {
                    guard !assignment.shortcut.isEmpty else {
                        throw M916Error.invalidSettings("Record at least one key before assigning a keyboard shortcut.")
                    }
                    let down = assignment.shortcut.map { usage -> M916Event in
                        if (0xe0...0xe7).contains(usage) {
                            return M916Event(type: 0, state: 0, value: 1 << (usage - 0xe0))
                        }
                        return M916Event(type: 1, state: 0, value: UInt16(usage))
                    }
                    let up = down.reversed().map { M916Event(type: $0.type, state: 1, value: $0.value) }
                    try image.setShortcut(down + up, at: index)
                }
            } else if assignment.kind == 6, let id = assignment.macroID,
                      let macro = macros.first(where: { $0.id == id }) {
                let oldMacro = oldMacros.first(where: { $0.id == id })
                if assignment != previous || oldMacro != macro {
                    try image.setMacro(wireMacro(macro), at: index)
                    value = UInt16(index) | UInt16(wireRepeat(macro)) << 8
                }
            }
            // Windows retains the shortcut and macro slots when the button is remapped.
            let stored = image.record(at: 0x60 + index * 4, count: 3)
            let bytes = [assignment.kind, UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
            if stored != bytes, assignment != previous || assignment.kind == 6 {
                image.set(at: 0x60 + 4 * index, bytes)
            }
        }
        return image
    }

    static func dashboardMacro(_ macro: M916Macro) -> DashboardMacro {
        let events = macro.events.map { event -> DashboardMacroEvent in
            let kind: DashboardMacroEvent.Kind
            if event.type == 4 { kind = event.state == 1 ? .mouseUp : .mouseDown }
            else if event.type == 5 { kind = .move }
            else if event.value == 0, event.delay > 0 { kind = .delay }
            else { kind = event.state == 1 ? .keyUp : .keyDown }
            let isModifier = event.type == 0 && event.value.nonzeroBitCount == 1 && event.value < 256
            let value = kind == .delay ? Int(event.delay)
                : (isModifier ? 0xe0 + event.value.trailingZeroBitCount : Int(event.value))
            return DashboardMacroEvent(kind: kind, value: value, delayAfter: Int(event.delay),
                                       rawType: isModifier ? nil : event.type, rawState: event.state)
        }
        return DashboardMacro(name: macro.name,
                              repeatMode: macro.repeatCount >= 253 ? Int(macro.repeatCount) : 0,
                              repeatCount: macro.repeatCount >= 253 ? 1 : Int(macro.repeatCount), events: events)
    }

    static func wireMacro(_ macro: DashboardMacro) -> M916Macro {
        let events = macro.events.map { event -> M916Event in
            if event.editableKind == .move {
                return M916Event(type: 5, state: event.rawState ?? 2, value: UInt16(clamping: event.value),
                                 delay: UInt16(clamping: event.delayAfter))
            }
            if event.editableKind == .delay {
                return M916Event(type: event.rawType ?? 0, state: event.rawState ?? 2, value: 0,
                                 delay: UInt16(clamping: event.value))
            }
            let up = event.kind == .keyUp || event.kind == .mouseUp
            let isMouse = event.kind == .mouseUp || event.kind == .mouseDown
            var value = UInt16(clamping: event.value)
            var type: UInt8 = isMouse ? 4 : 1
            if !isMouse, event.rawType == nil, (0xe0...0xe7).contains(value) {
                type = 0
                value = 1 << (value - 0xe0)
            }
            return M916Event(type: event.rawType ?? type, state: event.rawState ?? (up ? 1 : 0),
                             value: value, delay: UInt16(clamping: event.delayAfter))
        }
        return M916Macro(name: macro.name, events: events, repeatCount: wireRepeat(macro))
    }

    private static func wireRepeat(_ macro: DashboardMacro) -> UInt8 {
        UInt8(clamping: macro.repeatMode == 0 ? min(250, macro.repeatCount) : macro.repeatMode)
    }
}
