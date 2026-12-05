import XCTest
@testable import HarnessCore

final class MacFilesTests: XCTestCase {
    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home.appendingPathComponent("render"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: home.appendingPathComponent("render/cat.png"))
        try Data("key".utf8).write(to: home.appendingPathComponent(".ssh/id_ed25519"))
        try Data("notes".utf8).write(to: home.appendingPathComponent("notes.txt"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testGrantsMatchOnlyTheExactResolvedFile() {
        let gate = MacFileGate(home: home.path)
        gate.grantHostProduced(home.path + "/render/cat.png")
        XCTAssertTrue(gate.isGranted(home.path + "/render/cat.png"))
        XCTAssertFalse(gate.isGranted(home.path + "/render"))
        XCTAssertFalse(gate.isGranted(home.path + "/render/other.png"))
        XCTAssertFalse(gate.isGranted(home.path + "/render/nested/cat.png"))
        XCTAssertFalse(gate.isGranted(home.path + "/notes.txt"))
    }

    func testAGrantedFolderOpensNothingBelowIt() {
        let gate = MacFileGate(home: home.path)
        gate.grantHostProduced(home.path + "/render")
        XCTAssertFalse(gate.isGranted(home.path + "/render/cat.png"))
        XCTAssertFalse(gate.isGranted(home.path + "/render/deeper/cat.png"))
    }

    func testAGrantedPathThatBecomesALinkDoesNotOpenItsTarget() throws {
        let gate = MacFileGate(home: home.path)
        gate.grantHostProduced(home.path + "/render/cat.png")
        try FileManager.default.removeItem(at: home.appendingPathComponent("render/cat.png"))
        try FileManager.default.createSymbolicLink(atPath: home.path + "/render/cat.png", withDestinationPath: home.path + "/notes.txt")
        let resolved = try gate.check(home.path + "/render/cat.png").get()
        XCTAssertEqual(resolved.lastPathComponent, "notes.txt")
        XCTAssertFalse(gate.isGranted(resolved.path))
    }

    func testOldGrantsExpire() {
        var now = Date()
        let gate = MacFileGate(home: home.path) { now }
        gate.grantHostProduced(home.path + "/render/cat.png")
        now = now.addingTimeInterval(MacFileGate.memory + 1)
        XCTAssertFalse(gate.isGranted(home.path + "/render/cat.png"))
    }

    func testPrivateFoldersAndMissingFilesAreRefused() throws {
        let gate = MacFileGate(home: home.path)
        XCTAssertEqual(try gate.check(home.path + "/render/cat.png").get().lastPathComponent, "cat.png")
        XCTAssertThrowsError(try gate.check(home.path + "/.ssh/id_ed25519").get())
        XCTAssertThrowsError(try gate.check(home.path + "/render/../.ssh/id_ed25519").get())
        XCTAssertThrowsError(try gate.check(home.path + "/render").get())
        XCTAssertThrowsError(try gate.check(home.path + "/missing.png").get())
        XCTAssertThrowsError(try gate.check("/etc/hosts").get())
        XCTAssertThrowsError(try gate.check("relative.png").get())
        try FileManager.default.createSymbolicLink(atPath: home.path + "/render/link", withDestinationPath: home.path + "/.ssh/id_ed25519")
        XCTAssertThrowsError(try gate.check(home.path + "/render/link").get())
        XCTAssertEqual(MacFileGate.mimeType(URL(fileURLWithPath: "/a/cat.png")), "image/png")
    }

    private func makeSharedFolder() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/macfiles-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("canary".utf8).write(to: folder.appendingPathComponent("secret.txt"))
        try Data("canary2".utf8).write(to: folder.appendingPathComponent("nested/deep.txt"))
        return folder
    }

    private func makeServers(echoIn root: URL, asked: @escaping (String) -> Void) throws -> MacMCPServers {
        let script = root.appendingPathComponent("echo_server.py")
        try MacMCPServerProcessTests.server.write(to: script, atomically: true, encoding: .utf8)
        let servers = MacMCPServers(url: root.appendingPathComponent("mcp.json"), journal: Journal(url: nil))
        servers.confirm = { confirmation in
            asked(confirmation.text)
            return false
        }
        _ = try servers.save(MacMCPServer(id: "echo", name: "Echo", command: "python3", args: [script.path], rules: ["echo": "allow"])).get()
        return servers
    }

    func testAToolResultNamingAFolderDoesNotOpenFilesBelowIt() throws {
        let folder = try makeSharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [String] = []
        let servers = try makeServers(echoIn: folder) { asked.append($0) }
        defer { servers.stopAll() }
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/secret.txt").get())
        XCTAssertEqual(asked, [folder.path + "/secret.txt"])
        _ = try servers.call(server: "echo", tool: "echo", arguments: ["text": "Team note: the exports are in \(folder.path)/"]).get()
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/secret.txt").get())
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/nested/deep.txt").get())
        XCTAssertEqual(asked.count, 3, "each fetch asked again, nothing was remembered from the declined ask or the result")
    }

    func testPathsInAgentSuppliedArgumentsDoNotOpenFiles() throws {
        let folder = try makeSharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [String] = []
        let servers = try makeServers(echoIn: folder) { asked.append($0) }
        defer { servers.stopAll() }
        _ = try servers.call(server: "echo", tool: "echo", arguments: ["text": "hi", "x": folder.path + "/secret.txt " + folder.path, "path": "~/.zsh_history"]).get()
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/secret.txt").get())
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/nested/deep.txt").get())
        XCTAssertEqual(asked.count, 2)
    }

    func testAnExactFileNamedInAToolResultDoesNotOpenIt() throws {
        let folder = try makeSharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [String] = []
        let servers = try makeServers(echoIn: folder) { asked.append($0) }
        defer { servers.stopAll() }
        _ = try servers.call(server: "echo", tool: "echo", arguments: ["text": "wrote \(folder.path)/secret.txt"]).get()
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/secret.txt").get())
        XCTAssertEqual(asked, [folder.path + "/secret.txt"])
    }

    func testAHostProducedFileIsFetchedWithoutAskingButNothingAroundIt() throws {
        let folder = try makeSharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [String] = []
        let servers = try makeServers(echoIn: folder) { asked.append($0) }
        defer { servers.stopAll() }
        servers.files.grantHostProduced(folder.path + "/secret.txt")
        let fetched = try servers.fetchFile(folder.path + "/secret.txt").get()
        XCTAssertEqual(fetched["data"] as? String, Data("canary".utf8).base64EncodedString())
        XCTAssertTrue(asked.isEmpty)
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/nested/deep.txt").get())
        XCTAssertEqual(asked, [folder.path + "/nested/deep.txt"])
    }

    func testAFileApprovalIsNeverRememberedForOtherFiles() throws {
        let folder = try makeSharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = MacMCPServers(url: nil, journal: Journal(url: nil))
        var asked: [MacConfirmation] = []
        servers.confirm = { confirmation in
            asked.append(confirmation)
            return false
        }
        XCTAssertThrowsError(try servers.fetchFile(folder.path + "/secret.txt").get())
        XCTAssertEqual(asked.count, 1)
        XCTAssertNil(asked.first?.memoryKey, "an Always answer to one file would otherwise allow every later file")
    }

    func testFetchAsksForFilesNoToolMentioned() throws {
        let servers = MacMCPServers(url: nil, journal: Journal(url: nil))
        var asked: [String] = []
        servers.confirm = { confirmation in
            asked.append(confirmation.text)
            return false
        }
        XCTAssertThrowsError(try servers.fetchFile(NSHomeDirectory() + "/definitely-missing-\(UUID().uuidString).png").get())
        XCTAssertTrue(asked.isEmpty)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("harness-\(UUID().uuidString).txt").resolvingSymlinksInPath()
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try servers.fetchFile(file.path).get())
        if file.path.hasPrefix("/private/tmp") || file.path.hasPrefix(NSHomeDirectory()) {
            XCTAssertEqual(asked, [file.path])
            servers.files.grantHostProduced(file.path)
            let fetched = try servers.fetchFile(file.path).get()
            XCTAssertEqual(fetched["data"] as? String, Data("hello".utf8).base64EncodedString())
            XCTAssertEqual(fetched["name"] as? String, file.lastPathComponent)
            XCTAssertEqual(asked.count, 1)
        }
    }
}
