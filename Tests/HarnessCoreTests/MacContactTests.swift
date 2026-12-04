import XCTest
@testable import HarnessCore

final class MacContactTests: XCTestCase {
    private final class Store: MacContactStore {
        var access = MacAppAccess.granted
        var records: [MacContact] = []
        var saves = 0
        var deletions = 0

        func requestAccess(_ completion: @escaping (Error?) -> Void) { completion(nil) }
        func search(_ query: String) -> [MacContact] { records.filter { $0.matches(query) } }
        func get(_ id: String) throws -> MacContact { try XCTUnwrap(records.first { $0.id == id }) }
        func groups() -> [(id: String, name: String)] { [("g", "Work")] }
        func save(_ value: MacContact, replacing original: MacContact?) throws -> MacContact {
            var saved = value
            saved.id = original?.id ?? UUID().uuidString
            records.removeAll { $0.id == saved.id }
            records.append(saved)
            saves += 1
            return saved
        }
        func delete(_ original: MacContact) {
            records.removeAll { $0.id == original.id }
            deletions += 1
        }
    }

    private let store = Store()
    private lazy var fixture = MacAppFixture(MacContactTools(store: store))

    func testReadSchemasSearchAndBounds() throws {
        try fixture.verifyCatalog(reads: ["contacts_search", "contacts_get", "contacts_list_groups"], writes: ["contacts_create", "contacts_update"], deletes: ["contacts_delete"])
        let fields = ["given_name": "Anna", "family_name": "Lee", "organization": "Acme"]
        let phones = [["label": "work", "value": "+1 (415) 555-1234"]]
        let emails = (0..<21).map { ["value": "a\($0)@example.org"] }
        store.records = (0..<26).map { MacContact(id: String($0), names: fields, phones: phones, emails: emails) }
        for query in ["Anna Lee", "ACME", "415555", "a0@example.org"] {
            let page = try fixture.result("contacts_search", ["query": query])
            XCTAssertEqual((page["items"] as? [Any])?.count, 25)
            let next = try fixture.result("contacts_search", ["query": query, "page_token": try XCTUnwrap(page["nextPageToken"])])
            XCTAssertEqual((next["items"] as? [Any])?.count, 1)
        }
        let card = try fixture.result("contacts_get", ["contact_id": "1"])
        XCTAssertEqual(card["truncated"] as? Bool, true)
        XCTAssertEqual((card["emails"] as? [Any])?.count, 20)
        XCTAssertNil(card["note"])
        XCTAssertEqual((try fixture.result("contacts_list_groups")["items"] as? [[String: String]])?.first?["name"], "Work")
        XCTAssertTrue(fixture.prompts.isEmpty)
    }

    func testWriteOnlySuppliedFieldsAndConfirmEveryDeletion() throws {
        let id = try XCTUnwrap(fixture.result("contacts_create", ["given_name": "Anna", "organization": "Org", "phones": [["value": "123"]], "birthday": "--02-29"])["contact_id"] as? String)
        let fields: [String: Any] = ["contact_id": id, "family_name": "Lee", "job_title": "Editor", "emails": [["value": "anna@example.org"]], "addresses": [["city": "Bath"]]]
        let edited = try fixture.result("contacts_update", fields)
        XCTAssertEqual(edited["organization"] as? String, "Org")
        XCTAssertEqual(edited["birthday"] as? String, "--02-29")
        XCTAssertEqual((edited["phones"] as? [[String: String]])?.first?["value"], "123")
        XCTAssertEqual((edited["addresses"] as? [[String: String]])?.first?["city"], "Bath")
        _ = try fixture.result("contacts_update", ["contact_id": id, "birthday": "", "emails": []])
        XCTAssertNil(store.records[0].birthday)
        XCTAssertTrue(store.records[0].emails.isEmpty)
        fixture.approve = false
        XCTAssertEqual(try fixture.call("contacts_delete", ["contact_id": id])["ok"] as? Bool, false)
        XCTAssertEqual(store.deletions, 0)
        fixture.approve = true
        _ = try fixture.result("contacts_delete", ["contact_id": id])
        XCTAssertEqual(store.deletions, 1)
        XCTAssertEqual(fixture.prompts.suffix(2).map(\.script), ["contacts_delete", "contacts_delete"])
        XCTAssertTrue(fixture.prompts.allSatisfy { $0.memoryKey == nil })
    }

    func testInvalidArgumentsAndAuthorizationCheckedAgain() throws {
        for invalid: [String: Any] in [["note": "private"], ["birthday": "2027-02-29"], ["phones": [["value": 123]]], ["addresses": [["label": "home"]]], ["emails": Array(repeating: ["value": "x"], count: 21)]] {
            XCTAssertEqual(try fixture.call("contacts_create", invalid.merging(["given_name": "Test"]) { _, new in new })["ok"] as? Bool, false)
        }
        XCTAssertEqual(try fixture.call("contacts_create")["ok"] as? Bool, false)
        XCTAssertTrue(fixture.prompts.isEmpty)
        fixture.duringApproval = { self.store.access = .denied }
        XCTAssertEqual(try fixture.call("contacts_create", ["organization": "Org"])["ok"] as? Bool, false)
        XCTAssertEqual(store.saves, 0)
        XCTAssertTrue(try fixture.catalog().isEmpty)
    }
}
