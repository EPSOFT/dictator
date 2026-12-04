import XCTest
@testable import HarnessCore

final class DesignTargetTests: XCTestCase {
    static let tabbar = """
    meta chrome = true

    state tabs = []

    TabBar {
        for tab in tabs {
            TabItem(icon: tab.icon, title: tab.title)
        }
    }
    """

    static let home = """
    import newsHome
    import "./news.list.loom"

    state rows = []
    state avatars0 = [] from newsList.avatars(0)

    NewsHome {
        NewsFeedPage(rows: rows, avatars: avatars0)
    }
    """

    static let list = """
    import "./news.post.loom"

    component NewsFeedback(row) {
        for c in row.choices key c.id {
            HStack(spacing: 0, alignment: .center) {
                if c.avatar != nil {
                    Image(c.avatar).frame(width: 22, height: 22)
                }
            }
        }
    }

    component NewsFeedPage(rows, avatars) {
        for row in rows {
            NewsPostCompact(row: row)
        }
        for a in avatars key a.key {
            Image(a.avatar).frame(width: 36, height: 36)
                .accessibility(a.name, role: "button").id("news_sticky_avatar_\\(a.key)")
        }
    }
    """

    static let post = """
    component NewsPostCompact(row) {
        HStack(spacing: 0, alignment: .center) {
            Image(row.avatar).frame(width: 18, height: 18).id("news_post_avatar_\\(row.key)")
            Text(row.name).font(size: 13, weight: "medium").margin(leading: 6)
            Text(row.time).font(size: 13).margin(leading: 6)
        }
    }
    """

    var lines: [String] = []

    func current(listEditable: Bool, primary: String = "news.home") -> [String: Any] {
        [
            "ok": true, "id": primary, "title": primary == "news.home" ? "News" : "", "locked": false, "overridden": false,
            "screens": [
                ["id": "main.tabbar", "title": "", "kind": "screen", "chrome": true, "editable": true, "locked": false, "primary": primary == "main.tabbar"],
                ["id": "news.home", "title": "News", "kind": "screen", "chrome": false, "editable": true, "locked": false, "primary": primary == "news.home"],
                ["id": "news.list", "title": "", "kind": "module", "parent": "news.home", "chrome": false, "editable": listEditable, "locked": false, "primary": false],
                ["id": "news.post", "title": "", "kind": "module", "parent": "news.home", "chrome": false, "editable": listEditable, "locked": false, "primary": false],
            ],
        ]
    }

    func telegram(listEditable: Bool, primary: String = "news.home") -> FakeDesignTelegram {
        let telegram = FakeDesignTelegram(screens: ["main.tabbar": DesignTargetTests.tabbar, "news.home": DesignTargetTests.home, "news.list": DesignTargetTests.list, "news.post": DesignTargetTests.post])
        telegram.current = current(listEditable: listEditable, primary: primary)
        return telegram
    }

    func lane(_ telegram: FakeDesignTelegram, _ model: FakeDesignModel) -> DesignLane {
        let lane = DesignLane(action: telegram.action, complete: model.complete, sheets: DesignCheatSheets(url: nil), log: { self.lines.append($0) })
        lane.chat = { "-268268" }
        return lane
    }

    static let removeAvatar = DesignLaneTests.answer([["old": "Image(row.avatar).frame(width: 18, height: 18).id(\"news_post_avatar_\\(row.key)\")", "new": ""]], summary: "no avatar before the channel name")

    func testTheAvatarLeftOfTheChannelNameInNewsEditsTheModuleThatDrawsIt() throws {
        for request in ["remove the avatar left of the channel name in News", "Убери аватарку слева в названии канала в новостях"] {
            let telegram = telegram(listEditable: true)
            let model = FakeDesignModel([DesignTargetTests.removeAvatar])
            let reply = lane(telegram, model).change(request: request, id: nil)
            XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(request): \(reply.body)")
            let edit = try XCTUnwrap(telegram.params("loom_edit_screen").first)
            XCTAssertEqual(edit["id"] as? String, "news.post", request)
            XCTAssertFalse(telegram.params("loom_read_screen").contains { $0["id"] as? String == "main.tabbar" }, "the tab bar is chrome and never read")
            XCTAssertEqual(model.calls.count, 1, "one model call")
            XCTAssertTrue(model.calls.first?.user.contains("Image(row.avatar)") == true)
            XCTAssertFalse(telegram.screens["news.post"]?.contains("row.avatar") == true)
            XCTAssertEqual(telegram.screens["news.list"], DesignTargetTests.list)
            XCTAssertEqual(telegram.screens["news.home"], DesignTargetTests.home)
            XCTAssertEqual(telegram.screens["main.tabbar"], DesignTargetTests.tabbar)
            XCTAssertEqual(telegram.params("loom_read_screen").filter { $0["id"] as? String == "news.post" }.count, 1, "the source found in the search is reused")
        }
    }

    func testAPartAnOlderTelegramCantChangeIsReportedWithoutAModelCall() {
        let telegram = telegram(listEditable: false)
        let model = FakeDesignModel([DesignTargetTests.removeAvatar])
        let reply = lane(telegram, model).change(request: "Убери аватарку слева в названии канала в новостях", id: nil)
        XCTAssertNotEqual(reply.body["ok"] as? Bool, true)
        let message = "\(reply.body)"
        XCTAssertTrue(message.contains("news.post") && message.contains("news.home"), message)
        XCTAssertFalse(message.contains("main.tabbar"), message)
        XCTAssertEqual(model.calls.count, 0)
        XCTAssertTrue(telegram.params("loom_edit_screen").isEmpty)
    }

    func testChromeIsNeverChosenWhenTheRequestDoesntNameIt() throws {
        let telegram = telegram(listEditable: true, primary: "main.tabbar")
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "NewsFeedPage(rows: rows, avatars: avatars0)", "new": "NewsFeedPage(rows: rows, avatars: avatars0).padding(h: 4)"]])])
        let reply = lane(telegram, model).change(request: "make it a bit roomier", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(try XCTUnwrap(telegram.params("loom_edit_screen").first)["id"] as? String, "news.home")
    }

    func testTheTabBarIsChangedWhenTheUserNamesIt() throws {
        let telegram = telegram(listEditable: true)
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "TabItem(icon: tab.icon, title: tab.title)", "new": "TabItem(icon: tab.icon, title: \"\")"]])])
        let reply = lane(telegram, model).change(request: "hide the titles in the tab bar", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(try XCTUnwrap(telegram.params("loom_edit_screen").first)["id"] as? String, "main.tabbar")
    }

    func testOlderTelegramWithoutAScreenListKeepsTheCurrentScreen() throws {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)"]])])
        let reply = lane(telegram, model).change(request: "remove the avatar in News", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(telegram.names.prefix(2), ["loom_current_screen", "loom_read_screen"])
        XCTAssertEqual(try XCTUnwrap(telegram.params("loom_edit_screen").first)["id"] as? String, "settings.archive")
    }

    func testRequestWordsMapToPlacesAndElements() {
        XCTAssertEqual(DesignTarget.needles("Убери аватарку слева в названии канала в новостях"), ["avatar"])
        XCTAssertTrue(DesignTarget.knownPlaces("Убери аватарку слева в названии канала в новостях").contains("news"))
        XCTAssertTrue(DesignTarget.knownPlaces("make a new look").isEmpty, "\"new\" is not News")
        XCTAssertEqual(DesignTarget.listed(["news.post.view", "news.home", "settings.archive", "news.search"], places: ["news"]), "news.home")
        let neighbours = DesignTarget.neighbourTokens("Убери аватарку слева в названии канала в новостях")
        XCTAssertEqual(neighbours, ["name", "title"])
        XCTAssertGreaterThan(DesignTarget.score(DesignTargetTests.post, needles: ["avatar"], neighbours: neighbours).best, DesignTarget.score(DesignTargetTests.list, needles: ["avatar"], neighbours: neighbours).best)
        XCTAssertEqual(DesignTarget.score(DesignTargetTests.home, needles: ["avatar"], neighbours: neighbours).best, 0, "state named avatars is not a view")
    }
}
