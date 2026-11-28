import Foundation

public struct M916Report: Equatable, Sendable {
    public let command: UInt8
    public let address: Int
    public let payload: [UInt8]

    public init(command: UInt8, address: Int = 0, payload: [UInt8] = []) {
        precondition((0...0xffff).contains(address) && payload.count <= 10)
        self.command = command
        self.address = address
        self.payload = payload
    }

    public var bytes: [UInt8] {
        var data: [UInt8] = [0x08, command, 0, UInt8(address >> 8),
                             UInt8(truncatingIfNeeded: address), UInt8(payload.count)]
        data += payload + Array(repeating: 0, count: 10 - payload.count)
        return data + [M916Profile.checksum(data)]
    }

    public init?(bytes: [UInt8]) {
        guard bytes.count == 17, bytes[0] == 0x08, bytes[5] <= 10,
              M916Profile.checksum(bytes.prefix(16)) == bytes[16] else { return nil }
        command = bytes[1]
        address = Int(bytes[3]) << 8 | Int(bytes[4])
        payload = Array(bytes[6..<(6 + Int(bytes[5]))])
    }

    static func receiverPairing(cid: UInt8) -> [UInt8] {
        var report = M916Report(command: 0x05, payload: [0, 0]).bytes
        // The original EnterDonglePairOnlyCid packet stores CID after the two-byte payload.
        report[8] = cid
        report[16] = M916Profile.checksum(report.prefix(16))
        return report
    }
}

public struct M916Battery: Codable, Equatable, Sendable {
    public let percentage: Int
    public let charging: Bool
}

public struct M916Status: Codable, Sendable {
    public var online: Bool?
    public var battery: M916Battery?
    public var mouseFirmware: String?
    public var receiverFirmware: String?
    public var receiverControllerFirmware: String?
    public var receiverLight: [UInt8]?
    public var longRange: Bool?
    public var currentProfile: Int?
}

public struct M916LiveState: Sendable {
    public let online: Bool?
    public let battery: M916Battery?
    public let performanceRecords: [UInt8]?
}

public struct M916ReceiverChanges: Sendable {
    public var indicator: (original: [UInt8], mode: UInt8)?
    public var range: (original: Bool, enabled: Bool)?

    public init(indicator: (original: [UInt8], mode: UInt8)? = nil,
                range: (original: Bool, enabled: Bool)? = nil) {
        self.indicator = indicator
        self.range = range
    }
}

struct M916Write: Equatable, Sendable {
    let address: Int
    let bytes: [UInt8]
}

enum M916WritePlan {
    static func changes(from original: M916Profile, to draft: M916Profile) -> [M916Write] {
        var records: [Range<Int>] = []
        for slot in 0..<M916Profile.slots {
            let shortcut = M916Profile.shortcutAddress(slot)
            let shortcuts = Int(draft.bytes[shortcut])
            let shortcutLength = shortcuts == 0 || (2...6).contains(shortcuts) ? 2 + shortcuts * 3 : 1
            records.append(shortcut..<(shortcut + shortcutLength))

            let macro = M916Profile.macroAddress(slot)
            let events = Int(draft.bytes[macro + 31])
            let macroLength = draft.bytes[macro] <= 30 && events <= 70
                ? 33 + events * 5 : 32
            records.append(macro..<(macro + macroLength))
        }

        for offset in M916Profile.mouseConfigOffsets + M916Profile.dpiLEDOffsets {
            records.append(offset..<(offset + 2))
        }
        for offset in stride(from: 0x0c, to: 0x4c, by: 4) {
            records.append(offset..<(offset + 4))
        }
        for offset in stride(from: 0x60, to: 0xa0, by: 4) {
            records.append(offset..<(offset + 4))
        }
        records.append(0xa0..<0xa7)
        records.append(0xa7..<0xa9)

        return records.flatMap { record -> [M916Write] in
            guard original.bytes[record] != draft.bytes[record] else { return [] }
            return stride(from: record.lowerBound, to: record.upperBound, by: 10).compactMap { offset in
                let chunk = offset..<min(offset + 10, record.upperBound)
                guard record.count <= 10 || original.bytes[chunk] != draft.bytes[chunk] else { return nil }
                return M916Write(address: offset, bytes: Array(draft.bytes[chunk]))
            }
        }
    }
}

public actor M916Mouse {
    private static let companyID: UInt8 = 0x17
    private static let modelID: UInt8 = 0x06
    private let io: any M916ReportTransport
    private var connected: HIDDeviceInfo?
    private var inProgress = false

    public init() { io = HIDTransport() }

    init(transport: any M916ReportTransport) { io = transport }

    public func devices() async -> [HIDDeviceInfo] { await io.devices() }

    public func connect(_ info: HIDDeviceInfo) async throws {
        try begin()
        defer { inProgress = false }
        try await io.connect(to: info)
        connected = info
        try await heartbeat()
    }

    public func setDriverActive(_ active: Bool) async throws {
        try begin()
        defer { inProgress = false }
        try await sendDriverStatus(active)
    }

    public func readProfile() async throws -> M916Profile {
        try begin()
        defer { inProgress = false }
        return try await readImage()
    }

    public func backupFlash(activeProfile: Int? = nil,
                            progress: @Sendable (Int) -> Void = { _ in }) async throws -> M916Profile {
        try begin()
        defer { inProgress = false }
        try await requireMouseIdentity()
        try await requireCurrentProfile(activeProfile)
        let snapshot = try await readFullConfiguration(progress: progress)
        try await requireCurrentProfile(activeProfile)
        return snapshot
    }

    public func backupProfiles(activeProfile: Int) async throws -> [Int: M916Profile] {
        try begin()
        defer { inProgress = false }
        try await requireMouseIdentity()
        try await requireCurrentProfile(activeProfile)

        var snapshots = [activeProfile: try await readFullConfiguration()]
        try await requireCurrentProfile(activeProfile)
        do {
            for index in 0..<4 where index != activeProfile {
                try await switchProfile(to: index)
                snapshots[index] = try await readFullConfiguration()
                try await requireCurrentProfile(index)
            }
        } catch {
            let backupError = error
            try await restoreProfileSelection(activeProfile)
            throw backupError
        }
        try await restoreProfileSelection(activeProfile)
        return snapshots
    }

    private func restoreProfileSelection(_ index: Int) async throws {
        // Restore the selection even if the caller cancelled while reading another profile.
        try await Task.detached { try await self.switchProfile(to: index) }.value
    }

    private func readFullConfiguration(progress: @Sendable (Int) -> Void = { _ in }) async throws -> M916Profile {
        var bytes: [UInt8] = []
        while bytes.count < M916Profile.size {
            try await heartbeat()
            let length = min(200, M916Profile.size - bytes.count)
            let block = try await read(at: bytes.count, count: length)
            bytes += block
            progress(bytes.count)
        }
        return try M916Profile(bytes: bytes)
    }

    public func status() async throws -> M916Status {
        try begin()
        defer { inProgress = false }
        try await heartbeat()
        var status = M916Status()
        status.receiverFirmware = connected?.receiverFirmware
        status.online = await mouseOnline()
        guard status.online != false else { return status }
        try await requireMouseIdentity()
        status.online = true
        if let data = try? await request(0x04), data.count >= 2, data[0] <= 100 {
            status.battery = M916Battery(percentage: Int(data[0]), charging: data[1] != 0)
        }
        if let profile = try? await request(0x0e), profile.count == 1, profile[0] < 4 {
            status.currentProfile = Int(profile[0])
        }
        if let data = try? await request(0x12), data.count >= 2 {
            status.mouseFirmware = Self.version(data)
        }
        if connected?.isWired == false,
           let data = try? await request(0x17), let value = data.first {
            status.longRange = value != 0
        }
        if connected?.is4KReceiver == true {
            if let data = try? await request(0x15), data.count == 10, (1...3).contains(data[0]) {
                status.receiverLight = data
            }
            if let data = try? await request(0xb3), data.count >= 2 {
                status.receiverControllerFirmware = Self.version(data)
            }
        }
        return status
    }

    public func liveState() async throws -> M916LiveState {
        try begin()
        defer { inProgress = false }
        try await heartbeat()
        let online = await mouseOnline()
        if online == false {
            return M916LiveState(online: false, battery: nil, performanceRecords: nil)
        }
        do {
            try await requireMouseIdentity()
        } catch HIDTransportError.timedOut where connected?.isWired == false {
            return M916LiveState(online: nil, battery: nil, performanceRecords: nil)
        }
        var battery: M916Battery?
        if let data = try? await request(0x04), data.count >= 2, data[0] <= 100 {
            battery = M916Battery(percentage: Int(data[0]), charging: data[1] != 0)
        }
        let records = try? await request(0x08, payload: Array(repeating: 0, count: 6), expectedLength: 6)
        return M916LiveState(online: true, battery: battery, performanceRecords: records)
    }

    private func mouseOnline() async -> Bool? {
        if connected?.isWired == true { return true }
        guard let response = try? await request(0x03), let status = response.first else { return nil }
        return status != 0
    }

    private func requireMouseIdentity() async throws {
        let nonce = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
        let payload = nonce + [0, 0, 0, 0]
        let identity: (company: UInt8, model: UInt8)
        do {
            identity = try await readMouseIdentity(payload)
        } catch HIDTransportError.timedOut {
            try await heartbeat()
            identity = try await readMouseIdentity(payload)
        }
        guard identity.company == Self.companyID, identity.model == Self.modelID else {
            throw M916Error.unsupportedMouse
        }
    }

    private func readMouseIdentity(_ payload: [UInt8]) async throws -> (company: UInt8, model: UInt8) {
        let reply = try await request(0x01, payload: payload)
        guard reply.count >= 7 else { throw M916Error.invalidReply(0x01) }
        guard reply[4] != 0 || reply[5] != 0 else { throw HIDTransportError.timedOut }
        return (reply[4], reply[5])
    }

    public func apply(_ draft: M916Profile, comparedTo original: M916Profile,
                      activeProfile: Int?) async throws {
        _ = try await apply(draft, comparedTo: original, activeProfile: activeProfile, receiverChanges: .init())
    }

    public func apply(_ draft: M916Profile, comparedTo original: M916Profile,
                      activeProfile: Int?, receiverChanges: M916ReceiverChanges) async throws -> [UInt8]? {
        try begin()
        defer { inProgress = false }
        try await checkReceiverBaseline(receiverChanges)
        let writes = M916WritePlan.changes(from: original, to: draft)
        try await programSettings(writes, from: original, activeProfile: activeProfile)

        var receiverWrites: [ReceiverWrite] = []
        do {
            var indicatorResult: [UInt8]?
            if let indicator = receiverChanges.indicator {
                try await requireReceiverIndicator(indicator.original)
                receiverWrites.append(.indicator(original: indicator.original, mode: indicator.mode, readback: nil))
                let effective = try await writeReceiverLightMode(indicator.mode)
                receiverWrites[receiverWrites.count - 1] = .indicator(original: indicator.original,
                                                                      mode: indicator.mode, readback: effective)
                indicatorResult = effective
            }
            if let range = receiverChanges.range {
                try await requireReceiverRange(range.original)
                receiverWrites.append(.range(original: range.original))
                try await writeLongRange(range.enabled)
            }
            return indicatorResult
        } catch {
            let attempted = receiverWrites
            let receiverRestored = await Task.detached { await self.restoreReceiverWrites(attempted) }.value
            let profileRestored = await restoreIfUnchanged(writes, from: original, activeProfile: activeProfile)
            guard receiverRestored, profileRestored else { throw M916Error.rollbackIncomplete }
            throw error
        }
    }

    private enum ReceiverWrite: Sendable {
        case indicator(original: [UInt8], mode: UInt8, readback: [UInt8]?)
        case range(original: Bool)
    }

    private func checkReceiverBaseline(_ changes: M916ReceiverChanges) async throws {
        if let indicator = changes.indicator {
            try require4KReceiver()
            guard (1...3).contains(indicator.mode) else {
                throw M916Error.invalidSettings("Invalid receiver lighting mode.")
            }
            try await requireReceiverIndicator(indicator.original)
        }
        if let range = changes.range {
            try requireWirelessReceiver()
            try await requireReceiverRange(range.original)
        }
    }

    private func requireReceiverIndicator(_ original: [UInt8]) async throws {
        guard try await request(0x15, expectedLength: 10) == original else {
            throw M916Error.receiverSettingsChanged
        }
    }

    private func requireReceiverRange(_ original: Bool) async throws {
        guard let value = try await request(0x17).first, (value != 0) == original else {
            throw M916Error.receiverSettingsChanged
        }
    }

    private func restoreReceiverWrites(_ writes: [ReceiverWrite]) async -> Bool {
        var complete = true
        for write in writes.reversed() {
            do {
                switch write {
                case let .indicator(original, mode, readback):
                    let current = try await request(0x15, expectedLength: 10)
                    if current == original { continue }
                    guard readback.map({ $0 == current }) ?? (current.first == mode),
                          try await writeReceiverLight(original) == original else {
                        complete = false
                        continue
                    }
                case let .range(original):
                    guard let current = try await request(0x17).first else {
                        complete = false
                        continue
                    }
                    if (current != 0) != original { try await writeLongRange(original) }
                }
            } catch {
                complete = false
            }
        }
        return complete
    }

    private func programSettings(_ writes: [M916Write], from original: M916Profile,
                                 activeProfile: Int?) async throws {
        try await heartbeat()
        try await requireMouseIdentity()
        try await requireCurrentProfile(activeProfile)

        // Commit referenced slots first. Settings include their complete checksum record.
        for write in writes {
            try Task.checkCancellation()
            let old = Array(original.bytes[write.address..<(write.address + write.bytes.count)])
            guard try await read(at: write.address, count: write.bytes.count) == old else {
                throw M916Error.verifyFailed(write.address)
            }
        }
        guard !writes.isEmpty else { return }
        var attempted = [M916Write]()
        do {
            for write in writes {
                try Task.checkCancellation()
                attempted.append(write)
                try await writeAndVerify(write.bytes, at: write.address)
            }
            try await requireCurrentProfile(activeProfile)
            try await Task.sleep(for: .milliseconds(150))
            for write in writes {
                guard try await read(at: write.address, count: write.bytes.count) == write.bytes else {
                    throw M916Error.verifyFailed(write.address)
                }
            }
        } catch {
            guard await restoreIfUnchanged(attempted, from: original, activeProfile: activeProfile) else {
                throw M916Error.rollbackIncomplete
            }
            throw error
        }
    }

    private func restoreIfUnchanged(_ attempted: [M916Write], from original: M916Profile,
                                    activeProfile: Int?) async -> Bool {
        guard !attempted.isEmpty else { return true }
        // A cancelled Apply still has to restore anything it already wrote.
        return await Task.detached {
            await self.restoreAfterInterruption(attempted, from: original, activeProfile: activeProfile)
        }.value
    }

    private func restoreAfterInterruption(_ attempted: [M916Write], from original: M916Profile,
                                          activeProfile: Int?) async -> Bool {
        let first = await restoreWrites(attempted, from: original, activeProfile: activeProfile)
        if first.complete { return true }
        guard first.interrupted, let activeProfile, let device = connected,
              await io.devices().contains(device) else { return false }
        do {
            try await io.connect(to: device)
        } catch {
            return false
        }
        return await restoreWrites(attempted, from: original, activeProfile: activeProfile).complete
    }

    private func restoreWrites(_ attempted: [M916Write], from original: M916Profile,
                               activeProfile: Int?) async -> (complete: Bool, interrupted: Bool) {
        try? await heartbeat()
        do {
            try await requireMouseIdentity()
        } catch {
            return (false, Self.isTransportInterruption(error))
        }
        var complete = true
        var interrupted = false
        for write in attempted.reversed() {
            do {
                do {
                    try await restoreWrite(write, from: original, activeProfile: activeProfile)
                } catch HIDTransportError.timedOut {
                    try await heartbeat()
                    try await restoreWrite(write, from: original, activeProfile: activeProfile)
                }
            } catch {
                complete = false
                interrupted = interrupted || Self.isTransportInterruption(error)
            }
        }
        return (complete, interrupted)
    }

    private static func isTransportInterruption(_ error: Error) -> Bool {
        guard let error = error as? HIDTransportError else { return false }
        return error == .timedOut || error == .disconnected || error == .unavailable
    }

    private func restoreWrite(_ write: M916Write, from original: M916Profile,
                              activeProfile: Int?) async throws {
        try await requireCurrentProfile(activeProfile)
        let previous = Array(original.bytes[write.address..<(write.address + write.bytes.count)])
        let current = try await read(at: write.address, count: write.bytes.count)
        if current == write.bytes {
            try await writeAndVerify(previous, at: write.address)
        } else if current != previous {
            // Preserve a change from another controller or profile.
            throw M916Error.verifyFailed(write.address)
        }
    }

    private func requireCurrentProfile(_ expected: Int?) async throws {
        guard let expected else { return }
        guard (0..<4).contains(expected),
              try await request(0x0e).first == UInt8(expected) else {
            throw M916Error.profileMismatch
        }
    }

    public func selectProfile(_ index: Int) async throws -> M916Profile {
        try begin()
        defer { inProgress = false }
        try await switchProfile(to: index)
        return try await readImage()
    }

    private func switchProfile(to index: Int) async throws {
        guard (0..<4).contains(index) else { throw M916Error.profileMismatch }
        try await requireMouseIdentity()
        try await send(0x0f, payload: [UInt8(index)])
        try await Task.sleep(for: .milliseconds(300))
        try await requireCurrentProfile(index)
    }

    public func resetSettings(activeProfile: Int? = nil) async throws -> M916Profile {
        try begin()
        defer { inProgress = false }
        try await requireMouseIdentity()
        try await requireCurrentProfile(activeProfile)
        _ = try await request(0x09, timeout: 3)
        // The installed M916-PRO-4K configuration sets Advanced=1,-1.
        // After a reset reply, Windows enables long range and leaves the LED mode alone.
        if connected?.isWired == false {
            try await writeLongRange(true)
        }
        return try await readImage()
    }

    private func writeReceiverLightMode(_ mode: UInt8) async throws -> [UInt8] {
        // Windows initializes the whole indicator structure and sets only its mode field.
        let result = try await writeReceiverLight([mode] + Array(repeating: 0, count: 9))
        guard result.first == mode else { throw M916Error.invalidReply(0x15) }
        return result
    }

    private func writeReceiverLight(_ values: [UInt8]) async throws -> [UInt8] {
        try require4KReceiver()
        guard values.count == 10, (1...3).contains(values[0]) else {
            throw M916Error.invalidSettings("Invalid receiver lighting mode.")
        }
        try await send(0x14, payload: values)
        try await Task.sleep(for: .milliseconds(125))
        return try await request(0x15, expectedLength: 10)
    }

    private func writeLongRange(_ enabled: Bool) async throws {
        try await send(0x16, payload: [enabled ? 1 : 0] + Array(repeating: 0, count: 9))
        try await Task.sleep(for: .milliseconds(125))
        guard try await request(0x17).first == (enabled ? 1 : 0) else {
            throw M916Error.invalidReply(0x17)
        }
    }

    public func pair() async throws {
        try await pair(pollEvery: .seconds(1))
    }

    func pair(pollEvery interval: Duration) async throws {
        try begin()
        defer { inProgress = false }
        guard connected?.isWired == false else { throw M916Error.noDevice }
        try await io.sendOutput(M916Report.receiverPairing(cid: Self.companyID))
        while true {
            try await Task.sleep(for: interval)
            do {
                let result = try await request(0x06).first
                try Task.checkCancellation()
                switch result {
                case 2: return
                case 3: throw M916Error.pairingFailed
                default: break
                }
            } catch HIDTransportError.timedOut {
                continue
            }
        }
    }

    private func begin() throws {
        guard !inProgress else { throw M916Error.busy }
        inProgress = true
    }

    private func require4KReceiver() throws {
        guard connected?.is4KReceiver == true else {
            throw M916Error.invalidSettings("Connect the 4K receiver to change this setting.")
        }
    }

    private func requireWirelessReceiver() throws {
        guard connected?.isWired == false else {
            throw M916Error.invalidSettings("Connect a wireless receiver to change long-range mode.")
        }
    }

    private func heartbeat() async throws { try await sendDriverStatus(true) }

    private func sendDriverStatus(_ active: Bool) async throws {
        try await send(0x02, payload: [active ? 1 : 0])
    }

    private func send(_ command: UInt8, payload: [UInt8] = []) async throws {
        guard connected != nil else { throw M916Error.noDevice }
        try await io.sendOutput(M916Report(command: command, payload: payload).bytes)
    }

    private func request(_ command: UInt8, address: Int = 0, payload: [UInt8] = [],
                         expectedLength: Int? = nil, allowWriteStatus: Bool = false,
                         timeout: TimeInterval = 0.45) async throws -> [UInt8] {
        guard connected != nil else { throw M916Error.noDevice }
        let packet = M916Report(command: command, address: address, payload: payload)
        let response = try await io.exchangeOutput(packet.bytes, responseID: 0x08, matching: { bytes in
            guard let result = M916Report(bytes: bytes),
                  result.command == command || (allowWriteStatus && result.command == 0),
                  result.address == address else { return false }
            return expectedLength == nil || result.payload.count == expectedLength
        }, timeout: timeout)
        guard let result = M916Report(bytes: response) else { throw M916Error.invalidReply(command) }
        return result.payload
    }

    private func read(at address: Int, count: Int) async throws -> [UInt8] {
        var result: [UInt8] = []
        while result.count < count {
            try Task.checkCancellation()
            let length = min(10, count - result.count)
            let packetAddress = address + result.count
            let zeros = Array(repeating: UInt8(0), count: length)
            let bytes: [UInt8]
            do {
                bytes = try await request(0x08, address: packetAddress, payload: zeros, expectedLength: length)
            } catch HIDTransportError.timedOut {
                try await heartbeat()
                bytes = try await request(0x08, address: packetAddress, payload: zeros, expectedLength: length)
            }
            result += bytes
        }
        return result
    }

    private func readImage() async throws -> M916Profile {
        try await heartbeat()
        try await requireMouseIdentity()
        var image = M916Profile()
        let config = try await read(at: 0, count: M916Profile.configSize)
        image.replace(at: 0, with: config)
        for slot in 0..<M916Profile.slots {
            let shortcut = M916Profile.shortcutAddress(slot)
            let header = try await read(at: shortcut, count: 1)
            image.replace(at: shortcut, with: header)
            if let count = header.first, (2...6).contains(count) {
                image.replace(at: shortcut + 1, with: try await read(at: shortcut + 1, count: Int(count) * 3 + 1))
            }
            let macro = M916Profile.macroAddress(slot)
            let nameLength = try await read(at: macro, count: 1)
            image.replace(at: macro, with: nameLength)
            if let length = nameLength.first, (1...30).contains(length) {
                let rest = try await read(at: macro + 1, count: 31)
                image.replace(at: macro + 1, with: rest)
                if let count = rest.last, (2...70).contains(count) {
                    image.replace(at: macro + 32, with: try await read(at: macro + 32, count: Int(count) * 5 + 1))
                }
            }
            if slot % 4 == 3 { try await heartbeat() }
        }
        return image
    }

    private func writeAndVerify(_ bytes: [UInt8], at address: Int) async throws {
        for _ in 0..<3 {
            try Task.checkCancellation()
            do {
                _ = try await request(0x07, address: address, payload: bytes, allowWriteStatus: true)
            } catch HIDTransportError.timedOut {
                // A late acknowledgement can coexist with a successful write.
            }
            if try await read(at: address, count: bytes.count) == bytes { return }
        }
        throw M916Error.verifyFailed(address)
    }

    private static func version(_ bytes: [UInt8]) -> String? {
        guard bytes[0] != 0 || bytes[1] != 0 else { return nil }
        return String(format: "%x.%02x", bytes[0], bytes[1])
    }
}
