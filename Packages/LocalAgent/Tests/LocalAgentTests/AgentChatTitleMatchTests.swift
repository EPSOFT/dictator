import XCTest
@testable import LocalAgent

final class AgentChatTitleMatchTests: LocalAgentTestCase {
    private func chat(_ id: String, _ title: String) -> LocalAgentChat {
        return LocalAgentChat(id: id, title: title, kind: .group, username: nil, unread: 0)
    }

    func testLookalikeLatinFindsTheCyrillicTitle() {
        let chats = [chat("1", "Работа"), chat("2", "СНИКЕРС"), chat("3", "Snickers fans")]
        XCTAssertEqual(AgentChatTitleMatch.candidates("CHUKEPC", among: chats).map(\.id), ["2"])
        XCTAssertEqual(AgentChatTitleMatch.candidates("сникерс", among: chats).map(\.id), ["2"])
        XCTAssertEqual(AgentChatTitleMatch.candidates("работа", among: chats).map(\.id), ["1"])
    }

    func testCaseAccentsAndPunctuationDontMatter() {
        let chats = [chat("1", "Café — Team!"), chat("2", "Bedolaga Social Club")]
        XCTAssertEqual(AgentChatTitleMatch.candidates("cafe team", among: chats).map(\.id), ["1"])
        XCTAssertEqual(AgentChatTitleMatch.candidates("bedolaga", among: chats).map(\.id), ["2"])
    }

    func testAPartialNameOnlyMatchesWhenItPointsAtOneChat() {
        let chats = [chat("1", "Design team"), chat("2", "Design review"), chat("3", "Zoomer News")]
        XCTAssertEqual(AgentChatTitleMatch.candidates("design", among: chats).map(\.id), ["1", "2"])
        XCTAssertEqual(AgentChatTitleMatch.candidates("design rev", among: chats).map(\.id), ["2"])
        XCTAssertEqual(AgentChatTitleMatch.candidates("zoomer", among: chats).map(\.id), ["3"])
        XCTAssertTrue(AgentChatTitleMatch.candidates("zo", among: chats).isEmpty, "two letters are too few to guess from")
    }

    func testDuplicateExactTitlesRequireAnId() {
        let chats = [chat("9", "Family"), chat("4", "family")]
        XCTAssertEqual(AgentChatTitleMatch.candidates("FAMILY", among: chats).map(\.id), ["9", "4"])
    }

    func testExactAndPartialTitlesBeatLookalikesInEitherOrder() {
        let latin = chat("1", "COCHA")
        let russian = chat("2", "СОСНА")
        let longer = chat("3", "COCHA Club")
        for chats in [[russian, latin], [latin, russian]] {
            XCTAssertEqual(AgentChatTitleMatch.candidates("сосна", among: chats), [russian])
            XCTAssertEqual(AgentChatTitleMatch.candidates("cocha", among: chats), [latin])
            XCTAssertEqual(AgentChatTitleMatch.candidates("СOСHA", among: chats + [latin]), chats)
        }
        XCTAssertEqual(AgentChatTitleMatch.candidates("COCH", among: [russian, longer]), [longer])
        XCTAssertEqual(AgentChatTitleMatch.candidates("   café   клуб ", among: [chat("4", "Cafe КЛУБ")]).map(\.id), ["4"])
        XCTAssertTrue(AgentChatTitleMatch.candidates("Weekend in Rome", among: [chat("5", "Tennis group")]).isEmpty)
    }

    func testTiedPrefixAndContainsKeepEveryCandidateAtTheWinningStep() {
        let chats = [chat("1", "Weekend in Rome"), chat("2", "Weekend in Oslo"), chat("3", "My Weekend in Lima")]
        XCTAssertEqual(AgentChatTitleMatch.candidates("weekend", among: chats), Array(chats.prefix(2)))
        XCTAssertEqual(AgentChatTitleMatch.candidates("end in", among: chats), chats)
    }

    func testAFailedUsernameIsNotAskedAgainForTenMinutes() {
        let start = Date()
        XCTAssertFalse(TelegramAgentEnvironment.recentlyUnresolved("nosuchchat_x1", now: start))
        TelegramAgentEnvironment.noteUnresolved("NoSuchChat_x1", now: start)
        XCTAssertTrue(TelegramAgentEnvironment.recentlyUnresolved("nosuchchat_x1", now: start.addingTimeInterval(60)))
        XCTAssertFalse(TelegramAgentEnvironment.recentlyUnresolved("nosuchchat_x1", now: start.addingTimeInterval(601)))
    }
}
