import Foundation
import HarnessCore
import XCTest
@testable import AgentHarnessApp

@MainActor
final class TelegramAppScanTests: XCTestCase {
    private func app(in directory: URL, name: String, build: String) throws -> TelegramApp {
        let url = directory.appendingPathComponent(name).appendingPathExtension("app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": TelegramApps.bundleIdentifier, "CFBundleVersion": build]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(TelegramApps.app(at: url))
    }

    func testOlderScanCannotRestoreWrongBuildBanner() async throws {
        let controller = HarnessController.preview()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let regular = try app(in: directory, name: "Regular", build: "1")
        let compatible = try app(in: directory, name: "Compatible", build: "1.1")
        let started = expectation(description: "Old scan started")
        let resume = DispatchSemaphore(value: 0)
        let old = controller.scanTelegramApp {
            started.fulfill()
            _ = resume.wait(timeout: .now() + 5)
            return TelegramApps.problem(installed: [regular, compatible], running: [regular], refused: [], connected: false)
        }
        await fulfillment(of: [started], timeout: 2)

        let latest = controller.scanTelegramApp {
            TelegramApps.problem(installed: [regular, compatible], running: [compatible], refused: [], connected: false)
        }
        await latest.value
        XCTAssertNil(controller.telegramAppProblem)

        resume.signal()
        await old.value
        XCTAssertNil(controller.telegramAppProblem)

        let current = controller.scanTelegramApp {
            TelegramApps.problem(installed: [regular, compatible], running: [regular], refused: [], connected: false)
        }
        await current.value
        XCTAssertEqual(controller.telegramAppProblem, .wrongBuildRunning(regular, harness: compatible))
    }

    func testConnectingClearsBannerAndDiscardsAnInFlightScan() async {
        let controller = HarnessController.preview()
        let started = expectation(description: "Scan started")
        let resume = DispatchSemaphore(value: 0)
        controller.telegramAppProblem = .notInstalled(others: [])
        let scan = controller.scanTelegramApp {
            started.fulfill()
            _ = resume.wait(timeout: .now() + 5)
            return .notInstalled(others: [])
        }
        await fulfillment(of: [started], timeout: 2)

        controller.apply(.init(telegramConnected: true))
        controller.telegramAppProblem = .notInstalled(others: [])
        controller.refreshTelegramApp(connected: true)
        XCTAssertNil(controller.telegramAppProblem)
        controller.apply(.init(telegramConnected: false))

        resume.signal()
        await scan.value
        XCTAssertNil(controller.telegramAppProblem)
    }
}
