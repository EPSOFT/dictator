import LoomWidgetKit
import XCTest
@testable import HarnessCore

final class TableCardBudgetTests: XCTestCase {
    func testTableKeepsTheSameRowsAtItsJSONBudget() throws {
        for count in [1, 40, 100, 300, 350] {
            for length in [0, 3, 32] {
                let rows = (0..<count).map { row in
                    (0..<6).map { column in
                        "\(row):\(column) " + String(repeating: "résumé Ａ ” / ", count: length)
                    }
                }
                let card = TableCard(title: "Fixture", rows: rows)
                let state = card.state
                let visible = try XCTUnwrap(state["rows"] as? [[String]])
                let budget = LoomWidget.maxStateBytes - 2_048 - card.title.utf8.count
                var expected = rows.prefix(TableCard.maxRows).map { $0.map(TableCard.cell) }
                while !expected.isEmpty {
                    if try JSONSerialization.data(withJSONObject: expected).count <= budget { break }
                    expected.removeLast(max(1, expected.count / 10))
                }
                XCTAssertEqual(visible, expected, "\(count) rows and \(length) repetitions")
                XCTAssertEqual(state["hidden"] as? Int, count - expected.count)
            }
        }
    }

    func testExhaustedRowBudgetLeavesTheTableEmpty() {
        let card = TableCard(title: String(repeating: "x", count: LoomWidget.maxStateBytes), rows: [["row"]])
        XCTAssertEqual(card.state["rows"] as? [[String]], [])
        XCTAssertEqual(card.state["hidden"] as? Int, 1)
    }
}
