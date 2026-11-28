import Foundation
import Observation

enum MacroDelayStyle: String, CaseIterable {
    case measured = "Use recorded timing"
    case fixed = "Use a fixed delay"
    case none = "Skip delays"
}

struct MacroRecording {
    let limit: Int
    let delayStyle: MacroDelayStyle
    let fixedDelay: Int
    private(set) var events: [DashboardMacroEvent] = []
    private var lastEventTime: TimeInterval?

    init(limit: Int, delayStyle: MacroDelayStyle, fixedDelay: Int) {
        self.limit = limit
        self.delayStyle = delayStyle
        self.fixedDelay = fixedDelay
    }

    mutating func append(_ event: DashboardMacroEvent, at time: TimeInterval) -> Bool {
        guard events.count < limit else { return true }
        if let lastEventTime, let previous = events.indices.last {
            events[previous].delayAfter = switch delayStyle {
            case .measured: Int(min(65_535, max(0, (time - lastEventTime) * 1_000)))
            case .fixed: min(65_535, max(10, fixedDelay))
            case .none: 0
            }
        }
        events.append(event)
        lastEventTime = time
        return events.count == limit
    }
}

@MainActor @Observable
final class MacroRecorder {
    private(set) var recording: MacroRecording?
    private(set) var capturesAcrossApps = false
    @ObservationIgnored private let keyboardMonitor = MacroKeyboardMonitor()
    @ObservationIgnored private var save: (([DashboardMacroEvent]) -> Void)?

    func start(limit: Int, delayStyle: MacroDelayStyle, fixedDelay: Int,
               save: @escaping ([DashboardMacroEvent]) -> Void) {
        guard recording == nil, limit > 0 else { return }
        self.save = save
        recording = MacroRecording(limit: limit, delayStyle: delayStyle, fixedDelay: fixedDelay)
        capturesAcrossApps = keyboardMonitor.start { [weak self] key in
            let kind: DashboardMacroEvent.Kind = key.isDown ? .keyDown : .keyUp
            self?.record(.init(kind: kind, value: Int(key.usage)), at: key.time)
        } onInterrupted: { [weak self] in
            self?.stop()
        }
    }

    func record(_ event: DashboardMacroEvent, at time: TimeInterval) {
        guard let limitReached = recording?.append(event, at: time) else { return }
        if limitReached { stop() }
    }

    func stop(saveEvents: Bool = true) {
        keyboardMonitor.stop()
        capturesAcrossApps = false
        let events = recording?.events ?? []
        let save = self.save
        recording = nil
        self.save = nil
        if saveEvents, !events.isEmpty { save?(events) }
    }
}
