import Foundation
import IOKit
import IOKit.hid

public struct HIDDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: UInt64
    public let productID: UInt16
    public let locationID: UInt32?
    public let usbVersionNumber: UInt16?

    init(id: UInt64, productID: UInt16, locationID: UInt32?, usbVersionNumber: UInt16? = nil) {
        self.id = id
        self.productID = productID
        self.locationID = locationID
        self.usbVersionNumber = usbVersionNumber
    }

    public var isWired: Bool { productID == 0xF54D }
    public var is4KReceiver: Bool { productID == 0xF54F }
    public var pollingRates: [Int] {
        is4KReceiver ? [125, 250, 500, 1000, 2000, 4000] : [125, 250, 500, 1000]
    }
    public var name: String { isWired ? "M916 PRO 4K · USB" : "M916 PRO 4K · Receiver" }
    public var receiverFirmware: String? {
        guard !isWired, let version = usbVersionNumber, version != 0 else { return nil }
        return String(format: "%x.%02x", version >> 8, version & 0xff)
    }
}

public enum HIDTransportError: LocalizedError, Equatable, Sendable {
    case unavailable
    case disconnected
    case accessDenied
    case invalidReport
    case timedOut
    case io(operation: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "The selected mouse or receiver is no longer available."
        case .disconnected:
            "The mouse or receiver is disconnected."
        case .accessDenied:
            "macOS denied access to the mouse configuration interface. Allow Input Monitoring for this app in System Settings, then reopen it."
        case .invalidReport:
            "The HID report has an unexpected format."
        case .timedOut:
            "The mouse did not answer. If you are using the receiver, wake the mouse and try again."
        case let .io(operation, code):
            String(format: "%@ failed (IOKit 0x%08X).", operation, UInt32(bitPattern: code))
        }
    }
}

protocol M916ReportTransport: Sendable {
    func devices() async -> [HIDDeviceInfo]
    func connect(to info: HIDDeviceInfo) async throws
    func sendOutput(_ report: [UInt8]) async throws
    func exchangeOutput(
        _ report: [UInt8], responseID: UInt8,
        matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval
    ) async throws -> [UInt8]
}

/// Owns the USB configuration interface. All control transfers and response waits are
/// serialized on an I/O queue, separate from both the UI and the input callback queue.
public final class HIDTransport: M916ReportTransport, @unchecked Sendable {
    private static let vendorID = 0x3554
    private static let productIDs = [0xF54D, 0xF54C, 0xF54F]
    private static let reportID: UInt8 = 0x08
    private static let reportLength = 17

    private let ioQueue = DispatchQueue(label: "m916.hid.io", qos: .userInitiated)
    private let inputQueue = DispatchQueue(label: "m916.hid.input", qos: .userInitiated)
    // Only accessed on ioQueue, except in deinit after pending operations release self.
    private var connection: HIDConnection?

    public init() {}

    public func devices() async -> [HIDDeviceInfo] {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: Self.findDevices().map(\.info))
            }
        }
    }

    public func connect(to info: HIDDeviceInfo) async throws {
        try await perform {
            if let connection = self.connection, connection.info == info, !connection.inbox.isRemoved {
                return
            }
            self.connection = nil
            guard let match = Self.findDevices().first(where: { $0.info == info }) else {
                throw HIDTransportError.unavailable
            }
            let service = IOHIDDeviceGetService(match.device)
            guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
                throw HIDTransportError.unavailable
            }
            self.connection = try HIDConnection(
                info: info, device: device, callbackQueue: self.inputQueue
            )
        }
    }

    public func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async {
                self.connection = nil
                continuation.resume()
            }
        }
    }

    public func sendOutput(_ report: [UInt8]) async throws {
        try await perform {
            try self.send(report, as: kIOHIDReportTypeOutput, through: self.activeConnection())
        }
    }

    public func sendFeature(_ report: [UInt8]) async throws {
        try await perform {
            try self.send(report, as: kIOHIDReportTypeFeature, through: self.activeConnection())
        }
    }

    /// The matcher sees the complete input report, including its ID byte.
    public func exchangeOutput(
        _ report: [UInt8], responseID: UInt8 = 0x08,
        matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval = 1
    ) async throws -> [UInt8] {
        try await exchange(report, asFeature: false, responseID: responseID,
                           matching: matching, timeout: timeout)
    }

    public func exchangeFeature(
        _ report: [UInt8], responseID: UInt8 = 0x08,
        matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval = 1
    ) async throws -> [UInt8] {
        try await exchange(report, asFeature: true, responseID: responseID,
                           matching: matching, timeout: timeout)
    }

    private func exchange(
        _ report: [UInt8], asFeature: Bool, responseID: UInt8,
        matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval
    ) async throws -> [UInt8] {
        guard responseID == Self.reportID, timeout.isFinite, (0.001...10).contains(timeout) else {
            throw HIDTransportError.invalidReport
        }

        return try await perform {
            let connection = try self.activeConnection()
            let signal = try connection.inbox.expect(id: responseID, matching: matching)
            defer { connection.inbox.clearExpectation() }
            try self.send(report, as: asFeature ? kIOHIDReportTypeFeature : kIOHIDReportTypeOutput,
                          through: connection)
            let wait = signal.wait(timeout: .now() + timeout)
            return try connection.inbox.response(timedOut: wait == .timedOut)
        }
    }

    private func perform<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                continuation.resume(with: Result(catching: operation))
            }
        }
    }

    private func activeConnection() throws -> HIDConnection {
        guard let connection, !connection.inbox.isRemoved else {
            self.connection = nil
            throw HIDTransportError.disconnected
        }
        return connection
    }

    private func send(
        _ report: [UInt8], as type: IOHIDReportType, through connection: HIDConnection
    ) throws {
        guard report.count == Self.reportLength, report.first == Self.reportID else {
            throw HIDTransportError.invalidReport
        }

        let result = report.withUnsafeBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(connection.device, type, Int(Self.reportID), base, bytes.count)
        }
        try Self.check(result, operation: "Send HID report")
    }

    fileprivate static func check(_ result: IOReturn, operation: String) throws {
        if result == kIOReturnNoDevice || result == kIOReturnNotAttached {
            throw HIDTransportError.disconnected
        }
        if result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged {
            throw HIDTransportError.accessDenied
        }
        guard result == kIOReturnSuccess else {
            throw HIDTransportError.io(operation: operation, code: result)
        }
    }

    private static func findDevices() -> [(info: HIDDeviceInfo, device: IOHIDDevice)] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let criteria = productIDs.map { productID in
            [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, criteria as CFArray)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return []
        }

        return devices.compactMap { device -> (info: HIDDeviceInfo, device: IOHIDDevice)? in
            let transport: String? = property(device, kIOHIDTransportKey)
            guard transport == kIOHIDTransportUSBValue,
                  interfaceNumber(device) == 1,
                  let descriptor: Data = property(device, kIOHIDReportDescriptorKey),
                  hasConfigurationReport(descriptor),
                  let productNumber: NSNumber = property(device, kIOHIDProductIDKey),
                  productIDs.contains(productNumber.intValue)
            else { return nil }

            let service = IOHIDDeviceGetService(device)
            var id: UInt64 = 0
            guard service != IO_OBJECT_NULL,
                  IORegistryEntryGetRegistryEntryID(service, &id) == kIOReturnSuccess
            else { return nil }

            let location: NSNumber? = property(device, kIOHIDLocationIDKey)
            let version: NSNumber? = property(device, kIOHIDVersionNumberKey)
            let info = HIDDeviceInfo(id: id, productID: productNumber.uint16Value,
                                     locationID: location?.uint32Value, usbVersionNumber: version?.uint16Value)
            return (info, device)
        }.sorted { $0.info.id < $1.info.id }
    }

    private static func property<T>(_ device: IOHIDDevice, _ key: String) -> T? {
        IOHIDDeviceGetProperty(device, key as CFString) as? T
    }

    private struct ReportGlobals {
        var usagePage = 0
        var size = 0
        var count = 0
        var id = 0
    }

    /// The Windows driver uses collection 05 of interface 1. On macOS the
    /// entire descriptor is exposed, with its first collection as primary usage.
    private static func hasConfigurationReport(_ descriptor: Data) -> Bool {
        let bytes = [UInt8](descriptor)
        var offset = 0
        var globals = ReportGlobals()
        var savedGlobals: [ReportGlobals] = []
        var inputBits = 0
        var outputBits = 0
        let expectedBits = (reportLength - 1) * 8

        while offset < bytes.count {
            let prefix = bytes[offset]
            offset += 1
            if prefix == 0xFE {
                guard offset + 2 <= bytes.count else { return false }
                offset += 2 + Int(bytes[offset])
                guard offset <= bytes.count else { return false }
                continue
            }

            let sizeCode = Int(prefix & 0x03)
            let length = sizeCode == 3 ? 4 : sizeCode
            guard offset + length <= bytes.count else { return false }
            var value = 0
            for index in 0..<length {
                value |= Int(bytes[offset + index]) << (8 * index)
            }
            offset += length

            switch prefix & 0xFC {
            case 0x04: globals.usagePage = value
            case 0x74: globals.size = value
            case 0x84: globals.id = value
            case 0x94: globals.count = value
            case 0xA4: savedGlobals.append(globals)
            case 0xB4:
                guard let restored = savedGlobals.popLast() else { return false }
                globals = restored
            case 0x80, 0x90:
                guard globals.id == Int(reportID) else { continue }
                guard (0xFF00...0xFFFF).contains(globals.usagePage),
                      (1...expectedBits).contains(globals.size),
                      (1...expectedBits).contains(globals.count)
                else { return false }
                let bits = globals.size * globals.count
                if prefix & 0xFC == 0x80 {
                    inputBits += bits
                } else {
                    outputBits += bits
                }
                guard inputBits <= expectedBits, outputBits <= expectedBits else { return false }
            default: continue
            }
        }
        return inputBits == expectedBits && outputBits == expectedBits
    }

    private static func interfaceNumber(_ device: IOHIDDevice) -> Int? {
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return nil }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let value = IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, "bInterfaceNumber" as CFString, kCFAllocatorDefault, options
        )
        return (value as? NSNumber)?.intValue
    }
}

private final class HIDConnection {
    let info: HIDDeviceInfo
    let device: IOHIDDevice
    let inbox: HIDInputInbox

    init(info: HIDDeviceInfo, device: IOHIDDevice, callbackQueue: DispatchQueue) throws {
        try HIDTransport.check(
            IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)),
            operation: "Open mouse configuration interface"
        )
        self.info = info
        self.device = device

        let size = IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber
        let inbox = HIDInputInbox(capacity: max(17, size?.intValue ?? 17))
        self.inbox = inbox
        let context = Unmanaged.passUnretained(inbox).toOpaque()

        IOHIDDeviceSetDispatchQueue(device, callbackQueue)
        IOHIDDeviceRegisterInputReportCallback(device, inbox.buffer, inbox.capacity, {
            context, result, _, _, id, bytes, length in
            guard let context, result == kIOReturnSuccess, length == 17, id == 0x08 else { return }
            let inbox = Unmanaged<HIDInputInbox>.fromOpaque(context).takeUnretainedValue()
            inbox.receive(id: UInt8(id), bytes: Array(UnsafeBufferPointer(start: bytes, count: length)))
        }, context)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<HIDInputInbox>.fromOpaque(context).takeUnretainedValue().markRemoved()
        }, context)
        IOHIDDeviceSetCancelHandler(device) { [device, inbox] in
            // IOKit may still deliver an in-flight callback after cancellation.
            // Retain both the device and its input buffer until this handler.
            withExtendedLifetime(inbox) {
                _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
        }
        IOHIDDeviceActivate(device)
    }

    deinit {
        IOHIDDeviceCancel(device)
    }
}

private final class HIDInputInbox {
    let buffer: UnsafeMutablePointer<UInt8>
    let capacity: Int

    private struct Expectation {
        let id: UInt8
        let matches: @Sendable ([UInt8]) -> Bool
        let signal = DispatchSemaphore(value: 0)
        var response: [UInt8]?
    }

    private let lock = NSLock()
    private var expectation: Expectation?
    private var removed = false

    var isRemoved: Bool { lock.withLock { removed } }

    init(capacity: Int) {
        self.capacity = capacity
        buffer = .allocate(capacity: capacity)
    }

    deinit {
        buffer.deallocate()
    }

    func expect(id: UInt8, matching: @escaping @Sendable ([UInt8]) -> Bool) throws -> DispatchSemaphore {
        try lock.withLock {
            guard !removed else { throw HIDTransportError.disconnected }
            let pending = Expectation(id: id, matches: matching)
            expectation = pending
            return pending.signal
        }
    }

    func clearExpectation() {
        lock.withLock { expectation = nil }
    }

    func response(timedOut: Bool) throws -> [UInt8] {
        try lock.withLock {
            if let response = expectation?.response, !timedOut { return response }
            if removed { throw HIDTransportError.disconnected }
            throw HIDTransportError.timedOut
        }
    }

    func receive(id: UInt8, bytes: [UInt8]) {
        lock.withLock {
            guard let pending = expectation, pending.response == nil,
                  pending.id == id, bytes.first == id, pending.matches(bytes)
            else { return }
            expectation?.response = bytes
            pending.signal.signal()
        }
    }

    func markRemoved() {
        lock.withLock {
            removed = true
            expectation?.signal.signal()
        }
    }
}
