import HarnessCore
import XCTest
@testable import AgentHarnessApp

@MainActor
final class TelegramBotTopicsPageTests: XCTestCase {
    func rows(_ status: TelegramBotStatus) -> [AnyHashable] {
        let controller = HarnessController.preview(SettingsPagesTests.states[2].1)
        controller.telegramBot = status
        var entries = SettingsEntries()
        TelegramSettingsPage.remoteBot(&entries, controller)
        return entries.list.map(\.stableId)
    }

    func testTheTopicsSwitchShowsItsOptionsOnlyWhileTopicsAreOn() {
        var status = TelegramBotStatus()
        status.hasToken = true
        status.enabled = true
        status.state = .polling
        status.bot = "dictator_test_bot"
        let off = rows(status)
        XCTAssertTrue(off.contains(AnyHashable("botTopics")))
        XCTAssertFalse(off.contains(AnyHashable("botTopicsCreate")))
        XCTAssertFalse(off.contains(AnyHashable("botTopicsSidebar")))
        status.topics = TelegramBotTopics(enabled: true, usersCreate: true, sidebar: false)
        let on = rows(status)
        XCTAssertTrue(on.contains(AnyHashable("botTopicsCreate")))
        XCTAssertTrue(on.contains(AnyHashable("botTopicsSidebar")))
        XCTAssertEqual(Set(on).count, on.count)
        status.hasToken = false
        XCTAssertFalse(rows(status).contains(AnyHashable("botTopics")), "there is no bot to set up without a token")
    }
}
