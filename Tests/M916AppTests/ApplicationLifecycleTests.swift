import XCTest
@testable import M916App
@testable import M916Core

final class ApplicationLifecycleTests: XCTestCase {
    @MainActor
    func testBackgroundScanKeepsControlsEnabledAndQueuesManualScan() async {
        let wire = SuspendedScanTransport()
        let controller = MouseController(mouse: M916Mouse(transport: wire))
        controller.state.loaded = true
        let monitor = Task { await controller.monitor() }
        defer { monitor.cancel() }

        await wire.waitForScan()
        XCTAssertTrue(controller.state.loaded)
        XCTAssertFalse(controller.state.busy)

        controller.perform(.rescan)
        XCTAssertTrue(controller.state.busy)
        let pendingScans = await wire.scanCount
        XCTAssertEqual(pendingScans, 1)

        await wire.finishScan()
        await controller.prepareToQuit()
        let completedScans = await wire.scanCount
        XCTAssertEqual(completedScans, 2)
        XCTAssertFalse(controller.state.busy)
    }

    @MainActor
    func testQuitWaitsForSettingsOperationBeyondTheOldTimeout() async throws {
        let controller = MouseController()
        controller.state.busy = true
        var prepared = false
        let quit = Task {
            await controller.prepareToQuit()
            prepared = true
        }
        await Task.yield()

        do {
            try await Task.sleep(for: .milliseconds(2300))
            XCTAssertFalse(prepared)
        } catch {
            controller.state.busy = false
            await quit.value
            throw error
        }

        controller.state.busy = false
        await quit.value
        XCTAssertTrue(prepared)
    }
}

private actor SuspendedScanTransport: M916ReportTransport {
    private(set) var scanCount = 0
    private var scan: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func devices() async -> [HIDDeviceInfo] {
        scanCount += 1
        if scanCount == 1 {
            await withCheckedContinuation { continuation in
                scan = continuation
                waiter?.resume()
                waiter = nil
            }
        }
        return []
    }

    func waitForScan() async {
        guard scan == nil else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func finishScan() {
        scan?.resume()
        scan = nil
    }

    func connect(to info: HIDDeviceInfo) async throws { throw HIDTransportError.unavailable }

    func sendOutput(_ report: [UInt8]) async throws { throw HIDTransportError.unavailable }

    func exchangeOutput(
        _ report: [UInt8], responseID: UInt8, matching: @escaping @Sendable ([UInt8]) -> Bool, timeout: TimeInterval
    ) async throws -> [UInt8] {
        throw HIDTransportError.unavailable
    }
}
