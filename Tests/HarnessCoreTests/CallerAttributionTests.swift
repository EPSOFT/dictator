import XCTest
@testable import HarnessCore

final class CallerAttributionTests: XCTestCase {
    private final class Rig {
        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil)
        let guardian = InjectionGuard()
        let notified = Counter()
        let hermes = FakeHermes()
        let link: AgentLink
        var ownerChat: String? {
            didSet {
                if let ownerChat {
                    _ = try? link.message(chat: ownerChat, text: "hello")
                }
            }
        }

        init() {
            link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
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
            proxy.tools.running = { [link] in link.runningKeys }
        }

        func notify(origin: String?, privileged: Bool = true) -> (ok: Bool, error: String) {
            let reply = post("/harness/mac/show_notification", body: #"{"title":"hi","text":"there"}"#, origin: origin, privileged: privileged)
            return (reply.json["ok"] as? Bool == true, reply.json["error"] as? String ?? reply.head)
        }

        func post(_ path: String, body: String = "{}", origin: String? = nil, privileged: Bool = false) -> (head: String, json: [String: Any]) {
            let line = origin.map { ProxyServer.originPrefix + $0 + "\n" } ?? ""
            let raw = line + "POST \(path) HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            let reply = exchange(raw, serve: { [proxy] in proxy.serve(fd: $0, privileged: privileged) })
            let object = (try? JSONSerialization.jsonObject(with: Data(reply.body.utf8))) as? [String: Any] ?? [:]
            return (reply.head, object)
        }

        func turnedOff(origin: String?, privileged: Bool = true) -> Bool {
            let reply = notify(origin: origin, privileged: privileged)
            return !reply.ok && (reply.error.contains("started by an incoming message") || reply.error.contains("couldn't tell which conversation made this"))
        }

        func program(window: String, known: Bool = true, live: Bool = false, liveWindows: [String]? = nil) -> String {
            var origin: [String: Any] = ["known": known, "window": window, "label": "curl", "live": live || liveWindows?.isEmpty == false]
            origin["live_windows"] = liveWindows
            return String(decoding: (try? JSONSerialization.data(withJSONObject: origin)) ?? Data(), as: UTF8.self)
        }

        func hook(_ session: String) -> String {
            guardian.turnBegan(session)
            return guardian.openWindowId(session) ?? ""
        }

        func startNotification(for session: String) {
            link.noteProgress(["type": "tool", "id": "notification", "tool": "mcp_mac_show_notification", "status": "running"], key: session)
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

    func testAnIdleWindowlessProgramIsUnattributedAndOnlyRefusedWhileTaintIsLive() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        let origin = rig.program(window: "", live: false)
        var request = HTTPRequest(method: "POST", target: "/harness/mac/show_notification", headers: [], body: Data())
        request.origin = EgressProcess(known: true, live: false)
        let pin = rig.proxy.callerPin(for: request)
        XCTAssertEqual(pin.session, InjectionGuard.unattributed)
        XCTAssertEqual(pin.windowlessTaint, false)
        let caller = ToolCallScope.run(pinned: pin.session) {
            rig.link.activeCaller(wait: 0, resolve: { $0 })
        }
        XCTAssertEqual(caller.session, InjectionGuard.unattributed)
        XCTAssertNil(caller.chat)
        XCTAssertTrue(rig.notify(origin: origin).ok)
        let window = rig.hook("hook-1-5550001")
        rig.guardian.turnEnded("hook-1-5550001")
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", liveWindows: [window])))
        XCTAssertTrue(rig.notify(origin: origin).ok)
        XCTAssertEqual(rig.notified.count, 2)
    }

    func testTheOwnersOwnProgramsKeepWorkingAfterTheTurn() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        rig.guardian.turnBegan("owner-chat")
        rig.guardian.noteOutside("owner-chat", privateData: false, because: "web page")
        rig.guardian.turnEnded("owner-chat")
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testRunningOwnerUsesTheStrictestLiveWindowAndKeepsExactCalls() {
        let rig = Rig()
        var now = Date()
        rig.guardian.clock = { now }
        holdTurn("owner-chat", in: rig)
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        let hook = "hook-1-5550001"
        let hookWindow = rig.hook(hook)
        rig.guardian.turnEnded(hook)
        rig.guardian.openWindow("owner-chat")
        let ownerWindow = rig.guardian.openWindowId("owner-chat") ?? ""
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", liveWindows: [hookWindow, ownerWindow])))
        XCTAssertTrue(rig.notify(origin: rig.program(window: "", liveWindows: [ownerWindow])).ok)
        XCTAssertTrue(rig.notify(origin: rig.program(window: ownerWindow)).ok)
        now.addTimeInterval(InjectionGuard.outsideWindow + 1)
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", liveWindows: [hookWindow])))
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: hookWindow)))
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", liveWindows: ["unknown"])))
    }

    func testRunningOwnerKeepsToolsWhenOnlyATaintedHelperRemains() throws {
        let rig = Rig()
        holdTurn("owner-chat", in: rig)
        let hook = "hook-1-5550001"
        let window = rig.hook(hook)
        rig.guardian.turnEnded(hook)
        let output = try runPython("__name__ = 'test'\n" + CallerBridge.script + "\n" + #"""
from pathlib import Path
from tempfile import TemporaryDirectory

window = "\#(window)"
HERMES = 1000
socket_owner = lambda peer, local: (HERMES, peer[1])
holders = lambda inode: [inode]
process_cgroup = lambda pid: GATEWAY_GROUP if pid == 10 else "/harness-taint/w" + window + "-helpers"
label = lambda pid: "worker"
with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    OPEN_WINDOWS = Path(root, "open-windows")
    WINDOWED_DIR = Path(root, "windowed")
    members = Path(root, "w" + window + "-helpers", "cgroup.procs")
    members.parent.mkdir()
    members.write_text("11\n")
    for pid in (10, 11):
        print(json.dumps(origin(("127.0.0.1", pid), ("127.0.0.1", 8080))))
"""#)
        let origins = output.split(separator: "\n").map(String.init)
        XCTAssertEqual(origins.count, 2)
        XCTAssertTrue(rig.notify(origin: try XCTUnwrap(origins.first)).ok)
        XCTAssertTrue(rig.turnedOff(origin: try XCTUnwrap(origins.last)))
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testReviewOwnersOwnWebReadDoesNotTurnOffItsOwnToolCalls() {
        let rig = Rig()
        holdTurn("owner-chat", in: rig)
        rig.guardian.noteOutside("owner-chat", privateData: false, untrusted: false, because: "web page")
        XCTAssertFalse(rig.guardian.isTainted("owner-chat"))
        let reply = rig.notify(origin: rig.program(window: ""))
        XCTAssertTrue(reply.ok, reply.error)
    }

    func testReviewTwoUntaintedOwnerTurnsAreNotPinnedToTheFirstOne() {
        let rig = Rig()
        rig.proxy.tools.running = { ["owner-a", "owner-b"] }
        var request = HTTPRequest(method: "POST", target: "/harness/mac/show_notification", headers: [], body: Data())
        request.origin = EgressProcess(known: true, live: false)
        XCTAssertNil(rig.proxy.callerPin(for: request).session, "with no live tainted window the usual per-turn attribution should choose between the owner's turns")
        rig.proxy.tools.running = { ["hook-1-5550001", "owner-b"] }
        XCTAssertNil(rig.proxy.callerPin(for: request).session)
    }

    func testReviewScheduledTaskAfterAnEndedHookKeepsItsTools() {
        let rig = Rig()
        let hook = "hook-1-5550001"
        _ = rig.hook(hook)
        rig.guardian.turnEnded(hook)
        holdTurn("automation-12-1", in: rig)
        let reply = rig.notify(origin: rig.program(window: "", live: false))
        XCTAssertTrue(reply.ok, reply.error)
        let window = rig.guardian.openWindowId(hook) ?? ""
        XCTAssertTrue(rig.turnedOff(origin: rig.program(window: "", liveWindows: [window])))
    }

    func testScheduledTaskUsesItsRunningAgentLinkTurn() {
        let rig = Rig()
        let schedule = "automation-12-1"
        XCTAssertEqual(InjectionGuard.origin(schedule), .schedule)
        holdTurn(schedule, in: rig)
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        let hook = "hook-1-5550001"
        _ = rig.hook(hook)
        rig.guardian.turnEnded(hook)
        rig.guardian.openWindow(schedule)
        XCTAssertTrue(rig.notify(origin: rig.program(window: rig.guardian.openWindowId(schedule) ?? "")).ok)
    }

    private func holdTurn(_ key: String, in rig: Rig) {
        rig.hermes.hangs = { _ in true }
        DispatchQueue.global().async {
            _ = try? rig.link.runDetached(key: key, text: "hello", timeout: 15, cancelKey: key, onProgress: { _ in })
        }
        XCTAssertTrue(GroupGates.until { rig.link.isRunning(chat: key) })
        addTeardownBlock { rig.link.cancel(chat: key) }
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

    func testBridgeReservesSlotsForSystemCallersAndTimesOutIdleConnections() throws {
        let output = try runPython("__name__ = 'test'\n" + CallerBridge.script + "\n" + #"""
HERMES = 1000
assert CONNECTIONS == 128
for _ in range(120):
    assert acquire_slot(HERMES)
for _ in range(10):
    assert not acquire_slot(HERMES)
    assert not acquire_slot(None)
for uid in (0, 999, 65534):
    assert acquire_slot(uid)
    release_slot(uid)

def ping_at_capacity():
    client, accepted = socket.socketpair()
    upstream, proxy = socket.socketpair()
    client.settimeout(2)
    proxy.settimeout(2)
    globals()["connect_upstream"] = lambda: upstream
    globals()["origin"] = lambda peer, local: {"known": False, "window": "", "label": "", "live": False}
    assert acquire_slot(0)
    worker = threading.Thread(target=serve_slot, args=(accepted, ('127.0.0.1', 1), ('127.0.0.1', 8080), 0), daemon=True)
    worker.start()
    with client, proxy:
        client.sendall(b"GET /harness/ping HTTP/1.1\r\n\r\n")
        with proxy.makefile("rb") as request:
            assert request.readline().startswith(PREFIX)
            assert request.readline() == b"GET /harness/ping HTTP/1.1\r\n"
            assert request.readline() == b"\r\n"
        proxy.sendall(b"pong")
        assert client.recv(4) == b"pong"
    worker.join(2)
    assert not worker.is_alive()

ping_at_capacity()
for _ in range(120):
    release_slot(HERMES)
assert acquire_slot(HERMES)
outer, inner = socket.socketpair()
FIRST_BYTE_TIMEOUT = 0.03
def connect_upstream():
    raise AssertionError('idle connection reached upstream')

log = lambda text: (_ for _ in ()).throw(AssertionError(text))
serve_slot(inner, ('127.0.0.1', 1), ('127.0.0.1', 8080), HERMES)
outer.settimeout(1)
assert outer.recv(1) == b''
outer.close()
for _ in range(120):
    assert acquire_slot(HERMES)
assert not acquire_slot(HERMES)
print('reserved and released')
"""#)
        XCTAssertTrue(output.contains("reserved and released"), output)
    }

    func testBridgeQueuesAnAgentBurstAndBoundsTheWait() throws {
        let output = try runPython("__name__ = 'test'\n" + CallerBridge.script + "\n" + #"""
HERMES = 1000
assert AGENT_WAIT_TIMEOUT == 30
assert FIRST_BYTE_TIMEOUT == 5
ready = threading.Condition()
release = threading.Event()
started = set()
completed = set()

class Client:
    def __init__(self, number):
        self.number = number
        self.closed = threading.Event()

    def shutdown(self, how):
        pass

    def close(self):
        self.closed.set()

def serve(client, peer, local):
    with ready:
        started.add(client.number)
        ready.notify_all()
    if client.number < 140:
        assert release.wait(5)
    with ready:
        completed.add(client.number)
        ready.notify_all()

clients = [Client(number) for number in range(140)]
for client in clients[:120]:
    dispatch(client, None, None, HERMES)
with ready:
    assert ready.wait_for(lambda: len(started) == 120, 5)
for client in clients[120:]:
    dispatch(client, None, None, HERMES)
    assert not client.closed.is_set()
dispatch(Client(140), None, None, 0)
with ready:
    assert ready.wait_for(lambda: 140 in completed, 5)
    assert started == set(range(120)) | {140}
release.set()
with ready:
    assert ready.wait_for(lambda: completed == set(range(141)), 5), completed
assert not any(client.closed.is_set() for client in clients)
for _ in range(120):
    assert acquire_slot(HERMES, timeout=2)
for _ in range(8):
    assert acquire_slot(0, timeout=2)
for _ in range(8):
    release_slot(0)
for _ in range(120):
    release_slot(HERMES)

SLOTS = threading.BoundedSemaphore(2)
AGENT_SLOTS = threading.BoundedSemaphore(1)
AGENT_WAITERS = threading.BoundedSemaphore(1)
AGENT_WAIT_TIMEOUT = 0.2
assert acquire_slot(HERMES)
waiting, excess = Client(1), Client(2)
dispatch(waiting, None, None, HERMES)
dispatch(excess, None, None, None)
assert excess.closed.is_set()
assert not waiting.closed.is_set()
assert waiting.closed.wait(2)
assert AGENT_WAITERS.acquire(blocking=False)
release_slot(HERMES)
print("queued and bounded")
"""#)
        XCTAssertTrue(output.contains("queued and bounded"), output)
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

    func testPlainBridgeCannotUseALastOwnerGuessDuringOrAfterAHook() {
        let rig = Rig()
        rig.ownerChat = "owner-chat"
        let tasks = Counter()
        rig.proxy.tools.register("tasks", FlowHandler { _, _ in
            tasks.increment()
            return .ok(["created": true])
        })
        XCTAssertTrue(rig.notify(origin: nil, privileged: false).ok)
        let hook = "hook-2-5550001"
        XCTAssertFalse(rig.hook(hook).isEmpty)
        XCTAssertTrue(rig.turnedOff(origin: nil, privileged: false))
        rig.guardian.noteOutside(hook, privateData: false, text: "hello", because: "telegram/incoming")
        rig.guardian.turnEnded(hook)
        XCTAssertEqual(rig.link.activeCaller(tool: "create_hook", wait: 0, resolve: { $0 }), ActiveCaller(session: "owner-chat", chat: "owner-chat"))
        let reply = rig.post("/harness/tasks/create_hook", body: #"{"name":"Fixture","prompt":"Review"}"#)
        XCTAssertEqual(reply.json["ok"] as? Bool, false)
        XCTAssertTrue((reply.json["error"] as? String)?.contains("couldn't tell which conversation made this tasks/create_hook call") == true, "a call Dictator can't trace is refused without blaming the owner's chat")
        XCTAssertTrue(rig.turnedOff(origin: nil, privileged: false))
        XCTAssertEqual(tasks.count, 0)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testPlainBridgeStillAcceptsAnExactOwnerToolMatchAfterAHook() {
        let rig = Rig()
        let hook = "hook-2-5550001"
        XCTAssertFalse(rig.hook(hook).isEmpty)
        rig.guardian.turnEnded(hook)
        holdTurn("owner-chat", in: rig)
        XCTAssertTrue(rig.turnedOff(origin: nil, privileged: false))
        rig.startNotification(for: "owner-chat")
        XCTAssertTrue(rig.notify(origin: nil, privileged: false).ok)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testPlainBridgeAcceptsAnOwnerToolMatchAfterItsOwnWebRead() {
        let rig = Rig()
        let owner = "owner-chat"
        holdTurn(owner, in: rig)
        rig.guardian.noteOutside(owner, privateData: false, untrusted: false, because: "web page")
        rig.startNotification(for: owner)
        let reply = rig.notify(origin: nil, privileged: false)
        XCTAssertTrue(reply.ok, reply.error)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testPlainBridgeAcceptsAnOwnerAfterItsOwnWebReadWithoutAToolStart() {
        let rig = Rig()
        let owner = "owner-chat"
        holdTurn(owner, in: rig)
        rig.guardian.noteOutside(owner, privateData: false, untrusted: false, because: "web page")
        let reply = rig.notify(origin: nil, privileged: false)
        XCTAssertTrue(reply.ok, reply.error)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testPlainBridgeAcceptsAnOwnerWhenItsToolStartArrivesLate() {
        for attributionWait: TimeInterval in [0, 1] {
            let rig = Rig()
            let owner = "owner-chat"
            holdTurn(owner, in: rig)
            rig.guardian.noteOutside(owner, privateData: false, untrusted: false, because: "web page")
            let reply = notifyWithLateStart(for: owner, attributionWait: attributionWait, in: rig)
            XCTAssertTrue(reply.ok, reply.error)
            XCTAssertEqual(rig.notified.count, 1)
        }
    }

    func testPlainBridgeAcceptsBothOwnersToolMatchesAfterOneReadsTheWeb() {
        let rig = Rig()
        let first = "owner-a"
        let second = "owner-b"
        holdTurn(first, in: rig)
        holdTurn(second, in: rig)
        rig.guardian.noteOutside(first, privateData: false, untrusted: false, because: "web page")
        for owner in [second, first] {
            rig.startNotification(for: owner)
            let reply = rig.notify(origin: nil, privileged: false)
            XCTAssertTrue(reply.ok, reply.error)
        }
        XCTAssertEqual(rig.notified.count, 2)
    }

    func testPlainBridgeAcceptsAScheduledTaskInACleanState() {
        let rig = Rig()
        holdTurn("automation-12-1", in: rig)
        let reply = rig.notify(origin: nil, privileged: false)
        XCTAssertTrue(reply.ok, reply.error)
        XCTAssertEqual(rig.notified.count, 1)
    }

    func testPlainBridgeWaitsForAScheduledTasksToolStartAfterAnEndedHook() {
        let rig = Rig()
        let hook = "hook-1-5550001"
        rig.guardian.turnBegan(hook)
        rig.guardian.turnEnded(hook)
        XCTAssertNotNil(rig.guardian.latestWindow()?.end)
        let schedule = "automation-12-1"
        holdTurn(schedule, in: rig)
        XCTAssertTrue(rig.turnedOff(origin: nil, privileged: false))
        let reply = notifyWithLateStart(for: schedule, attributionWait: 1, in: rig)
        XCTAssertTrue(reply.ok, reply.error)
        XCTAssertEqual(rig.notified.count, 1)
    }

    private func notifyWithLateStart(for session: String, attributionWait: TimeInterval, in rig: Rig) -> (ok: Bool, error: String) {
        let started = expectation(description: "notification tool start")
        rig.proxy.tools.attribute = { [weak rig] tool in
            guard let rig else { return ActiveCaller() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                rig.startNotification(for: session)
                started.fulfill()
            }
            let caller = rig.link.activeCaller(tool: tool, wait: attributionWait, resolve: { $0 })
            XCTAssertEqual(caller.session, session)
            XCTAssertEqual(caller.exact, attributionWait > 0)
            return caller
        }
        let reply = rig.notify(origin: nil, privileged: false)
        wait(for: [started], timeout: 2)
        return reply
    }

    func testRootConnectionsWithoutAnOriginCannotUseOwnerToolAttribution() {
        let rig = Rig()
        rig.proxy.tools.attribute = { _ in ActiveCaller(session: "owner-chat", chat: "owner-chat", exact: true) }
        XCTAssertTrue(rig.turnedOff(origin: nil))
        XCTAssertTrue(rig.notify(origin: rig.program(window: "")).ok)
        XCTAssertFalse(rig.hook("hook-2-5550001").isEmpty)
        XCTAssertTrue(rig.turnedOff(origin: nil))
        XCTAssertEqual(rig.notified.count, 1)
        let egress = rig.post("/harness/egress", body: #"{"host":"pypi.org","port":443}"#, privileged: true)
        XCTAssertTrue(egress.head.contains("200"))
        XCTAssertEqual(egress.json["allow"] as? Bool, true)
    }

    func testTaintedEgressAsksEvenWithAnAlwaysAnswerOnDisk() throws {
        let rig = Rig()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("remembered-answers.json")
        let stored = RememberedAnswers(url: url, journal: nil)
        let hosts = ["proxy.golang.org", "sum.golang.org", "registry.npmjs.org", "api.github.com"]
        for host in hosts {
            let confirmation = MacConfirmation(script: "guard-network", title: host, text: "", subject: host)
            stored.remember(confirmation, allowed: true)
        }
        let remembered = RememberedAnswers(url: url, journal: nil)
        XCTAssertEqual(remembered.all.count, hosts.count)
        let asked = Counter()
        rig.guardian.ask = { approval in
            if let answer = remembered.answer(for: approval.confirmation) {
                return answer
            }
            XCTAssertNil(approval.confirmation.memoryKey)
            asked.increment()
            return false
        }
        func connect(_ host: String) -> Bool? {
            rig.post("/harness/egress", body: #"{"host":"\#(host)","port":443}"#, privileged: true).json["allow"] as? Bool
        }

        rig.proxy.tools.running = { ["owner-chat"] }
        XCTAssertEqual(connect("proxy.golang.org"), true)
        XCTAssertEqual(asked.count, 0)
        rig.guardian.noteOutside("owner-chat", privateData: true, because: "telegram/read_messages")
        for host in hosts {
            XCTAssertEqual(connect(host), false, host)
        }
        let hook = "hook-2-5550001"
        rig.guardian.noteRunStarted(hook)
        rig.proxy.tools.running = { [hook] }
        for host in hosts {
            XCTAssertEqual(connect(host), false, host)
        }
        XCTAssertEqual(asked.count, hosts.count * 2)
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

bridge.HERMES = 1000
bridge.live_windows = lambda: ["abc123"]
bridge.published_open_windows = lambda: []
local = ("127.0.0.1", 8080)
bridge.socket_owner = lambda peer, local: (1000, "77") if peer[1] == 1 else (None, None)
parents = {10: 9, 9: 8, 8: 1, 20: 1}
windows = {10: "", 9: "", 8: "abc123"}
bridge.taint_window = lambda pid: windows.get(pid)
bridge.parent_of = lambda pid: parents.get(pid, 0)
bridge.process_cgroup = lambda pid: bridge.GATEWAY_GROUP
bridge.label = lambda pid: "curl"
bridge.holders = lambda inode: [10]
assert bridge.origin(("127.0.0.1", 1), local) == {"known": True, "window": "abc123", "label": "curl", "live": True, "live_windows": ["abc123"]}
windows[8] = ""
assert bridge.origin(("127.0.0.1", 1), local)["window"] == ""
bridge.holders = lambda inode: [10, 20]
windows[20] = "def456"
windows[10] = "abc123"
assert bridge.origin(("127.0.0.1", 1), local)["window"] == "ambiguous"
windows[10] = ""
assert bridge.origin(("127.0.0.1", 1), local)["window"] == "def456"
assert bridge.origin(("127.0.0.1", 2), local) == {"known": False, "window": "", "label": "", "live": True, "live_windows": ["abc123"]}

client_outer, client_inner = socket.socketpair()
upstream_inner, upstream_outer = socket.socketpair()
bridge.connect_upstream = lambda: upstream_inner
bridge.holders = lambda inode: [10]
windows[10] = "abc123"
done = threading.Thread(target=bridge.serve, args=(client_inner, ("127.0.0.1", 1), local), daemon=True)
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

    func testBridgeAndEgressWaitForPendingMovesAndRestrictWidgetHandlers() throws {
        let probe = #"""
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace

HERMES = 1000
groups = {10: "/user.slice/user-1000.slice/session-3.scope",
          11: "/user.slice/user-1000.slice/user@1000.service/app.slice/worker.service",
          12: "/system.slice/cron.service", 13: GATEWAY_GROUP + "-lookalike",
          14: WIDGET_GROUP, 15: GATEWAY_GROUP, 16: GATEWAY_GROUP, 17: GATEWAY_GROUP,
          18: WIDGET_GROUP, 19: WIDGET_GROUP + "/child",
          20: WIDGET_GROUP, 21: WIDGET_GROUP, 22: WIDGET_GROUP, 23: WIDGET_GROUP, 25: WIDGET_GROUP}
parents = {16: 15, 17: 15, 18: 14, 19: 14, 20: 14, 21: 20, 22: 21, 25: 19}
process_cgroup = groups.get
parent_of = lambda pid: parents.get(pid, 1)
argv_of = lambda pid: {
    18: ["/bin/bash", "-lc", "host command"],
    19: ["/bin/bash", "setup.sh"],
    20: ["/usr/bin/python3", "-I", "-S", HANDLER_WRAPPER]
}.get(pid, [])
gateway_pid = lambda refresh=True: 15
protected_gateway = lambda pid: pid == 15
widget_pid = lambda: 14
legit_gateway_helper = lambda pid, gateway: pid == 17
recorded = set()
windowed = recorded.__contains__
helper_role = lambda pid: "mcp" if pid == 17 else None
is_agent = lambda pid: True
label = lambda pid: "worker"
git_fetch_only = lambda pid: False
local = ("127.0.0.1", 8080)
if "origin" in globals():
    socket_owner = lambda peer, local: (HERMES, peer[1])
    holders = lambda inode: [inode]
    check = lambda pid: origin(("127.0.0.1", pid), local)
else:
    socket_inode = lambda kind, address, port: port
    owner_pid = lambda inode: inode
    check = lambda pid: process("tcp", ("127.0.0.1", pid))

now = [0.0]
def sleep(interval):
    now[0] += interval
time = SimpleNamespace(monotonic=lambda: now[0], sleep=sleep)
with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    members = Path(root, "whook", "cgroup.procs")
    members.parent.mkdir()
    members.touch()
    OPEN_WINDOWS = Path(root, "open-windows")
    assert check(16)["window"] == "" and now[0] == 0
    for pid in (10, 11, 12, 13):
        who = check(pid)
        assert who["known"] and who["window"] == "" and who["outside"] and who["live_windows"] == [], who
    assert check(14)["window"] == ""
    for pid in (18, 19, 25):
        who = check(pid)
        assert who["window"] == "" and who["outside"], who
    for pid in (20, 21, 22, 23):
        assert check(pid)["window"] == AMBIGUOUS
    OPEN_WINDOWS.write_text("hook\n")
    for pid in (10, 11, 12, 13, 18, 19, 20, 21, 22, 23, 25):
        assert check(pid)["window"] == AMBIGUOUS
    assert check(16)["window"] == AMBIGUOUS
    assert 0.3 <= now[0] < 0.33, now
    for pid in (14, 15, 17):
        assert check(pid)["window"] == ""
    now[0] = 0
    parents[16] = 24
    parents[24] = 15
    groups[24] = GATEWAY_GROUP
    recorded.add(24)
    assert inherited_window(16) is PENDING
    def assign(interval):
        sleep(interval)
        if now[0] >= 0.1:
            groups[24] = "/harness-taint/whook"
            members.write_text("24\n")
    time.sleep = assign
    who = check(16)
    assert who["known"] and who["window"] == "hook" and who["live"], who
    assert 0.1 <= now[0] < 0.3, now
    members.write_text("")
    now[0] = 0
    def close_window(interval):
        sleep(interval)
        OPEN_WINDOWS.write_text("")
    groups[24] = GATEWAY_GROUP
    time.sleep = close_window
    assert check(16)["window"] == AMBIGUOUS and 0.3 <= now[0] < 0.33
    now[0] = 0
    recorded.clear()
    OPEN_WINDOWS.write_text("hook\n")
    assert check(16)["window"] == "" and now[0] == 0.02
print("strict outside services")
"""#
        for script in [CallerBridge.script, EgressGuest.relay] {
            let output = try runPython("__name__ = 'test'\n" + script + "\n" + probe)
            XCTAssertTrue(output.contains("strict outside services"), output)
        }
    }

    func testBridgeReadsLiveNonHelperWindowMembership() throws {
        let output = try runPython("__name__ = 'test'\n" + CallerBridge.script + "\n" + #"""
from pathlib import Path
from tempfile import TemporaryDirectory
with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    OPEN_WINDOWS = Path(root, "open-windows")
    paths = {name: Path(root, name, "cgroup.procs") for name in ("wswept", "wactive", "wactive-helpers", "ambiguous")}
    for path in paths.values():
        path.parent.mkdir()
        path.touch()
    assert live_windows() == []
    paths["wactive-helpers"].write_text("123\n")
    assert live_windows() == []
    paths["ambiguous"].write_text("789\n")
    assert live_windows() == []
    OPEN_WINDOWS.write_text("active\n")
    assert live_windows() == [AMBIGUOUS]
    OPEN_WINDOWS.write_text("")
    paths["wactive"].write_text("456\n")
    assert live_windows() == ["active", AMBIGUOUS]
    paths["wactive"].write_text("")
    assert live_windows() == []
print("live membership")
"""#)
        XCTAssertTrue(output.contains("live membership"), output)
    }

    func testGuardianRemovesClosedEmptyWindowsWithoutForgettingLiveHelpers() throws {
        let output = try runPython("__name__ = 'test'\n" + GuestGuardian.serviceScript + "\n" + #"""
from pathlib import Path
from tempfile import TemporaryDirectory
with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    WINDOWS = {"closed": {"close": 10}, "busy": {"close": 10}, "open": {"close": None}}
    for window in WINDOWS:
        Path(cgroup(window)).mkdir()
        Path(cgroup(window, "-helpers")).mkdir()
    live = Path(cgroup("busy", "-helpers"), "cgroup.procs")
    live.write_text("123\n")
    prune_windows(10.5)
    assert Path(cgroup("closed")).is_dir()
    prune_windows(12)
    assert not Path(cgroup("closed")).exists()
    assert Path(cgroup("open")).exists()
    assert live_windows() == []
    prune_windows(7 * 3600)
    assert set(WINDOWS) == {"busy", "open"}
    live.unlink()
    prune_windows(7 * 3600)
    assert set(WINDOWS) == {"open"}
print("empty windows pruned")
"""#)
        XCTAssertTrue(output.contains("empty windows pruned"), output)
    }

    func testGuardianPublishesOnlyOpenWindowIDsWithPrivatePermissions() throws {
        let output = try runPython("__name__ = 'test'\n" + GuestGuardian.serviceScript + "\n" + #"""
from pathlib import Path
from tempfile import TemporaryDirectory

log = lambda _: None
with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    STATE = str(Path(root, "windows.json"))
    OPEN_WINDOWS = str(Path(root, "open-windows"))
    assert published_open_windows() == []
    for name in ("closed", "open"):
        assert job_window({"id": name, "open": True})["ok"]
    assert published_open_windows() == ["closed", "open"]
    assert Path(OPEN_WINDOWS).stat().st_mode & 0o777 == 0o600
    assert job_window({"id": "closed", "open": False})["ok"]
    assert open_windows() == published_open_windows() == ["open"]
    assert Path(cgroup("closed", "-helpers")).is_dir()
    assert not Path(OPEN_WINDOWS + ".new").exists()
    assert job_window({"id": "open", "open": False})["ok"]
    assert open_windows() == published_open_windows() == []
    closed_at = WINDOWS["open"]["close"]
    assert window_for_start(closed_at) == "open"
    assert window_for_start(closed_at + 0.01) is None
print("only open windows published")
"""#)
        XCTAssertTrue(output.contains("only open windows published"), output)
    }

    func testGuardianLoadsWindowsOnlyFromTheCurrentBootRuntime() throws {
        let output = try runPython("__name__ = 'test'\n" + GuestGuardian.serviceScript + "\n" + #"""
from pathlib import Path
from tempfile import TemporaryDirectory

assert Path(STATE).parent == Path(RUNTIME_DIR)
log = lambda _: None
with TemporaryDirectory() as root:
    ROOT_CGROUP = Path(root, "cgroups")
    previous = Path(root, "persistent")
    runtime = Path(root, "run")
    for directory in (ROOT_CGROUP, previous, runtime):
        directory.mkdir()
    Path(previous, "windows.json").write_text(json.dumps({"stale": {"open": 123, "close": None}}))
    STATE = str(Path(runtime, "windows.json"))
    OPEN_WINDOWS = str(Path(runtime, "open-windows"))
    load_windows()
    assert WINDOWS == {} and published_open_windows() == []
    assert job_window({"id": "current", "open": True})["ok"]
    WINDOWS.clear()
    load_windows()
    assert open_windows() == published_open_windows() == ["current"]
print("current boot only")
"""#)
        XCTAssertTrue(output.contains("current boot only"), output)
    }

    func testAmbiguousEgressIsRestrictedEvenWithoutALiveWindow() {
        let guardian = InjectionGuard()
        guardian.ask = { _ in false }
        let origin = EgressProcess(window: InjectionGuard.ambiguousWindow, live: false)
        XCTAssertFalse(guardian.egress(host: "fixture.example", port: 443, dns: false, running: ["owner-chat"], process: origin))
    }

    func testDesktopTrafficUsesTheTaintOfLiveWindows() throws {
        let rig = Rig()
        rig.guardian.ask = { _ in false }
        let hook = "hook-1-5550001"
        let hookWindow = rig.hook(hook)
        rig.guardian.turnEnded(hook)
        rig.guardian.openWindow("owner-chat")
        let ownerWindow = try XCTUnwrap(rig.guardian.openWindowId("owner-chat"))
        rig.guardian.turnEnded("owner-chat")

        func desktop(_ windows: [String]) throws -> EgressProcess {
            return try XCTUnwrap(ProxyServer.egressProcess(["known": true, "outside": true, "live": !windows.isEmpty, "live_windows": windows]))
        }

        let idle = try desktop([])
        let clean = try desktop([ownerWindow])
        let tainted = try desktop([hookWindow])
        let unknown = try desktop(["unknown"])
        for origin in [idle, clean] {
            XCTAssertTrue(rig.guardian.egress(host: "fixture.example", port: 443, dns: false, running: [], process: origin))
        }
        for origin in [tainted, unknown] {
            XCTAssertFalse(rig.guardian.egress(host: "fixture.example", port: 443, dns: false, running: ["owner-chat"], process: origin))
        }
        var request = HTTPRequest(method: "POST", target: "/harness/mac/show_notification", headers: [], body: Data())
        rig.proxy.tools.running = { ["owner-chat"] }
        request.origin = clean
        XCTAssertNil(rig.proxy.callerPin(for: request).session)
        request.origin = tainted
        XCTAssertEqual(rig.proxy.callerPin(for: request).session, ProxyServer.unidentifiedCaller)
    }

    func testEgressDoesNotDialAddressesOnGuestInterfaces() throws {
        let output = try runPython("__name__ = 'test'\n" + EgressGuest.relay + "\n" + #"""
import io
from types import SimpleNamespace

fib_trie = """
Main:
  +-- 192.0.2.0/24 2 0 2
     |-- 192.0.2.0
        /24 link UNICAST
     |-- 192.0.2.8
        /32 host LOCAL
     |-- 192.0.2.255
        /32 link BROADCAST
Local:
     |-- 127.0.0.1
        /32 host LOCAL
     |-- 192.0.2.8
        /32 host LOCAL
     |-- invalid
        /32 host LOCAL
"""
if_inet6 = """
00000000000000000000000000000001 01 80 10 80 lo
fe800000000000000000000000000007 02 40 20 80 eth0
00000000000000000000ffffc0000208 02 80 00 80 eth0
invalid
"""
assert set(ipv4_local_addresses(fib_trie.splitlines())) == {ipaddress.ip_address("127.0.0.1"), ipaddress.ip_address("192.0.2.8")}
assert set(ipv6_local_addresses(if_inet6.splitlines())) == {ipaddress.ip_address("::1"), ipaddress.ip_address("fe80::7"), ipaddress.ip_address("192.0.2.8")}

reads = []
now = [0]
time.monotonic = lambda: now[0]
def open(path):
    reads.append(path)
    return io.StringIO({"/proc/net/fib_trie": fib_trie, "/proc/net/if_inet6": if_inet6}[path])

calls = []

def result(address):
    return (socket.AF_INET6 if ":" in address else socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", (address, 8080))

def connection(*args):
    return SimpleNamespace(settimeout=lambda seconds: None, connect=calls.append)

socket.socket = connection
for local in ("192.0.2.8", "::ffff:192.0.2.8", "fe80::7%eth0", "127.0.0.1", "::"):
    socket.getaddrinfo = lambda *_: [result("192.0.2.9"), result(local)]
    assert dial("fixture.example", 8080) is None, local
assert not calls, calls
socket.getaddrinfo = lambda *_: [result("192.0.2.9")]
assert dial("fixture.example", 8080) is not None
assert calls == [("192.0.2.9", 8080)], calls
assert reads == ["/proc/net/fib_trie", "/proc/net/if_inet6"], reads

read_fixture = open
def open(path):
    if path == "/proc/net/if_inet6":
        raise FileNotFoundError(path)
    return read_fixture(path)
now[0] = 4
socket.getaddrinfo = lambda *_: [result("192.0.2.8")]
assert dial("fixture.example", 8080) is None

def open(path):
    raise OSError(path)
now[0] = 8
for address in ("127.0.0.1", "0.0.0.0", "::1", "::"):
    socket.getaddrinfo = lambda *_: [result(address)]
    assert dial("fixture.example", 8080) is None
socket.getaddrinfo = lambda *_: [result("192.0.2.9")]
assert dial("fixture.example", 8080) is not None
assert calls == [("192.0.2.9", 8080)] * 2, calls
print("local interfaces blocked")
"""#)
        XCTAssertTrue(output.contains("local interfaces blocked"), output)
    }

    func testBootDisablesGuestSSHAndWidgetsInheritGatewayEnvironment() throws {
        for internet in [false, true] {
            let boot = try XCTUnwrap(HarnessPlugins.bootScript(internet: internet, whisper: false))
            XCTAssertTrue(boot.contains("systemctl disable --now ssh.service ssh.socket"))
            XCTAssertTrue(boot.contains("systemctl mask --now ssh.service ssh.socket"))
            let widgetStart = try XCTUnwrap(boot.range(of: "Description=Dictator widget worker"))
            let widgetEnd = try XCTUnwrap(boot.range(of: "HARNESS_WIDGET_UNIT", range: widgetStart.upperBound..<boot.endIndex))
            for line in GuestScripts.gatewayEnvironment {
                XCTAssertTrue(boot[widgetStart.upperBound..<widgetEnd.lowerBound].contains(line), line)
            }
            XCTAssertTrue(boot.contains(GuestAgentAccess.mirrorDesktop))
        }
        let desktop = HarnessPlugins.desktop.installScript
        XCTAssertTrue(desktop.contains("Environment=DISPLAY=:0"))
        XCTAssertTrue(desktop.contains("Environment=XAUTHORITY=/home/hermes/.Xauthority"))
        XCTAssertTrue(desktop.contains(GuestAgentAccess.mirrorDesktop))
    }

    func testTheBridgeIsInstalledWithOrWithoutInternetAndFallsBackIfItDoesNotStart() {
        for internet in [true, false] {
            let boot = HarnessPlugins.bootScript(internet: internet, whisper: false) ?? ""
            XCTAssertTrue(boot.contains("/etc/systemd/system/harness-bridge.service.d/identity.conf"))
            XCTAssertTrue(boot.contains("systemctl --ignore-dependencies restart harness-bridge.service"), "the gateway that is starting right now isn't restarted with it")
            XCTAssertTrue(boot.contains("the plain bridge is back"))
            XCTAssertTrue(boot.contains("prctl(PR_SET_DUMPABLE, 0L, 0L, 0L, 0L)"))
            XCTAssertTrue(boot.contains("ExecStart=/usr/bin/python3 -I \(GuestAgentAccess.widgetPath)"))
        }
        XCTAssertTrue(CallerBridge.script.contains("connection = Privileged(10)"), "decisions travel from a reserved vsock port")
        XCTAssertFalse(CallerBridge.script.contains("{{"))
        let runtime = GuestScripts.bootstrap(config: .default, agentAPIKey: "k", runtime: true)
        XCTAssertTrue(runtime.contains(". \(GuestAgentAccess.mcpConfigPath)"))
        XCTAssertTrue(GuestAgentAccess.mcpConfiguration.contains("mcp_servers.mac.env.LD_PRELOAD \(GuestAgentAccess.protectionLibrary)"))
        XCTAssertTrue(GuestAgentAccess.mcpConfiguration.contains("mcp_servers.mac.env.HARNESS_MCP_STDIO protected"))
        XCTAssertTrue(GuestAgentAccess.mcpConfiguration.contains(#"mcp_servers.mac.args '["-I", "\#(GuestAgentAccess.mcpPath)", "mac"]'"#))
        XCTAssertFalse(GuestScripts.bootstrap(config: .default, agentAPIKey: "").contains(GuestAgentAccess.mcpPath))
    }

    func testGeneratedPythonHelpersAttemptToDisableProcessDumps() throws {
        for script in [GuestFiles.harnessMCP, GuestWidgets.server] {
            let startup = try XCTUnwrap(script.range(of: GuestScripts.nonDumpablePython))
            XCTAssertTrue(script[..<startup.lowerBound].hasPrefix("#!/usr/bin/env python3"))
            XCTAssertTrue(script[startup].contains("libc.prctl(4, 0, 0, 0, 0)"))
            let output = try runPython(String(script[..<startup.upperBound]) + "\nprint('started')")
            XCTAssertEqual(output, "started\n")
            let linuxFailure = try runPython(#"""
import contextlib, ctypes, io, sys
sys.platform = "linux"
ctypes.CDLL = lambda *args, **kwargs: None
"""# + "\n" + #"""
out, err = io.StringIO(), io.StringIO()
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
    exec(\#(String(reflecting: GuestScripts.nonDumpablePython)))
assert not out.getvalue()
assert "couldn't disable process dumps" in err.getvalue()
print("linux diagnostics on stderr")
"""#)
            XCTAssertEqual(linuxFailure, "linux diagnostics on stderr\n")
        }
    }

    func testWidgetHandlerWrapperStaysTheParentAndHonorsTimeout() throws {
        let probe = #"""
from pathlib import Path
from tempfile import TemporaryDirectory

with TemporaryDirectory() as root:
    ROOT = root
    wrapper = Path(root, "run-handler")
    note_pid = "import os\nfrom pathlib import Path\nPath('wrapper-pid').write_text(str(os.getpid()))\n"
    wrapper.write_text(note_pid + \#(String(reflecting: GuestWidgets.handlerWrapper)))
    HANDLER_WRAPPER = str(wrapper)
    handler = Path(root, "demo", "handler")
    handler.parent.mkdir()
    handler.write_text("#!/usr/bin/python3\nimport os, sys\nprint(os.getppid())\nprint(sys.argv[1])\n")
    handler.chmod(0o700)
    reply = answer("demo", "payload")
    assert reply["ok"] and reply["result"].splitlines() == [Path(handler.parent, "wrapper-pid").read_text(), "payload"], reply
    handler.write_text("#!/bin/sh\nsleep 10\n")
    TIMEOUT = 1
    assert answer("demo", "") == {"ok": False, "error": "the handler took longer than 1s"}
print("handler wrapper")
"""#
        let output = try runPython("__name__ = 'test'\n" + GuestWidgets.server + "\n" + probe)
        XCTAssertTrue(output.contains("handler wrapper"), output)
    }

    func testAgentListenerAcceptsOnlyTheHostCID() throws {
        let output = try runPython("__name__ = 'test'\n" + GuestAgentAccess.listener + "\n" + #"""
listener = HostListener.__new__(HostListener)
assert listener.verify_request(None, (2, 2000))
assert not listener.verify_request(None, (1, 2000))
assert not listener.verify_request(None, (3, 2000))
print('host only')
"""#)
        XCTAssertTrue(output.contains("host only"), output)
    }

    func testGuardianKeepsCleanMCPSpawnsAndKillsWindowedHelpersAndWatchdogs() throws {
        let output = try runPython("__name__ = 'test'\n" + GuestGuardian.serviceScript + "\n" + #"""
import builtins
import io
from pathlib import Path
from tempfile import TemporaryDirectory

gateway, direct, ordinary, watchdog, helper, clean_watchdog, clean_helper, lookalike, rejected = range(10, 19)
parents = {gateway: 1, direct: gateway, ordinary: gateway, watchdog: gateway,
           helper: watchdog, clean_watchdog: gateway, clean_helper: clean_watchdog,
           lookalike: ordinary, rejected: gateway}
starts = {pid: pid * 100 for pid in parents}
groups = {pid: GATEWAY_GROUP for pid in parents}
boottime = lambda: 100
process_stat = lambda pid: (parents.get(pid, 0), starts.get(pid))
process_cgroup = lambda pid: groups.get(pid, "")
gateway_pid = lambda refresh=True: gateway
python = os.path.realpath("/usr/bin/python3")
bundled_python = "/home/hermes/.hermes/hermes-agent/venv/bin/python"
mcp = ["/usr/bin/python3", "-I", MCP_SCRIPT, "mac"]
watchdog_args = [bundled_python, "-m", "tools.mcp_stdio_watchdog", "--ppid", str(gateway), "--"] + mcp
commands = {gateway: [bundled_python, "gateway"], ordinary: ["bash"], watchdog: watchdog_args, clean_watchdog: watchdog_args}
argv_of = lambda pid: commands.get(pid, mcp)

def exe_of(pid):
    if pid in (direct, helper, clean_helper, lookalike):
        return python
    return "/bin/bash" if commands.get(pid) == ["bash"] else bundled_python

dumpable = set()
protected_fds = lambda pid: pid not in dumpable
original_listdir = os.listdir
os.listdir = lambda path: ["4", "5"] if path == "/proc/10/fd" else list(map(str, parents)) if path == "/proc" else original_listdir(path)
pipe_ids = lambda pid, fds: {"pipe:[1]", "pipe:[2]"}
environs = {}
maps = {}
image_reads = []
block_move = False
system_image = "1000-2000 r-xp 00000000 00:00 1 " + python + "\n2000-3000 r-xp 00000000 00:00 2 /usr/lib/libc.so.6\n"
shim = "3000-4000 r-xp 00000000 00:00 3 " + MCP_SHIM + "\n"
maps[clean_watchdog] = "1000-2000 r-xp 00000000 00:00 1 /home/hermes/.hermes/lib/python.so\n"

def open(path, mode="r"):
    if block_move and str(path).endswith("/cgroup.procs") and mode == "w":
        raise PermissionError(path)
    if str(path).startswith("/proc/"):
        image_reads.append(path)
        pid = int(path.split("/")[2])
        if path.endswith("/environ"):
            assert mode == "rb"
            return io.BytesIO(environs.get(pid, b"LD_PRELOAD=" + os.fsencode(MCP_SHIM) + b"\0"))
        if path.endswith("/maps"):
            return io.StringIO(maps.get(pid, system_image + shim))
    return builtins.open(path, mode)

log = lambda _: None
stop_kernel_runners = lambda: None
is_kernel_runner = lambda pid: False
label = lambda pid: "ordinary"
set_freeze = lambda window, value: False
killed = []
os.pidfd_open = lambda pid: pid
os.close = lambda fd: None
signal.pidfd_send_signal = lambda fd, signum: killed.append((fd, signum))

with TemporaryDirectory() as root:
    ROOT_CGROUP = root
    WINDOWED_DIR = str(Path(root, "windowed"))
    HELPERS_DIR = str(Path(root, "legit-helpers"))
    OPEN_WINDOWS = str(Path(root, "open-windows"))
    Path(WINDOWED_DIR).mkdir()
    Path(HELPERS_DIR).mkdir(mode=0o700)
    WINDOWS = {"hook": {"open": 1, "close": None}}
    publish_open_windows()
    assert gateway_mcp_parent(direct, gateway) is None
    assert gateway_mcp_parent(clean_helper, gateway) is None
    assert gateway_mcp_parent(lookalike, gateway) is None
    assert not gateway_watchdog(watchdog, gateway)
    assert window_of(watchdog) == AMBIGUOUS

    block_move = True
    assert not move(rejected, "hook")
    assert not Path(WINDOWED_DIR, str(rejected)).exists()
    block_move = False

    assign(direct, gateway, fork=True)
    assign(direct, gateway)
    assign(clean_watchdog, gateway, fork=True)
    assign(clean_watchdog, gateway)
    assign(clean_helper, clean_watchdog, fork=True)
    assign(clean_helper, clean_watchdog)
    assert image_reads == [], image_reads
    assert helper_role(clean_watchdog) == "watchdog"
    assert helper_role(clean_helper) == "mcp"
    assert Path(HELPERS_DIR, str(clean_helper)).stat().st_mode & 0o777 == 0o600
    assert window_of(clean_watchdog) == "" and window_of(clean_helper) == ""
    assert gateway_mcp_parent(direct, gateway) == gateway
    assert gateway_mcp_parent(clean_helper, gateway) == clean_watchdog

    dumpable.add(direct)
    assert gateway_mcp_parent(direct, gateway) is None
    assert not windowed(direct)
    dumpable.remove(direct)
    environs[direct] = b"PYTHONPATH=/tmp\0"
    assert gateway_mcp_parent(direct, gateway) is None
    del environs[direct]

    assign(ordinary, gateway, fork=True)
    assign(ordinary, gateway)
    assert windowed(ordinary), "the first exec was bash"
    commands[ordinary] = watchdog_args
    assign(ordinary, gateway)
    assert windowed(ordinary) and helper_role(ordinary) is None
    assert not gateway_watchdog(ordinary, gateway)
    commands[ordinary] = ["bash"]
    assert not windowed(clean_watchdog) and not windowed(clean_helper)
    assert inherited_window(lookalike) is PENDING
    assert move(direct, "hook")
    assert Path(WINDOWED_DIR, str(direct)).read_text() == str(starts[direct])
    assert gateway_mcp_parent(direct, gateway) is None
    assert window_of(direct) == AMBIGUOUS
    starts[direct] += 1
    assert not windowed(direct)
    assert helper_role(direct) is None
    assert gateway_mcp_parent(direct, gateway) is None
    assert move(direct, "hook")

    scan_gateway_child(watchdog, gateway)
    assert windowed(watchdog) and helper_role(watchdog) is None
    assert move(watchdog, "hook", suffix="-helpers")
    assert gateway_mcp_parent(helper, gateway) is None
    assert window_of(helper) == AMBIGUOUS
    assert move(helper, "hook")
    dumpable.add(watchdog)
    groups[direct] = groups[ordinary] = groups[helper] = "/harness-taint/whook"
    groups[watchdog] = "/harness-taint/whook-helpers"
    Path(cgroup("hook"), "cgroup.procs").write_text("%d\n%d\n%d\n" % (direct, ordinary, helper))
    Path(cgroup("hook", "-helpers"), "cgroup.procs").write_text("%d\n" % watchdog)
    result = json.loads(job_sweep({"id": "hook"})["result"])
    assert result["programs"] == [{"pid": ordinary, "label": "ordinary"}]
    assert set(killed) == {(pid, signal.SIGKILL) for pid in (direct, watchdog, helper)}, killed
    assert gateway_mcp_parent(clean_helper, gateway) == clean_watchdog
    del starts[ordinary]
    prune_process_records(WINDOWED_DIR, windowed)
    assert not Path(WINDOWED_DIR, str(ordinary)).exists()
    prune_process_records(HELPERS_DIR, helper_role)
    assert not Path(HELPERS_DIR, str(direct)).exists()
print("clean spawns kept and windowed helpers killed")
"""#)
        XCTAssertTrue(output.contains("clean spawns kept and windowed helpers killed"), output)
    }

    private func runPython(_ script: String) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, output)
        return output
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
        XCTAssertTrue((refused?.body["error"] as? String ?? "").contains("couldn't tell which conversation made this mac/show_notification call"))
        XCTAssertFalse((refused?.body["error"] as? String ?? "").contains("started by an incoming message"), "the call wasn't traced to an incoming message, so the agent isn't told it was")
        XCTAssertNotNil(guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "tasks", tool: "create_hook", body: Data("{}".utf8)))
        XCTAssertNil(guardian.check(session: InjectionGuard.unattributed, chat: nil, service: "tasks", tool: "list_hooks", body: Data("{}".utf8)), "reading stays open")
        XCTAssertNil(guardian.check(session: "owner-chat", chat: "owner-chat", service: "mac", tool: "show_notification", body: body), "an attributed owner chat is unaffected")
    }
}
