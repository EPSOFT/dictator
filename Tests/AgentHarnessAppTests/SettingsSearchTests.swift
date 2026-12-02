import XCTest
@testable import AgentHarnessApp

final class SettingsSearchTests: XCTestCase {
    func testSearchMatchesLocalizedKeywordsAndPreservesResultOrder() throws {
        let shortcut = try XCTUnwrap(SettingsSearch.entries.first { $0.focus == "dictation.shortcut" })
        let keyword = try XCTUnwrap(shortcut.keywords.split(separator: " ").last)
        let query = "\(String(keyword).uppercased())  \(shortcut.section.title.uppercased())"
        let words = query.lowercased().split(separator: " ").map(String.init)
        let matches = SettingsSearch.entries.filter { entry in
            let text = "\(entry.title) \(entry.section.title) \(entry.keywords)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }

        XCTAssertTrue(matches.contains { $0.id == shortcut.id })
        XCTAssertEqual(SettingsSearch.results(for: query, setupDone: true).map(\.id), matches.map(\.id))
    }

    func testSearchReflectsSetupCompletionOnEveryQuery() throws {
        let login = try XCTUnwrap(SettingsSearch.entries.first { $0.focus == "home.openAtLogin" })
        let menuBar = try XCTUnwrap(SettingsSearch.entries.first { $0.focus == "home.menuBarOnly" })
        for entry in [login, menuBar] {
            XCTAssertFalse(SettingsSearch.results(for: entry.title, setupDone: false).contains { $0.id == entry.id })
            XCTAssertTrue(SettingsSearch.results(for: entry.title, setupDone: true).contains { $0.id == entry.id })
            XCTAssertFalse(SettingsSearch.results(for: entry.title, setupDone: false).contains { $0.id == entry.id })
        }
    }
}
