import AppKit
import CoreGraphics
import M916Core
import SwiftUI
import UniformTypeIdentifiers

@main
struct M916ControlApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: M916ApplicationDelegate
    @State private var controller = MouseController()
    @AppStorage("interfaceLanguage") private var language = M916Language.english

    var body: some Scene {
        Window("M916 Control", id: "device") {
            @Bindable var controller = controller
            M916Dashboard(state: $controller.state, perform: controller.perform)
                .environment(\.m916Language, language)
                .environment(\.locale, language.locale)
                .onChange(of: controller.state.macros) { controller.saveMacroLibrary() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    controller.checkInputMonitoringOnActivation()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { event in
                    if isControlWindow(event) { controller.setWindowVisible(false) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { event in
                    if isControlWindow(event) { controller.setWindowVisible(!NSApp.isHidden) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                    if isControlWindow(event) { controller.setWindowVisible(false) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
                    controller.setWindowVisible(false)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
                    if let window = NSApp.windows.first(where: { $0.title == "M916 Control" }) {
                        controller.setWindowVisible(window.isVisible && !window.isMiniaturized)
                    }
                }
                .task {
                    appDelegate.controller = controller
                    controller.setWindowVisible(!NSApp.isHidden)
                    await controller.monitor()
                }
        }
        .defaultSize(width: 980, height: 740)

        Settings {
            M916Preferences(language: $language)
                .environment(\.m916Language, language)
        }
    }

    private func isControlWindow(_ event: Notification) -> Bool {
        (event.object as? NSWindow)?.title == "M916 Control"
    }
}

@MainActor
final class M916ApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var controller: MouseController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        Task {
            await controller.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor @Observable
final class MouseController {
    var state = DashboardState()

    private let mouse: M916Mouse
    private var devices: [HIDDeviceInfo] = []
    private var current: HIDDeviceInfo?
    private var image: M916Profile?
    private var sourceProfile = DashboardProfile()
    private var sourceMacros: [DashboardMacro] = []
    private var savedMacros: [DashboardMacro] = []
    private var importedProfile: Data?
    private var receiverLongRange: Bool?
    private var confirmedProfile: Int?
    private var firmwareDetailsDate = Date.distantPast
    private var awaitingMouse = false
    private var missedLinkReads = 0
    private var windowVisible = true
    private var reportedDriverActive = false
    private var quitting = false
    private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?

    init(mouse: M916Mouse = M916Mouse()) {
        self.mouse = mouse
        do {
            let url = try appDirectory().appending(path: "Macro Library.json")
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                state.macros = try JSONDecoder().decode([DashboardMacro].self, from: data)
                savedMacros = state.macros
            }
        } catch {
            state.error = error.localizedDescription
        }
    }

    func saveMacroLibrary() {
        guard state.macros != savedMacros else { return }
        do {
            let url = try appDirectory(create: true).appending(path: "Macro Library.json")
            let encoder = JSONEncoder()
            try encoder.encode(state.macros).write(to: url, options: .atomic)
            savedMacros = state.macros
        } catch {
            state.error = error.localizedDescription
        }
    }

    func perform(_ action: DashboardAction) {
        guard !quitting else { return }
        if state.busy {
            if case .stopPairingWait = action { pairingTask?.cancel() }
            return
        }
        switch action {
        case .rescan:
            run("Scanning for the mouse…") { try await self.scan(retry: true) }
        case .connect(let identifier):
            guard let device = devices.first(where: { String($0.id) == identifier }) else { return }
            guard confirmDiscardingEdits() else { return }
            run("Connecting to the mouse…") { try await self.load(device) }
        case .reload:
            guard let current, confirmDiscardingEdits() else { return }
            run("Reading settings from the mouse…") { try await self.load(current) }
        case .apply:
            run("Backing up settings before applying…") { try await self.apply() }
        case .backup:
            if let destination = chooseSave("M916-PRO-4K Backup.bin", type: .data) {
                run("Reading full settings backup…") {
                    let snapshot = try await self.mouse.backupFlash()
                    try self.saveVerified(WindowsProfile.encode(snapshot.bytes), to: destination)
                    self.state.deviceStatus = "Backup saved"
                }
            }
        case .restore:
            run("Backing up settings before restoring…") {
                let activeProfile: Int?
                do {
                    activeProfile = try await self.backupBeforeFactoryReset()
                } catch {
                    if let current = self.current, !self.state.dirty { try? await self.load(current) }
                    throw error
                }
                self.invalidateImage()
                do {
                    _ = try await self.mouse.resetSettings(activeProfile: activeProfile)
                } catch {
                    if let current = self.current { try? await self.load(current) }
                    throw error
                }
                if let current = self.current { try await self.load(current) }
            }
        case .setProfile(let index):
            run("Switching to Profile \(index + 1)…") {
                self.invalidateImage()
                let image = try await self.mouse.selectProfile(index)
                self.confirmedProfile = index
                self.state.activeProfile = index
                self.show(image)
                self.state.deviceStatus = "Profile \(index + 1) loaded"
            }
        case .importProfile:
            if let source = chooseOpen(type: .data).first {
                run("Opening profile…") {
                    let data = try Self.read(source, max: 65_536)
                    let profile = try ProfileAdapter.importProfile(data, onto: self.image,
                                                                   pollingRates: self.state.pollingRates)
                    self.show(profile, asDraft: true)
                    self.importedProfile = data
                    self.state.deviceStatus = "Profile imported. Apply it to write settings to the mouse."
                }
            }
        case .exportProfile:
            if let destination = chooseSave("M916-PRO-4K.bin", type: .data) {
                run("Exporting Windows profile…") {
                    guard let image = self.image else { throw M916Error.noDevice }
                    let draft = try self.makeDraft(onto: image)
                    let data = try WindowsProfile.encode(draft.bytes)
                    try data.write(to: destination, options: .atomic)
                    self.state.deviceStatus = "Profile exported"
                }
            }
        case .importMacros:
            let sources = chooseOpen(type: .plainText, multiple: true)
            if !sources.isEmpty {
                run("Importing macros…") { try self.importMacros(sources) }
            }
        case .exportMacro(let id):
            if let macro = state.macros.first(where: { $0.id == id }) {
                run("Exporting macro…") { try self.exportMacro(macro) }
            }
        case .pair:
            guard let current, state.canPair, confirmDiscardingEdits() else { return }
            state.waitingForPairing = true
            pairingTask = run("Waiting for the receiver to confirm pairing…") {
                defer {
                    self.state.waitingForPairing = false
                    self.pairingTask = nil
                }
                do {
                    try await self.mouse.connect(current)
                    try await self.mouse.pair()
                } catch is CancellationError {
                    self.invalidateImage()
                    self.waitForMouse()
                    self.state.canSetLongRange = false
                    self.state.deviceStatus = "Stopped waiting. The receiver can still finish pairing."
                    return
                }
                self.state.waitingForPairing = false
                try await self.load(current)
            }
        case .stopPairingWait: break
        case .inputMonitoring:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func monitor() async {
        var initial = true
        while !Task.isCancelled, !quitting {
            await refreshDevices(initial: initial)
            await updateDriverActivity()
            initial = false
            do { try await Task.sleep(for: .seconds(5)) } catch { break }
        }
    }

    private func refreshDevices(initial: Bool) async {
        guard windowVisible, !quitting else { return }
        await runInBackground {
            do {
                let retry = initial && !self.state.loaded && !self.state.dirty && !self.awaitingMouse
                try await self.scan(retry: retry, inBackground: true)
                if !initial, !self.state.busy, let current = self.current, self.state.loaded || self.awaitingMouse {
                    try await self.refreshLink(current)
                }
            } catch {
                if !self.state.busy, initial || self.state.loaded || (error as? M916Error) == .unsupportedMouse
                    || (error as? HIDTransportError) == .accessDenied {
                    self.showError(error)
                }
            }
        }
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        Task { await updateDriverActivity() }
    }

    func prepareToQuit() async {
        quitting = true
        windowVisible = false
        pairingTask?.cancel()
        // Allow settings writes and rollback to finish before macOS terminates the app.
        while state.busy {
            try? await Task.sleep(for: .milliseconds(50))
        }
        saveMacroLibrary()
        await updateDriverActivity()
    }

    private func updateDriverActivity() async {
        await backgroundTask?.value
        let active = windowVisible && !quitting
        guard current != nil, reportedDriverActive != active else { return }
        await runInBackground {
            do {
                try await self.mouse.setDriverActive(active)
                self.reportedDriverActive = active
            } catch {
                // A disconnected receiver will be rediscovered when the window returns.
            }
        }
    }

    // Serialize background HID work without disabling the settings UI.
    private func runInBackground(_ operation: @escaping @MainActor () async -> Void) async {
        guard !state.busy, backgroundTask == nil else { return }
        let task = Task {
            defer { self.backgroundTask = nil }
            await operation()
        }
        backgroundTask = task
        await task.value
    }

    func checkInputMonitoringOnActivation() {
        if state.needsInputMonitoring && CGPreflightListenEventAccess() {
            perform(.rescan)
        }
    }

    private func refreshLink(_ device: HIDDeviceInfo) async throws {
        let live = try await mouse.liveState()
        guard !state.busy else { return }
        if live.online == nil {
            missedLinkReads += 1
        } else {
            missedLinkReads = 0
        }
        if live.online == false || missedLinkReads >= 2 {
            waitForMouse()
            return
        }
        if awaitingMouse, live.online == true {
            if state.dirty && image != nil {
                awaitingMouse = false
                state.loaded = true
                state.canRestore = true
                state.canCalibrate = true
                state.deviceStatus = "Connected through the receiver"
            } else {
                try await load(device)
                return
            }
        }
        if let report = live.battery {
            if state.batteryPercent != report.percentage { state.batteryPercent = report.percentage }
            if state.batteryCharging != report.charging { state.batteryCharging = report.charging }
        }
        if let records = live.performanceRecords, !state.dirty {
            updatePerformance(records)
        }
        if state.loaded, !state.dirty, Date().timeIntervalSince(firmwareDetailsDate) > 30 {
            let status = try await mouse.status()
            guard !state.busy, !state.dirty else { return }
            if let active = status.currentProfile, confirmedProfile != active {
                let updated = try await mouse.readProfile()
                guard !state.busy, !state.dirty else { return }
                applyStatus(status)
                show(updated)
            }
            firmwareDetailsDate = Date()
        }
    }

    private func waitForMouse() {
        awaitingMouse = true
        state.loaded = false
        state.canRestore = false
        state.canCalibrate = false
        state.batteryPercent = nil
        state.batteryCharging = false
        state.deviceStatus = "Mouse offline. Move it to reconnect."
    }

    @discardableResult
    private func run(_ message: String, operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !state.busy else { return nil }
        state.busy = true
        let pending = backgroundTask
        return Task {
            await pending?.value
            state.error = nil
            state.deviceStatus = message
            do { try await operation() }
            catch { showError(error) }
            state.busy = false
            await updateDriverActivity()
        }
    }

    private func scan(retry: Bool, inBackground: Bool = false) async throws {
        let found = await mouse.devices()
        guard !inBackground || !state.busy else { return }
        if devices != found {
            devices = found
            state.devices = found.map {
                DashboardDevice(id: String($0.id), name: "M916 Pro 4K",
                                connection: $0.isWired ? "USB cable" : ($0.is4KReceiver ? "4K receiver" : "2.4 GHz receiver"))
            }
        }
        if let current, !found.contains(current) {
            self.current = nil
            reportedDriverActive = false
            invalidateImage()
            state.selectedDevice = nil
            state.canPair = false
            state.canSetLongRange = false
            state.canCalibrate = false
            state.canRestore = false
            state.batteryPercent = nil
            state.firmware = nil
            state.receiverFirmware = nil
        }
        guard !found.isEmpty else {
            if state.deviceStatus != "Connect the mouse by USB or plug in its wireless receiver." {
                state.deviceStatus = "Connect the mouse by USB or plug in its wireless receiver."
            }
            return
        }
        if let device = current ?? found.first, retry || current == nil {
            try await load(device)
        }
    }

    private func load(_ device: HIDDeviceInfo) async throws {
        invalidateImage()
        current = device
        state.selectedDevice = String(device.id)
        state.receiverFirmware = device.receiverFirmware
        state.canPair = !device.isWired
        state.pollingRates = device.pollingRates
        state.deviceStatus = "Reading settings from the mouse…"
        try await mouse.connect(device)
        reportedDriverActive = true
        state.error = nil
        state.needsInputMonitoring = false
        do {
            let status = try await mouse.status()
            applyStatus(status)
            if status.online == false {
                waitForMouse()
                return
            }
            show(try await mouse.readProfile())
        } catch HIDTransportError.timedOut where !device.isWired {
            waitForMouse()
            return
        }
        state.deviceStatus = device.isWired ? "Connected by USB" : "Connected through the receiver"
        firmwareDetailsDate = Date()
    }

    private func applyStatus(_ status: M916Status) {
        state.batteryPercent = status.battery?.percentage
        state.batteryCharging = status.battery?.charging ?? false
        state.firmware = status.mouseFirmware
        state.receiverFirmware = status.receiverFirmware
        receiverLongRange = status.longRange
        state.canSetLongRange = receiverLongRange != nil
        confirmedProfile = status.currentProfile
        state.activeProfile = status.currentProfile ?? 0
        state.profileOptions = status.currentProfile == nil ? [0] : [0, 1, 2, 3]
    }

    private func show(_ image: M916Profile, asDraft: Bool = false) {
        if !asDraft {
            self.image = image
            importedProfile = nil
        }
        let (profile, macros) = ProfileAdapter.dashboard(from: image, wired: current?.isWired == true,
                                                        library: state.macros)
        var profileWithReceiver = profile
        profileWithReceiver.longRange = receiverLongRange ?? false
        sourceProfile = profileWithReceiver
        sourceMacros = macros
        state.profile = profileWithReceiver
        state.macros = macros
        state.macroEventLimit = 70
        state.loaded = !asDraft || self.image != nil
        state.dirty = asDraft
        state.canRestore = state.loaded
        state.canCalibrate = state.loaded
    }

    private func updatePerformance(_ records: [UInt8]) {
        guard var image, records.count == 6, image.bytes.prefix(6) != records[...] else { return }
        image.replace(at: 0, with: records)
        self.image = image
        if let rateCode = image.record(at: 0, count: 1)?.first,
           let rate = M916Profile.rates.first(where: { $0.value == rateCode })?.key {
            state.profile.pollingRate = rate
        }
        if let count = image.record(at: 2, count: 1)?.first, (1...5).contains(count) {
            state.profile.stageCount = Int(count)
        }
        if let stage = image.record(at: 4, count: 1)?.first, Int(stage) < state.profile.stageCount {
            state.profile.activeStage = Int(stage)
        }
        sourceProfile = state.profile
    }

    private func invalidateImage() {
        awaitingMouse = false
        missedLinkReads = 0
        image = nil
        importedProfile = nil
        state.loaded = false
        state.dirty = false
        state.canRestore = false
        state.canCalibrate = false
    }

    private func makeDraft(onto original: M916Profile) throws -> M916Profile {
        var base = original
        if let importedProfile {
            base = try ProfileAdapter.importProfile(importedProfile, onto: original, pollingRates: state.pollingRates)
        }
        if !DashboardAssignment.hasLeftClick(in: state.profile.bindings) {
            throw M916Error.invalidSettings("Assign Left Click to at least one of the five mouse buttons.")
        }
        if !state.pollingRates.contains(state.profile.pollingRate), state.profile.pollingRate != sourceProfile.pollingRate {
            throw M916Error.invalidSettings("The selected connection does not support that polling rate.")
        }
        return try ProfileAdapter.draft(state.profile, comparedTo: sourceProfile, macros: state.macros,
                                        oldMacros: sourceMacros, original: base)
    }

    private func apply() async throws {
        guard state.loaded, let baseline = image else { throw M916Error.noDevice }
        _ = try makeDraft(onto: baseline)
        let original = try await automaticBackup()
        try verifyCurrentSettings(original, against: baseline)
        let draft = try makeDraft(onto: original)
        state.deviceStatus = "Writing and verifying settings…"
        var receiverChanges = M916ReceiverChanges()
        if let receiverLongRange, state.profile.longRange != receiverLongRange {
            receiverChanges.range = (receiverLongRange, state.profile.longRange)
        }
        do {
            _ = try await mouse.apply(draft, comparedTo: original, activeProfile: confirmedProfile,
                                      receiverChanges: receiverChanges)
            if let range = receiverChanges.range { receiverLongRange = range.enabled }
        } catch {
            state.loaded = false
            state.canRestore = false
            state.canCalibrate = false
            throw error
        }
        show(draft)
        state.deviceStatus = "Settings saved and verified"
    }

    private func verifyCurrentSettings(_ current: M916Profile, against old: M916Profile) throws {
        let config = 0..<M916Profile.configSize
        guard current.bytes[config] == old.bytes[config] else { throw M916Error.verifyFailed(0) }
        for slot in 0..<M916Profile.slots {
            guard current.macro(at: slot) == old.macro(at: slot),
                  current.shortcut(at: slot) == old.shortcut(at: slot) else {
                throw M916Error.verifyFailed(M916Profile.macroAddress(slot))
            }
        }
    }

    private func automaticBackup() async throws -> M916Profile {
        let directory = try backupDirectory()
        let name = "M916-\(current?.productID.formatted(.number.grouping(.never)) ?? "unknown")-\(UUID()).flash"
        let status = try await mouse.status()
        let snapshot = try await mouse.backupFlash(activeProfile: status.currentProfile)
        try saveBackup(snapshot, status: status, to: directory.appending(path: name))
        return snapshot
    }

    private func backupBeforeFactoryReset() async throws -> Int? {
        let status = try await mouse.status()
        if let confirmedProfile, status.currentProfile != confirmedProfile { throw M916Error.profileMismatch }
        let directory = try makeFactoryBackupDirectory()

        if let activeProfile = status.currentProfile {
            let snapshots = try await mouse.backupProfiles(activeProfile: activeProfile)
            try saveProfileBackups(snapshots, status: status, in: directory)
        } else {
            let snapshot = try await mouse.backupFlash()
            try saveBackup(snapshot, status: status, to: directory.appending(path: "Mouse Settings.flash"))
        }
        return status.currentProfile
    }

    private func makeFactoryBackupDirectory() throws -> URL {
        let directory = try backupDirectory().appending(path: "Before Factory Reset \(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func saveProfileBackups(_ snapshots: [Int: M916Profile], status: M916Status, in directory: URL) throws {
        for index in 0..<4 {
            guard let snapshot = snapshots[index] else { throw M916Error.profileMismatch }
            var profileStatus = status
            profileStatus.currentProfile = index
            try saveBackup(snapshot, status: profileStatus, to: directory.appending(path: "Profile \(index + 1).flash"))
        }
    }

    private func saveBackup(_ snapshot: M916Profile, status: M916Status, to destination: URL) throws {
        struct BackupMetadata: Encodable {
            var productID: UInt16?
            var savedAt: Date
            var receiverAndMouseStatus: M916Status
        }
        try saveVerified(Data(snapshot.bytes), to: destination)
        try saveVerified(WindowsProfile.encode(snapshot.bytes), to: destination.deletingPathExtension().appendingPathExtension("bin"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = BackupMetadata(productID: current?.productID, savedAt: Date(), receiverAndMouseStatus: status)
        try saveVerified(encoder.encode(metadata), to: destination.deletingPathExtension().appendingPathExtension("json"))
    }

    private func backupDirectory() throws -> URL {
        let directory = try appDirectory(create: true).appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func appDirectory(create: Bool = false) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: create)
        let directory = support.appending(path: "M916 Control", directoryHint: .isDirectory)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    private func saveVerified(_ data: Data, to destination: URL) throws {
        try data.write(to: destination, options: .atomic)
        guard try Data(contentsOf: destination) == data else {
            throw M916Error.invalidSettings("The backup could not be verified. The mouse settings were left intact.")
        }
    }

    private func importMacros(_ urls: [URL]) throws {
        var names = Set(state.macros.map { Data($0.name.utf8) })
        var imported: [DashboardMacro] = []
        for url in urls {
            let macro = try WindowsMacroFile.decode(Self.read(url, max: 65_536))
            guard names.insert(Data(macro.name.utf8)).inserted else {
                throw M916Error.invalidSettings("A macro named “\(macro.name)” already exists.")
            }
            imported.append(ProfileAdapter.dashboardMacro(macro))
        }
        state.editMacroLibrary(state.macros + imported)
        state.deviceStatus = "Macros imported"
    }

    private func exportMacro(_ macro: DashboardMacro) throws {
        guard let url = chooseSave(safeFilename(macro.name) + ".txt", type: .plainText) else { return }
        try WindowsMacroFile.encode(ProfileAdapter.wireMacro(macro)).write(to: url, options: .atomic)
        state.deviceStatus = "Macro exported"
    }

    private func chooseOpen(type: UTType, multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type]
        panel.allowsMultipleSelection = multiple
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func chooseSave(_ name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if type != .data { panel.allowedContentTypes = [type] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func safeFilename(_ name: String) -> String {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return safe.isEmpty || safe == "." || safe == ".." ? "Macro" : safe
    }

    private static func read(_ url: URL, max: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: max + 1) ?? Data()
        guard data.count <= max else { throw M916Error.invalidSettings("The selected file is too large.") }
        return data
    }

    private func confirmDiscardingEdits() -> Bool {
        guard state.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unapplied settings?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showError(_ error: Error) {
        state.error = error.localizedDescription
        state.deviceStatus = "Action needs attention"
        if (error as? M916Error) == .unsupportedMouse {
            invalidateImage()
            state.canSetLongRange = false
            state.batteryPercent = nil
            state.batteryCharging = false
            state.firmware = nil
        }
        if (error as? HIDTransportError) == .accessDenied {
            state.needsInputMonitoring = true
        }
    }
}
