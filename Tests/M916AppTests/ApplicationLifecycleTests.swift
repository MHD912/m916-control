import XCTest
@testable import M916App

final class ApplicationLifecycleTests: XCTestCase {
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
