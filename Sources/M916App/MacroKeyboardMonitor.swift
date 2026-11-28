import CoreGraphics
import Foundation
import IOKit

struct CapturedMacroKey: Equatable {
    let usage: UInt8
    let isDown: Bool
    let time: TimeInterval

    static func decode(_ event: CGEvent, type: CGEventType) -> [Self] {
        guard let virtualCode = UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode)),
              let usage = KeyboardUsage.fromMacCode(virtualCode) else { return [] }
        let time = Double(event.timestamp) / 1_000_000_000
        switch type {
        case .keyDown where event.getIntegerValueField(.keyboardEventAutorepeat) == 0:
            return [Self(usage: usage, isDown: true, time: time)]
        case .keyUp:
            return [Self(usage: usage, isDown: false, time: time)]
        case .flagsChanged where virtualCode == 57:
            return [Self(usage: usage, isDown: true, time: time), Self(usage: usage, isDown: false, time: time)]
        case .flagsChanged:
            guard let mask = modifierMasks[virtualCode] else { return [] }
            return [Self(usage: usage, isDown: event.flags.contains(mask), time: time)]
        default:
            return []
        }
    }

    private static let modifierMasks: [UInt16: CGEventFlags] = [
        54: .init(rawValue: UInt64(NX_DEVICERCMDKEYMASK)),
        55: .init(rawValue: UInt64(NX_DEVICELCMDKEYMASK)),
        56: .init(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK)),
        58: .init(rawValue: UInt64(NX_DEVICELALTKEYMASK)),
        59: .init(rawValue: UInt64(NX_DEVICELCTLKEYMASK)),
        60: .init(rawValue: UInt64(NX_DEVICERSHIFTKEYMASK)),
        61: .init(rawValue: UInt64(NX_DEVICERALTKEYMASK)),
        62: .init(rawValue: UInt64(NX_DEVICERCTLKEYMASK)),
    ]
}

@MainActor
final class MacroKeyboardMonitor {
    private var registration: Registration?
    private var onKey: ((CapturedMacroKey) -> Void)?
    private var onInterrupted: (() -> Void)?

    func start(onKey: @escaping (CapturedMacroKey) -> Void, onInterrupted: @escaping () -> Void) -> Bool {
        stop()
        guard CGPreflightListenEventAccess() else {
            CGRequestListenEventAccess()
            return false
        }
        let events = [CGEventType.keyDown, .keyUp, .flagsChanged]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, context in
                if let context {
                    let monitor = Unmanaged<MacroKeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
                    let keys = CapturedMacroKey.decode(event, type: type)
                    MainActor.assumeIsolated {
                        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                            monitor.onInterrupted?()
                        } else {
                            for key in keys { monitor.onKey?(key) }
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        self.onKey = onKey
        self.onInterrupted = onInterrupted
        registration = Registration(port: port, source: source)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func stop() {
        registration = nil
        onKey = nil
        onInterrupted = nil
    }

    private final class Registration {
        let port: CFMachPort
        let source: CFRunLoopSource

        init(port: CFMachPort, source: CFRunLoopSource) {
            self.port = port
            self.source = source
        }

        deinit {
            CFMachPortInvalidate(port)
            CFRunLoopSourceInvalidate(source)
        }
    }
}
