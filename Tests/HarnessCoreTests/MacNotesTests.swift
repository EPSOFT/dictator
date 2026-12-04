import XCTest
@testable import HarnessCore

final class MacNotesTests: XCTestCase {
    private final class Store: MacNoteStore {
        var access = MacAppAccess.granted
        var calls: [(NotesCommand, [String])] = []
        var locked = false
        var body = "Body"
        var attachments = 0

        func requestAccess(_ completion: @escaping (Error?) -> Void) { completion(nil) }
        func run(_ command: NotesCommand, arguments: [String]) throws -> [String: Any] {
            calls.append((command, arguments))
            switch command {
            case .folders, .search:
                return ["items": (0..<26).map { ["id": String($0), "name": String(repeating: "n", count: 1200)] }, "nextPageToken": "25", "unavailable": 2]
            case .folder: return ["id": "abc", "name": "Folder"]
            case .read, .inspect:
                guard !locked else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
                return ["name": "My note", "text": body, "revision": "10", "attachments": attachments]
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
        store.attachments = 1
        let prompts = fixture.prompts.count
        let refused = try fixture.call("notes_append", ["note_id": "n", "text": content])
        XCTAssertEqual(refused["ok"] as? Bool, false)
        XCTAssertTrue((refused["error"] as? String)?.contains("attachments") == true)
        XCTAssertEqual(fixture.prompts.count, prompts, "a note with attachments is refused before the approval")
        XCTAssertEqual(store.calls.last?.0, .inspect)
        store.attachments = 0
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
            const bodies = {n: "<div>Title</div><div>Body</div>", e: "", a: "<div>Photo</div>", w: "<html><body><div>Title</div></body></html>"};
            let written;
            const makeNote = id => ({exists: () => true, passwordProtected: () => false, name: () => "Title", plaintext: () => "Needle inside", modificationDate: () => new Date(10), id: () => id,
                attachments: id === "a" ? [{}] : [], get body() { return () => bodies[id]; }, set body(value) { written = value; }});
            const note = makeNote("n");
            const locked = {exists: () => true, passwordProtected: () => true, name: () => { throw Error("Read locked title"); }};
            let made;
            const notes = [note, locked];
            notes.byId = id => id === "locked" ? locked : makeNote(id);
            const app = {notes: notes, folders: {byId: () => folder}, make: fields => { made = fields; return note; }};
            const result = JSON.parse(handleNotes(app, action, args));
            if (made) result.made = made.withProperties || made.new;
            if (written !== undefined) result.written = written;
            return JSON.stringify(result);
        }
        """
        let source = try NotesScript.source() + "\n" + mock
        func run(_ command: String, _ args: [String]) throws -> [String: Any] {
            try NotesScript.execute(source: source, arguments: [command, args], handler: "fakeDispatch")
        }
        let payload = "\"; throw Error('ran'); //\n<element>&"
        let escaped = "<div>&quot;; throw Error(&#39;ran&#39;); //</div><div>&lt;element&gt;&amp;</div>"
        let create = try run("create", ["folder", "A<B", payload])
        XCTAssertEqual((create["made"] as? [String: String])?["body"], "<div>A&lt;B</div>" + escaped)
        XCTAssertEqual((try run("create", ["folder", "Empty", ""])["made"] as? [String: String])?["body"], "<div>Empty</div>")
        let search = try run("search", ["0", "needle"])
        XCTAssertEqual((search["items"] as? [[String: String]])?.first?["id"], "n")
        XCTAssertEqual(search["unavailable"] as? Int, 1)
        XCTAssertEqual(try run("read", ["locked"])["error"] as? String, "unavailable")
        XCTAssertEqual(try run("inspect", ["n"])["attachments"] as? Int, 0)
        XCTAssertEqual(try run("inspect", ["a"])["attachments"] as? Int, 1)
        XCTAssertEqual(try run("append", ["locked", "10", payload])["error"] as? String, "unavailable")
        XCTAssertEqual(try run("append", ["n", "9", payload])["error"] as? String, "changed")
        XCTAssertEqual(try run("append", ["n", "10", payload])["written"] as? String, "<div>Title</div><div>Body</div>" + escaped)
        let refused = try run("append", ["a", "10", payload])
        XCTAssertEqual(refused["error"] as? String, "attachments")
        XCTAssertNil(refused["written"])
        XCTAssertNil(refused["made"], "no Append.txt attachment is made")
        XCTAssertEqual(try run("append", ["e", "10", "First line"])["written"] as? String, "<div>First line</div>")
        XCTAssertEqual(try run("append", ["w", "10", "Later"])["written"] as? String, "<html><body><div>Title</div><div>Later</div></body></html>")
        let spaced = try run("append", ["e", "10", "  two  spaces\r\n\rthree   in a row &amp; <b>not bold</b>"])
        XCTAssertEqual(spaced["written"] as? String, "<div>&nbsp; two&nbsp; spaces</div><div><br></div><div>three&nbsp;&nbsp; in a row &amp;amp; &lt;b&gt;not bold&lt;/b&gt;</div>")
    }

    func testAppendPassesTheTextAsAScriptArgumentAndExplainsRefusals() throws {
        let text = "Literal \"quotes\", <b>tags</b> and\nnewlines"
        var answer: [String: Any] = ["id": "n", "appended": true]
        let store = AppleEventNoteStore { command, args in
            XCTAssertEqual(command, .append)
            XCTAssertEqual(args, ["n", "42", text])
            return answer
        }
        XCTAssertEqual(try store.run(.append, arguments: ["n", "42", text])["appended"] as? Bool, true)
        answer = ["error": "attachments"]
        XCTAssertThrowsError(try store.run(.append, arguments: ["n", "42", text])) { error in
            XCTAssertEqual(HarnessFailure(error).message, CoreL10n.message("notes.attachments").english)
        }
        answer = ["error": "changed"]
        XCTAssertThrowsError(try store.run(.append, arguments: ["n", "42", text])) { error in
            XCTAssertEqual(HarnessFailure(error).message, CoreL10n.message("macApp.changed").english)
        }
        XCTAssertThrowsError(try store.run(.append, arguments: ["n", text]))
    }
}
