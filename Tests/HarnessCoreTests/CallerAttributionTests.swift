import XCTest
@testable import HarnessCore

final class CallerAttributionTests: XCTestCase {
    private final class Rig {
        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil)
        let guardian = InjectionGuard()
        let notified = Counter()
        let link: AgentLink
        var ownerChat: String? {
            didSet {
                if let ownerChat {
                    _ = try? link.message(chat: ownerChat, text: "hello")
                }
            }
        }

        init() {
            link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: FakeHermes().connect)
            XCTAssertTrue(link.waitUntilReady(timeout: 5))
            guardian.telegramRule = { TelegramCatalog.tool($0)?.rule }
            guardian.ask = { _ in false }
            proxy.tools.guardian = guardian
            proxy.tools.register("mac", FlowHandler { [notified] _, _ in
                notified.increment()
                return .ok(["done": true])
            })
            proxy.tools.attribute = { [link] tool in
                link.activeCaller(tool: tool, wait: 0, resolve: { $0 })
            }
        }

        func notify(origin: String?, privileged: Bool = true) -> (ok: Bool, error: String) {
            let body = #"{"title":"hi","text":"there"}"#
            let line = origin.map { ProxyServer.originPrefix + $0 + "\n" } ?? ""
            let raw = line + "POST /harness/mac/show_notification HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            let reply = exchange(raw, serve: { [proxy] in proxy.serve(fd: $0, privileged: privileged) })
            let object = (try? JSONSerialization.jsonObject(with: Data(reply.body.utf8))) as? [String: Any] ?? [:]
            return (object["ok"] as? Bool == true, object["error"] as? String ?? reply.head)
        }

        func turnedOff(origin: String?, privileged: Bool = true) -> Bool {
            let reply = notify(origin: origin, privileged: privileged)
            return !reply.ok && reply.error.contains("started by an incoming message")
        }

        func program(window: String, known: Bool = true, live: Bool = true) -> String {
            return String(decoding: (try? JSONSerialization.data(withJSONObject: ["known": known, "window": window, "label": "curl", "live": live])) ?? Data(), as: UTF8.self)
        }

        func hook(_ session: String) -> String {
            guardian.turnBegan(session)
            return guardian.openWindowId(session) ?? ""
        }
    }

    private final class Counter {
        private let lock = NSLock()
        private var value = 0

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func increment() {
            lock.lock()
            value += 1
            lock.unlock()
        }
    }

    func testADetachedChildOfAnIncomingMessageHookIsStillTheHooksAfterItsStreamEnded() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        let window = rig.hook("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: window)), "while the hook runs")
        rig.guardian.turnEnded("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: window)), "after the hook's turn ended, before anyone froze its leftovers")
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testAProgramOfAnEndedHookWindowIsNotTheOwnersLastChatEvenWhenNothingElseRuns() {
        let rig = Rig()
        let window = rig.hook("hook-1-5550001")
        rig.guardian.turnEnded("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: window)), "no owner chat to fall back to, and the answer is still not 'unattributed'")
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testTwoOverlappingHooksNeverCallAsTheOwnersChat() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        let first = rig.hook("hook-1-5550001")
        let second = rig.hook("hook-2-5550001")
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: first)))
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: second)))
        rig.guardian.turnEnded("hook-2-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: second)), "the window that ended first stays the hook's")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: first)))
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testAnAmbiguousOrUnknownProgramGetsTheStrictestCandidatesRules() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        rig.proxy.tools.running = { ["owner-chat"] }
        _ = rig.hook("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: InjectionGuard.ambiguousWindow)), "a program from overlapping windows")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "0123456789abcdef")), "a window Dictator never heard of")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", known: false, live: true)), "a program that couldn't be found while a window is live")
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testWithNoCandidateAtAllAnUnidentifiedProgramIsStillRestricted() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "0123456789abcdef")))
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: InjectionGuard.ambiguousWindow)))
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testTheOwnersOwnProgramsKeepWorking() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        _ = rig.hook("hook-1-5550001")
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok, "a background program started from an owner chat after its turn: no taint window, so the owner's attribution")
        XCTAssertTrue(rig.notify(origin: nil).ok, "a call without any program information from the root user: the usual attribution")
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok, "a scheduled task with no chat turn")
        XCTAssertEqual(rig.notified.count, 3)
    }

    func testAProgramThatSentItsCallAndExitedBeforeTheBridgeLookedIsNotTheOwners() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        _ = rig.hook("hook-1-5550001")
        rig.guardian.turnEnded("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", known: false, live: false)), "the last program of a hook's window can exit before it is looked up, leaving its window empty")
        XCTAssertFalse(rig.notify(origin: "not json").ok, "an origin line the bridge garbled is not a clean origin")
        XCTAssertEqual(rig.notified.count, 0)
    }

    func testAProgramOfAWindowDictatorNoLongerKnowsIsNotTheRunningOwnerChat() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        rig.proxy.tools.running = { ["owner-chat"] }
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "0123456789abcdef")), "a taint cgroup whose window was forgotten")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: InjectionGuard.ambiguousWindow)))
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", known: false, live: true)))
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok, "the owner's own windowless program still works")
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testTheBridgeServesOneConnectionAtATimeWhenItsCapIsOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = folder.appendingPathComponent("bridge.py")
        try CallerBridge.script.write(to: bridge, atomically: true, encoding: .utf8)
        let probe = folder.appendingPathComponent("probe.py")
        try #"""
import importlib.util, os, socket, sys, threading, time
os.environ["HARNESS_BRIDGE_CONNECTIONS"] = "1"
listener = socket.socket()
listener.bind(("127.0.0.1", 0))
port = listener.getsockname()[1]
listener.close()
os.environ["HARNESS_BRIDGE_PORT"] = str(port)
spec = importlib.util.spec_from_file_location("bridge", sys.argv[1])
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
bridge.log = lambda text: None
bridge.origin = lambda peer: {"known": False, "window": "", "label": "", "live": False}


def upstream():
    inner, outer = socket.socketpair()

    def answer():
        data = b""
        while b"\r\n\r\n" not in data:
            data += outer.recv(4096)
        outer.sendall(b"HTTP/1.1 200 OK\r\n\r\nok")
        outer.close()

    threading.Thread(target=answer, daemon=True).start()
    return inner


bridge.connect_upstream = upstream
threading.Thread(target=bridge.main, daemon=True).start()
for attempt in range(3):
    for _ in range(100):
        try:
            client = socket.create_connection(("127.0.0.1", port), timeout=5)
            break
        except OSError:
            time.sleep(0.05)
    client.sendall(b"GET /harness/ping HTTP/1.1\r\n\r\n")
    answer = b""
    while True:
        chunk = client.recv(4096)
        if not chunk:
            break
        answer += chunk
    client.close()
    assert answer.endswith(b"ok"), answer
print("ok")
"""#.write(to: probe, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", probe.path, bridge.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, output)
        XCTAssertTrue(output.contains("ok"), output)
    }

    func testACallThroughTheBridgeIsNeverTheRootUsers() {
        let rig = Rig()
        for path in ["/harness/guardian/result", "/harness/egress", "/harness/guardian/claim"] {
            let raw = ProxyServer.originPrefix + rig.program(window: "") + "\nPOST \(path) HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}"
            let reply = exchange(raw, serve: { [proxy = rig.proxy] in proxy.serve(fd: $0, privileged: true) })
            XCTAssertTrue(reply.head.contains("403"), "\(path): \(reply.head)")
        }
    }

    func testAProgramOfATaintedOwnerChatKeepsThatChatsAttributionAfterItsTurn() {
        let rig = Rig()
        rig.ownerChat = "other-owner-chat"
        rig.guardian.turnBegan("owner-chat")
        rig.guardian.noteOutside("owner-chat", privateData: true, because: "telegram/read_messages")
        let window = rig.guardian.openWindowId("owner-chat") ?? ""
        XCTAssertFalse(window.isEmpty)
        rig.guardian.turnEnded("owner-chat")
        XCTAssertTrue(rig.notify(origin: rig.program(window: window)).ok)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testOnlyTheRootBridgeCanNameAProgramAndOnceItDoesEveryOtherCallerIsRestricted() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        XCTAssertTrue(rig.notify(origin: nil, privileged: false).ok, "before the bridge has ever reported, a plain call is attributed as before")
        let forged = rig.notify(origin: rig.program(window: ""), privileged: false)
        XCTAssertFalse(forged.ok, "an agent process can't claim a clean origin: only a reserved vsock port is believed")
        XCTAssertEqual(rig.notified.count, 1)
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        XCTAssertTrue(rig.turnedOff(origin: nil, privileged: false), "a connection that went round the bridge has no origin")
        XCTAssertEqual(rig.notified.count, 2)
    }

    func testTwoHooksAnsweringAtOnceAreNeverThePersonAnswersLastChat() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        _ = try link.message(chat: "owner-chat", text: "hello")
        hermes.hangs = { _ in true }
        let hooks = ["hook-1-5550001", "hook-2-5550001"]
        for key in hooks {
            DispatchQueue.global().async {
                _ = try? link.message(chat: key, text: "go", remember: false, record: false, onDelta: { _ in }, onProgress: { _ in })
            }
        }
        XCTAssertTrue(GroupGates.until { hooks.allSatisfy { link.isRunning(chat: $0) } })
        addTeardownBlock {
            link.runningKeys.forEach { link.cancel(chat: $0) }
        }
        let found = link.activeCaller(tool: "show_notification", wait: 0.05, resolve: { $0 }, deliver: { $0.hasPrefix("hook-1") ? "chat-a" : $0.hasPrefix("hook-2") ? "chat-b" : $0 })
        XCTAssertTrue(found.ambiguous || InjectionGuard.triggeredByOthers(found.session), "\(found)")
        XCTAssertNotEqual(found.session, "owner-chat")
    }

    func testAPinnedCallerWinsOverEveryGuess() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        _ = try link.message(chat: "owner-chat", text: "hello")
        let found = ToolCallScope.run(pinned: "hook-9-1") {
            link.activeCaller(tool: "x", wait: 0, resolve: { $0 }, deliver: { "reports-to-" + $0 })
        }
        XCTAssertEqual(found.session, "hook-9-1")
        XCTAssertEqual(found.chat, "reports-to-hook-9-1")
        XCTAssertEqual(link.activeCaller(tool: "x", wait: 0, resolve: { $0 }).session, "owner-chat", "outside a pinned call nothing changes")
    }

    func testTheOriginLineIsReadOnlyWhenItIsThere() throws {
        let marker = ProxyServer.originPrefix
        let framed = HTTPRequestReader(source: DataSource(Data((marker + "{\"known\":true}\nGET /harness/ping HTTP/1.1\r\n\r\n").utf8)))
        XCTAssertEqual(try framed.readPrefixedLine(prefix: marker), "{\"known\":true}")
        XCTAssertEqual(try framed.readRequest()?.path, "/harness/ping")
        let plain = HTTPRequestReader(source: DataSource(Data("GET /harness/ping HTTP/1.1\r\n\r\n".utf8)))
        XCTAssertNil(try plain.readPrefixedLine(prefix: marker))
        XCTAssertEqual(try plain.readRequest()?.path, "/harness/ping")
        let empty = HTTPRequestReader(source: DataSource(Data()))
        XCTAssertNil(try empty.readPrefixedLine(prefix: marker))
        let endless = HTTPRequestReader(source: DataSource(Data((marker + String(repeating: "a", count: 5000)).utf8)))
        XCTAssertThrowsError(try endless.readPrefixedLine(prefix: marker))
    }

    func testTheGuestBridgeNamesTheProgramBehindEveryConnection() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = folder.appendingPathComponent("bridge.py")
        try CallerBridge.script.write(to: bridge, atomically: true, encoding: .utf8)
        let probe = folder.appendingPathComponent("probe.py")
        try #"""
import importlib.util, json, socket, sys, threading
spec = importlib.util.spec_from_file_location("bridge", sys.argv[1])
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)

bridge.windows_live = lambda: True
bridge.socket_inode = lambda address, port: "77" if port == 1 else None
parents = {10: 9, 9: 8, 8: 1}
windows = {10: "", 9: "", 8: "abc123"}
bridge.taint_window = lambda pid: windows.get(pid)
bridge.parent_of = lambda pid: parents.get(pid, 0)
bridge.label = lambda pid: "curl"
bridge.holders = lambda inode: [10]
assert bridge.origin(("127.0.0.1", 1)) == {"known": True, "window": "abc123", "label": "curl", "live": True}, "an ancestor's window counts for a program that wasn't moved yet"
windows[8] = ""
assert bridge.origin(("127.0.0.1", 1))["window"] == ""
bridge.holders = lambda inode: [10, 20]
windows[20] = "def456"
windows[10] = "abc123"
assert bridge.origin(("127.0.0.1", 1))["window"] == "ambiguous", "a connection shared by programs of two windows is ambiguous"
windows[10] = ""
assert bridge.origin(("127.0.0.1", 1))["window"] == "def456", "one tainted holder taints the connection"
assert bridge.origin(("127.0.0.1", 2)) == {"known": False, "window": "", "label": "", "live": True}, "a program that can't be found is reported as unknown, never as clean"

client_outer, client_inner = socket.socketpair()
upstream_inner, upstream_outer = socket.socketpair()
bridge.connect_upstream = lambda: upstream_inner
bridge.holders = lambda inode: [10]
windows[10] = "abc123"
done = threading.Thread(target=bridge.serve, args=(client_inner, ("127.0.0.1", 1)), daemon=True)
done.start()
client_outer.sendall(b"POST /harness/mac/show_notification HTTP/1.1\r\n\r\n")
seen = b""
while seen.count(b"\n") < 2 or not seen.endswith(b"\r\n\r\n"):
    seen += upstream_outer.recv(4096)
first, rest = seen.split(b"\n", 1)
assert first.startswith(b"HARNESS-ORIGIN "), first
assert json.loads(first[len(b"HARNESS-ORIGIN "):])["window"] == "abc123"
assert rest == b"POST /harness/mac/show_notification HTTP/1.1\r\n\r\n", rest
upstream_outer.sendall(b"HTTP/1.1 200 OK\r\n\r\nok")
upstream_outer.close()
answer = b""
while True:
    chunk = client_outer.recv(4096)
    if not chunk:
        break
    answer += chunk
assert answer == b"HTTP/1.1 200 OK\r\n\r\nok", answer
done.join(5)
assert not done.is_alive()
print("ok")
"""#.write(to: probe, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", probe.path, bridge.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, output)
        XCTAssertTrue(output.contains("ok"), output)
    }

    func testTheBridgeIsInstalledWithOrWithoutInternetAndFallsBackIfItDoesNotStart() {
        for internet in [true, false] {
            let boot = HarnessPlugins.bootScript(internet: internet, whisper: false) ?? ""
            XCTAssertTrue(boot.contains("/etc/systemd/system/harness-bridge.service.d/identity.conf"))
            XCTAssertTrue(boot.contains("systemctl --ignore-dependencies restart harness-bridge.service"), "the gateway that is starting right now isn't restarted with it")
            XCTAssertTrue(boot.contains("the plain bridge is back"))
        }
        XCTAssertTrue(CallerBridge.script.contains("connection = Privileged(10)"), "decisions travel from a reserved vsock port")
        XCTAssertFalse(CallerBridge.script.contains("{{"))
    }

    func testAnUnattributedCallIsRefusedWhileAnIncomingMessageMayStillBeAtWork() {
        let guardian = InjectionGuard()
        guardian.ask = { _ in true }
        let body = Data(#"{"title":"hi","text":"there"}"#.utf8)
        XCTAssertNil(guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "mac", tool: "show_notification", body: body), "nothing tainted ever ran: the usual rules")
        guardian.turnBegan("hook-1-5550001")
        guardian.turnEnded("hook-1-5550001")
        let refused = guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "mac", tool: "show_notification", body: body)
        XCTAssertEqual(refused?.body["ok"] as? Bool, false)
        XCTAssertTrue((refused?.body["error"] as? String ?? "").contains("started by an incoming message"))
        XCTAssertNotNil(guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "tasks", tool: "create_hook", body: Data("{}".utf8)))
        XCTAssertNil(guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "tasks", tool: "list_hooks", body: Data("{}".utf8)), "reading stays open")
        XCTAssertNil(guardian.check(session: "owner-chat", chat: "owner-chat", service: "mac", tool: "show_notification", body: body), "an attributed owner chat is unaffected")
    }
}
