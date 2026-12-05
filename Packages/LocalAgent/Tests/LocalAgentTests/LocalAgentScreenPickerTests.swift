import XCTest
@testable import LocalAgent

final class LocalAgentScreenPickerTests: XCTestCase {
    let sources: [String: String] = [
        "news.home": "import newsHome\nimport ui\nimport \"./news.list.loom\"\nimport \"./news.search.loom\"\n\nNewsHome {}\n",
        "news.list": "import newsList\nimport \"./news.list.skeleton.loom\"\nimport \"./news.post.loom\"\n\ncomponent NewsFeedPage(rows) {}\n",
        "news.post": "component NewsPostCompact(row) {\n    Image(row.avatar).frame(width: 18, height: 18)\n    Text(row.name)\n}\n",
        "news.search": "component NewsSearchPanel(rows) {}\n",
        "news.list.skeleton": "import \"./news.post.loom\"\ncomponent NewsSkeleton() {}\n",
        "main.tabbar": "meta chrome = true\nTabBar {}\n",
    ]

    func newsInLeftColumn(focused: Bool = false, pointer: Bool = false) -> [LocalAgentVisibleScreen] {
        [
            LocalAgentVisibleScreen(id: "main.tabbar", title: "", kind: .screen, frame: CGRect(x: 0, y: 0, width: 380, height: 820), chrome: true, inTopPane: true),
            LocalAgentVisibleScreen(id: "news.home", title: "News", kind: .screen, frame: CGRect(x: 0, y: 0, width: 380, height: 780), focused: focused, underPointer: pointer, inTopPane: true),
            LocalAgentVisibleScreen(id: "audio.playerbar", kind: .embedded, frame: CGRect(x: 380, y: 780, width: 900, height: 40), chrome: true),
        ]
    }

    func report(_ screens: [LocalAgentVisibleScreen], changeable: @escaping (String) -> Bool = { $0 != "news.search" }) throws -> [String: Any] {
        try XCTUnwrap(LocalAgentScreenPicker.report(screens, source: { self.sources[$0] }, changeable: changeable))
    }

    func listed(_ report: [String: Any]) -> [String: [String: Any]] {
        let screens = report["screens"] as? [[String: Any]] ?? []
        return Dictionary(screens.map { ($0["id"] as? String ?? "", $0) }, uniquingKeysWith: { first, _ in first })
    }

    func testNewsBesideTheTabBarIsThePrimaryScreenAndItsNestedListIsListed() throws {
        let report = try report(newsInLeftColumn())
        XCTAssertEqual(report["id"] as? String, "news.home")
        XCTAssertEqual(report["title"] as? String, "News")
        XCTAssertEqual(report["locked"] as? Bool, false)
        XCTAssertEqual(report["overridden"] as? Bool, false)
        XCTAssertEqual(report["chrome"] as? Bool, false)
        let screens = listed(report)
        XCTAssertEqual(screens["main.tabbar"]?["chrome"] as? Bool, true)
        XCTAssertEqual(screens["main.tabbar"]?["primary"] as? Bool, false)
        XCTAssertEqual(screens["news.home"]?["primary"] as? Bool, true)
        let list = try XCTUnwrap(screens["news.list"])
        XCTAssertEqual(list["parent"] as? String, "news.home")
        XCTAssertEqual(list["kind"] as? String, "module")
        XCTAssertEqual(list["editable"] as? Bool, true)
        XCTAssertEqual(list["note"] as? String, LocalAgentScreenPicker.moduleNote)
        XCTAssertNil(list["frame"])
        XCTAssertEqual(screens["news.post"]?["editable"] as? Bool, true)
        XCTAssertEqual(screens["news.search"]?["editable"] as? Bool, false)
        XCTAssertEqual(screens["news.search"]?["note"] as? String, LocalAgentScreenPicker.fixedModuleNote)
        XCTAssertEqual(screens["news.post"]?["parent"] as? String, "news.home")
        XCTAssertEqual(screens["news.search"]?["parent"] as? String, "news.home")
        XCTAssertEqual(screens["news.list.skeleton"]?["parent"] as? String, "news.home")
        let frame = try XCTUnwrap(screens["news.home"]?["frame"] as? [String: Int])
        XCTAssertEqual(frame, ["x": 0, "y": 0, "width": 380, "height": 780])
    }

    func testModulesOfALockedScreenAreNotEditable() throws {
        var screens = newsInLeftColumn()
        screens[1].locked = true
        let listed = listed(try report(screens))
        XCTAssertEqual(listed["news.post"]?["editable"] as? Bool, false)
        XCTAssertEqual(listed["news.post"]?["locked"] as? Bool, true)
    }

    func testChromeIsNeverPrimaryWhileContentIsShown() {
        var screens = newsInLeftColumn()
        screens[0].focused = true
        screens[0].underPointer = true
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "news.home")
    }

    func testOnlyChromeOnScreenStillAnswers() {
        let screens = [LocalAgentVisibleScreen(id: "main.tabbar", frame: CGRect(x: 0, y: 0, width: 380, height: 820), chrome: true)]
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "main.tabbar")
    }

    func testTheFocusedPaneWinsOverALargerScreen() {
        var screens = newsInLeftColumn(focused: true)
        screens.append(LocalAgentVisibleScreen(id: "settings.archive", title: "Archive", kind: .screen, frame: CGRect(x: 380, y: 0, width: 900, height: 820), inTopPane: true))
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "news.home")
    }

    func testThePointerWinsWhenNothingIsFocused() {
        var screens = newsInLeftColumn(pointer: true)
        screens.append(LocalAgentVisibleScreen(id: "settings.archive", kind: .screen, frame: CGRect(x: 380, y: 0, width: 900, height: 820), inTopPane: true))
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "news.home")
    }

    func testTheTopPaneWinsOverALargerScreenElsewhere() {
        var screens = newsInLeftColumn()
        screens[1].inTopPane = false
        screens.append(LocalAgentVisibleScreen(id: "settings.archive", kind: .screen, frame: CGRect(x: 380, y: 0, width: 300, height: 300), inTopPane: true))
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "settings.archive")
    }

    func testALoomModalIsPrimary() {
        var screens = newsInLeftColumn(focused: true)
        screens.append(LocalAgentVisibleScreen(id: "settings.privacy.phone", kind: .modal, frame: CGRect(x: 300, y: 200, width: 400, height: 300)))
        XCTAssertEqual(LocalAgentScreenPicker.primary(screens)?.id, "settings.privacy.phone")
    }

    func testEmbeddedDocumentsKeepTheirParent() throws {
        var screens = newsInLeftColumn()
        screens.append(LocalAgentVisibleScreen(id: "chatlist.header-title", kind: .embedded, frame: CGRect(x: 0, y: 0, width: 200, height: 40), parent: "news.home"))
        let report = try report(screens)
        XCTAssertEqual(report["id"] as? String, "news.home")
        XCTAssertEqual(listed(report)["chatlist.header-title"]?["parent"] as? String, "news.home")
        XCTAssertEqual(listed(report)["chatlist.header-title"]?["kind"] as? String, "embedded")
    }

    func testLocalImportsAreReadFromTheSource() {
        XCTAssertEqual(LocalAgentScreenPicker.localImports(in: sources["news.home"] ?? ""), ["news.list", "news.search"])
        XCTAssertEqual(LocalAgentScreenPicker.localImports(in: "import \"../x.loom\"\nimport \"./a/b.loom\"\nimport ui\n"), [])
    }
}
