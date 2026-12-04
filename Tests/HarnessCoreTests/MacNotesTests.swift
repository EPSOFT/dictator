import XCTest
@testable import HarnessCore

final class MacNotesTests: XCTestCase {
    private final class Store: MacNoteStore {
        var access = MacAppAccess.granted
        var calls: [(NotesCommand, [String])] = []
        var locked = false
        var body = "Body"

        func requestAccess(_ completion: @escaping (Error?) -> Void) { completion(nil) }
        func run(_ command: NotesCommand, arguments: [String]) throws -> [String: Any] {
            calls.append((command, arguments))
            switch command {
            case .folders, .search:
                return ["items": (0..<26).map { ["id": String($0), "name": String(repeating: "n", count: 1200)] }, "nextPageToken": "25", "unavailable": 2]
            case .folder: return ["id": "abc", "name": "Folder"]
            case .read, .inspect:
                guard !locked else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
                return ["name": "My note", "text": body, "revision": "10"]
            case .create: return ["id": "created"]
            case .append: return ["appended": true]
            }
        }
    }

    private let store = Store()
    private lazy var fixture = MacAppFixture(MacNotesTools(store: store))

    func testSchemasBoundariesAndLockedNotes() throws {
        try fixture.verifyCatalog(reads: ["notes_list_folders", "notes_search", "notes_read"], writes: ["notes_create", "notes_append"])
        for (name, args) in [("notes_list_folders", [:]), ("notes_search", ["text": "hello"])] {
            let result = try fixture.result(name, args)
            let rows = try XCTUnwrap(result["items"] as? [[String: String]])
            XCTAssertEqual(rows.count, 25)
            XCTAssertEqual(rows.first?["name"]?.utf8.count, 512)
            XCTAssertEqual(result["unavailable"] as? Int, 2)
        }
        store.body = String(repeating: "🍎", count: 5000)
        let read = try fixture.result("notes_read", ["note_id": "n"])
        XCTAssertEqual((read["text"] as? String)?.utf8.count, 16384)
        XCTAssertEqual(read["truncated"] as? Bool, true)
        store.locked = true
        for name in ["notes_read", "notes_append"] {
            var args = ["note_id": "n"]
            if name == "notes_append" { args["text"] = "later" }
            XCTAssertTrue((try fixture.call(name, args)["error"] as? String)?.contains("unavailable") == true)
        }
        XCTAssertTrue(fixture.prompts.isEmpty)
    }

    func testWriteApprovalsValidationAndLegacyScriptUseTheConnectedPlugin() throws {
        let content = "\"; Application('Finder'); //\n<&>"
        let input = ["folder_id": "abc", "title": "Title", "text": content]
        fixture.approve = false
        XCTAssertEqual(try fixture.call("notes_create", input)["ok"] as? Bool, false)
        XCTAssertEqual(store.calls.map(\.0), [.folder])
        fixture.approve = true
        XCTAssertEqual(try fixture.result("notes_create", input)["note_id"] as? String, "created")
        XCTAssertEqual(store.calls.last?.1, ["abc", "Title", content])
        _ = try fixture.result("notes_append", ["note_id": "n", "text": content])
        XCTAssertEqual(store.calls.last?.1, ["n", "10", content])
        XCTAssertEqual(try fixture.call("notes_append", ["note_id": "n", "text": ""])["ok"] as? Bool, false)
        XCTAssertEqual(try fixture.call("notes_search", ["text": "x", "page_token": "-1"])["ok"] as? Bool, false)
        XCTAssertEqual(try fixture.call("notes_create", input.merging(["text": String(repeating: "x", count: 16385)]) { _, new in new })["ok"] as? Bool, false)
        XCTAssertTrue(fixture.prompts.allSatisfy { $0.memoryKey == nil })

        var permissions = MacPermissions()
        let broker = MacScriptBroker(permissions: { permissions }, journal: Journal(url: nil), createNote: { title, text in
            self.fixture.proxy.macApps[.notes]!.call("notes_create", ToolArguments(["folder_id": "default", "title": title, "text": text]))
        }) { _ in XCTFail("The connected plugin asks once"); return false }
        let data = try JSONSerialization.data(withJSONObject: ["title": "T", "text": content])
        permissions.scripts["create_note"] = "allow"
        XCTAssertEqual(broker.perform(name: "create_note", paramsJSON: data), .success("created"))
        XCTAssertEqual(fixture.prompts.count, 4)
        permissions.scripts["create_note"] = "deny"
        XCTAssertEqual(broker.perform(name: "create_note", paramsJSON: data), .failure(.notAllowed("create_note")))
        fixture.integrations.setMacAppEnabled(.notes, false)
        permissions.scripts["create_note"] = "allow"
        if case .success = broker.perform(name: "create_note", paramsJSON: data) { XCTFail("Disconnected Notes wrote") }
    }

    func testInProcessScriptReceivesValuesAsArgumentsAndEscapesOnlyHTML() throws {
        let mock = """
        function fakeDispatch(action, args) {
            const folder = {exists: () => true, id: () => "folder", name: () => "Folder"};
            const note = {exists: () => true, passwordProtected: () => false, name: () => "Title", plaintext: () => "Needle inside", modificationDate: () => new Date(10), id: () => "n"};
            const locked = {exists: () => true, passwordProtected: () => true, name: () => { throw Error("Read locked title"); }};
            let made;
            const notes = [note, locked];
            notes.byId = id => id === "locked" ? locked : note;
            const app = {notes: notes, folders: {byId: () => folder}, make: fields => { made = fields; return note; }};
            const result = JSON.parse(handleNotes(app, action, args));
            if (made) result.made = made.withProperties || made.new;
            return JSON.stringify(result);
        }
        """
        let source = try NotesScript.source() + "\n" + mock
        func run(_ command: String, _ args: [String]) throws -> [String: Any] {
            try NotesScript.execute(source: source, arguments: [command, args], handler: "fakeDispatch")
        }
        let payload = "\"; throw Error('ran'); //\n<element>&"
        let create = try run("create", ["folder", "A<B", payload])
        let body = try XCTUnwrap((create["made"] as? [String: String])?["body"])
        XCTAssertTrue(body.contains("A&lt;B"))
        XCTAssertTrue(body.contains("&quot;; throw Error(&#39;ran&#39;); //<br>&lt;element&gt;&amp;"))
        let search = try run("search", ["0", "needle"])
        XCTAssertEqual((search["items"] as? [[String: String]])?.first?["id"], "n")
        XCTAssertEqual(search["unavailable"] as? Int, 1)
        XCTAssertEqual(try run("read", ["locked"])["error"] as? String, "unavailable")
        XCTAssertEqual(try run("append", ["locked", "10", "/tmp/example.txt"])["error"] as? String, "unavailable")
        XCTAssertEqual(try run("append", ["n", "9", "/tmp/example.txt"])["error"] as? String, "changed")
        XCTAssertEqual(try run("append", ["n", "10", "/tmp/example.txt"])["made"] as? String, "attachment")
    }

    func testAppendPassesAPrivateTemporaryFileToNotesAndCleansUpOnFailure() throws {
        let text = "Literal \"quotes\", <b>tags</b> and\nnewlines"
        var path: String?
        let store = AppleEventNoteStore { command, args in
            XCTAssertEqual(command, .append)
            XCTAssertEqual(Array(args.prefix(2)), ["n", "42"])
            path = args[2]
            XCTAssertEqual(try String(contentsOfFile: args[2], encoding: .utf8), text)
            throw HarnessFailure("test failure")
        }
        XCTAssertThrowsError(try store.run(.append, arguments: ["n", "42", text]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(path)))
    }
}
