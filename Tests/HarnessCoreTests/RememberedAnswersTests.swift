@testable import HarnessCore
import XCTest

final class RememberedAnswersTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("remembered-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var url: URL {
        directory.appendingPathComponent("remembered-answers.json")
    }

    func testRemembersBothAnswersAcrossLaunches() {
        let programs = MacConfirmation(script: "guard-programs", title: "Keep the programs the agent left running?", text: "• (sd-pam)")
        let internet = MacConfirmation(script: "vm-internet", title: "Turn on internet in the VM?", text: "")
        let store = RememberedAnswers(url: url, journal: nil)
        XCTAssertNil(store.answer(for: programs))
        var changes = 0
        store.onChange = { changes += 1 }
        store.remember(programs, allowed: false)
        store.remember(internet, allowed: true)
        XCTAssertEqual(changes, 2)

        let reopened = RememberedAnswers(url: url, journal: nil)
        XCTAssertEqual(reopened.answer(for: programs), false)
        XCTAssertEqual(reopened.answer(for: internet), true)
        XCTAssertEqual(reopened.answer(for: MacConfirmation(script: "guard-programs", title: programs.title, text: "• other")), false, "the list of programs doesn't change the question")
        XCTAssertEqual(reopened.all.count, 2)
    }

    func testForgetAsksAgain() throws {
        let confirmation = MacConfirmation(script: "gmail-trash", title: "Move this email to the trash?", text: "")
        let store = RememberedAnswers(url: url, journal: nil)
        store.remember(confirmation, allowed: true)
        try store.forget(confirmation.memoryKey!)
        XCTAssertNil(store.answer(for: confirmation))
        XCTAssertNil(RememberedAnswers(url: url, journal: nil).answer(for: confirmation))
    }

    func testFailedForgetLeavesTheSavedAnswerVisibleAndCanBeRetried() throws {
        let confirmation = MacConfirmation(script: "example", title: "Allow this action?", text: "")
        let key = try XCTUnwrap(confirmation.memoryKey)
        let file = url
        let store = RememberedAnswers(url: file, journal: nil)
        store.remember(confirmation, allowed: true)
        let original = try Data(contentsOf: file)
        let manager = FileManager.default
        let moved = directory.appendingPathComponent("moved")
        try manager.createDirectory(at: moved, withIntermediateDirectories: false)
        let backup = moved.appendingPathComponent(file.lastPathComponent)
        try manager.moveItem(at: file, to: backup)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        let blocker = file.appendingPathComponent("blocker")
        try Data([1]).write(to: blocker)
        var changes = 0
        store.onChange = { changes += 1 }

        XCTAssertThrowsError(try store.forget(key))
        XCTAssertEqual(store.all.map(\.key), [key])
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(try Data(contentsOf: backup), original)

        try manager.removeItem(at: file)
        try manager.moveItem(at: backup, to: file)
        try store.forget(key)
        XCTAssertNil(store.answer(for: confirmation))
        XCTAssertNil(RememberedAnswers(url: file, journal: nil).answer(for: confirmation))
        XCTAssertEqual(changes, 1)
    }

    func testAnswerIsKeyedByKindAndTitle() {
        let store = RememberedAnswers(url: url, journal: nil)
        store.remember(MacConfirmation(script: "harness", title: "Connect ChatGPT?", text: ""), allowed: true)
        XCTAssertNil(store.answer(for: MacConfirmation(script: "harness", title: "Connect Claude?", text: "")))
        XCTAssertNil(store.answer(for: MacConfirmation(script: "vm-internet", title: "Connect ChatGPT?", text: "")))
    }

    func testAccessibilityAndCombinedAreNeverRemembered() {
        let access = MacConfirmation(script: "accessibility", title: "Let Dictator see and use your Mac apps?", text: "")
        XCTAssertNil(access.memoryKey)
        let combined = GuardApproval(kind: "combined", key: "a,b", title: "Allow everything the agent asked for (2)?", text: "", session: nil, chat: nil)
        XCTAssertNil(combined.confirmation.memoryKey)
        let store = RememberedAnswers(url: url, journal: nil)
        store.remember(access, allowed: true)
        store.remember(combined.confirmation, allowed: true)
        XCTAssertTrue(store.all.isEmpty)
    }

    func testGuardWebAndNetworkAreKeyedByTheirTarget() {
        let host = GuardApproval(kind: "web", key: "host:example.com", title: "Let the agent open example.com/a?", text: "", session: "s", chat: "c")
        let otherPage = GuardApproval(kind: "web", key: "host:example.com", title: "Let the agent open example.com/b?", text: "", session: "s", chat: "c")
        let exact = GuardApproval(kind: "web", key: "https://example.com/?q=secret", title: "Let the agent open example.com?", text: "", session: "s", chat: "c")
        XCTAssertEqual(host.confirmation.memoryKey, otherPage.confirmation.memoryKey)
        XCTAssertNotEqual(host.confirmation.memoryKey, exact.confirmation.memoryKey)
        XCTAssertEqual(host.confirmation.script, "guard-web")
        let builtin = GuardApproval(kind: "hermes/terminal", key: "k|g1", title: "Let the agent use terminal?", text: "", session: "s", chat: "c")
        let nextGeneration = GuardApproval(kind: "hermes/terminal", key: "k|g2", title: "Let the agent use terminal?", text: "", session: "s", chat: "c")
        XCTAssertEqual(builtin.confirmation.memoryKey, nextGeneration.confirmation.memoryKey)
    }
}
