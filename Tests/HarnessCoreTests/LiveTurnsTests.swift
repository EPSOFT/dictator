import XCTest
@testable import HarnessCore

final class LiveTurnsTests: XCTestCase {
    private final class Line {
        let writer: SocketWriter
        private let readEnd: Int32
        private let writeEnd: Int32
        private var readerOpen = true
        private var buffer = Data()

        init() {
            var fds: [Int32] = [0, 0]
            precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
            var one: Int32 = 1
            setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fds[1], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
            writeEnd = fds[0]
            readEnd = fds[1]
            writer = SocketWriter(fd: fds[0])
        }

        func hangUp() {
            if readerOpen {
                close(readEnd)
                readerOpen = false
            }
        }

        func lines(wait: TimeInterval = 0.3) -> [[String: Any]] {
            let deadline = Date().addingTimeInterval(wait)
            var chunk = [UInt8](repeating: 0, count: 65536)
            while readerOpen, Date() < deadline {
                let count = read(readEnd, &chunk, chunk.count)
                if count > 0 {
                    buffer.append(contentsOf: chunk[0 ..< count])
                } else {
                    usleep(10_000)
                }
            }
            return buffer.split(separator: 10).compactMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
        }

        deinit {
            hangUp()
            close(writeEnd)
        }
    }

    private func tool(_ id: String, _ status: String = "started") -> [String: Any] {
        return ["progress": ["type": "tool", "id": id, "tool": "terminal", "status": status]]
    }

    func testAReplyGoesToTheLiveStreamOnce() {
        let turns = LiveTurns()
        let live = Line()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: "c-1", stream: live.writer)
        turn.emit(tool("t1"))
        turn.emit(["delta": "Hi"])
        XCTAssertEqual(turn.finish(["reply": "Hi there"], state: .done), .stream)
        XCTAssertEqual(turn.finish(["reply": "again"], state: .done), .stream, "a second finish changes nothing")
        let lines = live.lines()
        XCTAssertEqual(lines.compactMap { $0["reply"] as? String }, ["Hi there"])
        XCTAssertEqual(lines.first?["progress"].flatMap { ($0 as? [String: Any])?["id"] as? String }, "t1")
        XCTAssertEqual(turn.header["client_turn"] as? String, "c-1")
        XCTAssertEqual(turns.turns(chat: "42").first?.json["delivered"] as? String, "stream")
    }

    func testWithNobodyListeningTheReplyIsLeftToPostAndAReattachIsToldSo() {
        let turns = LiveTurns()
        let live = Line()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: live.writer)
        turn.emit(tool("t1"))
        live.hangUp()
        turn.emit(["delta": "Working"])
        XCTAssertEqual(turn.finish(["reply": "Done"], state: .done), .none, "the caller posts it to the chat")
        turn.markPosted()
        let later = Line()
        turn.attach(later.writer)
        let lines = later.lines()
        XCTAssertEqual(lines.first?["state"] as? String, "done")
        XCTAssertEqual(lines.last?["delivered"] as? String, "message", "the reattached chat drops its placeholder instead of showing the reply twice")
        XCTAssertFalse(lines.contains { $0["reply"] != nil })
    }

    func testSeparatelyPostedReplyReleasesItsFinalPayloadAndStillEndsReattach() {
        let turns = LiveTurns()
        let turn = turns.begin(chat: "sample", key: "sample", clientTurn: nil, stream: nil)
        weak var payload: NSMutableString?
        autoreleasepool {
            let text = NSMutableString(string: String(repeating: "Sample line ", count: 100))
            payload = text
            XCTAssertEqual(turn.finish(["reply": text], state: .done), LiveTurn.Delivery.none)
        }
        XCTAssertNotNil(payload)

        turn.markPosted()
        XCTAssertNil(payload)
        turn.emit(tool("late"))
        XCTAssertEqual(turn.finish(["reply": "second reply"], state: .done), .message)
        XCTAssertTrue(turn.storedEvents.isEmpty)
        let attached = Line()
        turn.attach(attached.writer)
        let lines = attached.lines()
        XCTAssertEqual(lines.first?["state"] as? String, "done")
        XCTAssertEqual(lines.last?["delivered"] as? String, "message")
        XCTAssertFalse(lines.contains { $0["reply"] != nil })
    }

    func testFollowUpRunsAfterThePreviousReplyWasPosted() throws {
        let turns = LiveTurns()
        let first = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        first.finish(["reply": "ready"], state: .done)
        first.markPosted()

        let finished = expectation(description: "Follow-up completes")
        _ = try XCTUnwrap(turns.enqueue(chat: "42", after: first.id, clientTurn: UUID().uuidString, input: ["text": "next"]) { turn, input in
            XCTAssertEqual(input["text"] as? String, "next")
            turn.finish(["reply": "done"], state: .done)
            finished.fulfill()
        })
        wait(for: [finished], timeout: 5)
    }

    func testReattachingReplaysWhatHappenedThenFollowsTheTurnLive() {
        let turns = LiveTurns()
        let live = Line()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: live.writer)
        turn.emit(tool("t1"))
        turn.emit(["delta": "Hel"])
        live.hangUp()
        turn.emit(tool("t1", "completed"))
        let attached = Line()
        let done = expectation(description: "attach returns when the turn ends")
        DispatchQueue.global().async {
            turn.attach(attached.writer)
            done.fulfill()
        }
        usleep(150_000)
        turn.emit(tool("t2"))
        turn.emit(["delta": "lo"])
        XCTAssertEqual(turn.finish(["reply": "Hello"], state: .done), .attach)
        wait(for: [done], timeout: 5)
        let lines = attached.lines()
        XCTAssertEqual(lines.first?["state"] as? String, "running")
        let ids = lines.compactMap { ($0["progress"] as? [String: Any]).map { "\($0["id"] ?? "")/\($0["status"] ?? "")" } }
        XCTAssertEqual(ids, ["t1/started", "t1/completed", "t2/started"])
        XCTAssertEqual(lines.compactMap { $0["delta"] as? String }.joined(), "Hello")
        XCTAssertEqual(lines.last?["reply"] as? String, "Hello")
    }

    func testAReattachedClientThatGoesAwayStopsBeingWaitedOn() {
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        turn.emit(tool("t1"))
        let attached = Line()
        let done = expectation(description: "attach returns once the client is gone")
        DispatchQueue.global().async {
            turn.attach(attached.writer, hangupCheck: 0.1)
            done.fulfill()
        }
        usleep(300_000)
        XCTAssertFalse(attached.writer.peerClosed)
        attached.hangUp()
        wait(for: [done], timeout: 3)
        XCTAssertTrue(attached.writer.peerClosed)
        XCTAssertEqual(turn.finish(["reply": "late"], state: .done), LiveTurn.Delivery.none, "with nobody listening the reply is left to post")
    }

    func testTheClientSocketGivesUpOnAStuckPeer() {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        ClientServer.limitWaits(fds[0])
        var value = timeval()
        var size = socklen_t(MemoryLayout<timeval>.size)
        getsockopt(fds[0], SOL_SOCKET, SO_RCVTIMEO, &value, &size)
        XCTAssertEqual(value.tv_sec, ClientServer.requestWait)
        getsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &value, &size)
        XCTAssertEqual(value.tv_sec, ClientServer.replyWait)
    }

    func testATelegramThatStopsReadingDoesNotLockTheTurnForEveryoneElse() {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: SocketWriter(fd: fds[0]))
        let writing = expectation(description: "emit returned")
        DispatchQueue.global().async {
            turn.emit(["delta": String(repeating: "x", count: 4_000_000)])
            writing.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.3)
        let started = Date()
        _ = turn.storedEvents
        _ = turn.json
        _ = turns.turns(chat: "42").map(\.json)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "listing and reattaching don't wait behind a stuck write")
        wait(for: [writing], timeout: 5)
    }

    func testTheFinalLineIsAlwaysLastEvenWithProgressFromOtherThreads() {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        let lock = NSLock()
        var received = Data()
        let drained = DispatchSemaphore(value: 0)
        let reader = fds[1]
        Thread {
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(reader, &chunk, chunk.count)
                guard count > 0 else { break }
                lock.lock()
                received.append(contentsOf: chunk[0 ..< count])
                lock.unlock()
            }
            drained.signal()
        }.start()
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: SocketWriter(fd: fds[0]))
        let group = DispatchGroup()
        for worker in 0 ..< 4 {
            DispatchQueue.global().async(group: group) {
                for step in 0 ..< 50 {
                    turn.emit(["progress": ["type": "tool_progress", "id": "t\(worker)-\(step)", "status": "started"]])
                }
            }
        }
        usleep(2_000)
        turn.finish(["reply": "done"], state: .done)
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        close(fds[0])
        XCTAssertEqual(drained.wait(timeout: .now() + 5), .success)
        close(fds[1])
        lock.lock()
        let lines = received.split(separator: 10).compactMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
        lock.unlock()
        XCTAssertEqual(lines.last?["reply"] as? String, "done", "nothing is written after the final reply")
        XCTAssertEqual(lines.filter { $0["reply"] != nil }.count, 1)
    }

    func testReplayStopsAtTheLastWholeScalarWithinItsByteLimit() {
        let turn = LiveTurns().begin(chat: "fixture", key: "fixture", clientTurn: nil, stream: nil)
        let prefix = String(repeating: "a", count: LiveTurn.maxText - 3)
        turn.emit(["delta": prefix])
        turn.emit(["delta": "é🌙"])
        turn.emit(["delta": "x"])
        turn.finish(["reply": "complete"], state: .done)

        let attached = Line()
        turn.attach(attached.writer, afterText: prefix.utf8.count)
        let lines = attached.lines()
        XCTAssertEqual(lines.compactMap { $0["delta"] as? String }, ["é"])
        XCTAssertEqual(lines.last?["reply"] as? String, "complete")
    }

    func testAReattachSkipsWhatTheClientAlreadyHas() {
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        turn.emit(tool("t1"))
        turn.emit(tool("t2"))
        turn.emit(["delta": "Привет, мир"])
        turn.finish(["reply": "Привет, мир!"], state: .done)
        let attached = Line()
        turn.attach(attached.writer, afterText: "Привет".utf8.count, afterEvents: 1)
        let lines = attached.lines()
        XCTAssertEqual(lines.compactMap { ($0["progress"] as? [String: Any])?["id"] as? String }, ["t2"])
        XCTAssertEqual(lines.compactMap { $0["delta"] as? String }, [", мир"])
        XCTAssertEqual(lines.last?["reply"] as? String, "Привет, мир!")
    }

    func testAReattachAfterRepeatedProgressForOneToolMissesNothing() {
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        let update: (String, String) -> [String: Any] = { id, status in ["progress": ["type": "tool_progress", "id": id, "status": status]] }
        turn.emit(update("t1", "started"))
        turn.emit(update("t1", "running"))
        turn.emit(update("t1", "done"))
        turn.emit(update("t2", "started"))
        turn.finish(["reply": "ok"], state: .done)
        let attached = Line()
        turn.attach(attached.writer, afterEvents: 2)
        let progress = attached.lines().compactMap { $0["progress"] as? [String: Any] }
        XCTAssertEqual(progress.map { $0["id"] as? String }, ["t1", "t2"], "the client saw two of t1's lines, which are kept as one: it still gets t1's last state and all of t2")
        XCTAssertEqual(progress.first?["status"] as? String, "done")
    }

    func testAQueuedTurnSaysSoOnAttach() {
        let turns = LiveTurns()
        let turn = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        turn.emit(["queued": true, "position": 2])
        XCTAssertEqual(turn.state, .queued)
        XCTAssertEqual(turn.json["position"] as? Int, 2)
        let attached = Line()
        DispatchQueue.global().async {
            turn.attach(attached.writer, timeout: 0.3)
        }
        let lines = attached.lines(wait: 0.5)
        XCTAssertEqual(lines.first?["state"] as? String, "queued")
        XCTAssertTrue(lines.contains { $0["queued"] as? Bool == true })
        turn.emit(["started": true])
        XCTAssertEqual(turn.state, .running)
    }

    func testFinishedTurnsReplayFifteenMinutesAndAreRememberedForADay() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let turns = LiveTurns(now: { clock })
        let finished = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        let running = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        finished.emit(tool("t1"))
        finished.emit(["delta": "ok"])
        finished.finish(["reply": "ok"], state: .done)
        finished.markPosted()
        clock = clock.addingTimeInterval(14 * 60)
        let early = Line()
        turns.turn(finished.id)?.attach(early.writer)
        XCTAssertTrue(early.lines().contains { $0["progress"] != nil }, "the replay is still there")
        clock = clock.addingTimeInterval(2 * 60)
        let late = Line()
        turns.turn(finished.id)?.attach(late.writer)
        let lines = late.lines()
        XCTAssertFalse(lines.contains { $0["progress"] != nil || $0["delta"] != nil }, "the replay is freed")
        XCTAssertEqual(lines.last?["delivered"] as? String, "message", "but a relaunch hours later still learns the reply was posted")
        clock = clock.addingTimeInterval(LiveTurns.remembered)
        XCTAssertNil(turns.turn(finished.id))
        XCTAssertNotNil(turns.turn(running.id), "a running turn never expires")
        XCTAssertNil(turns.turn("nope"))
    }

    func testASecondMessageInTheSameChatWaitsInLineAndSaysWhenItStarts() {
        let locks = ChatLocks()
        let holding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            locks.with("42") {
                holding.signal()
                release.wait()
            }
        }
        holding.wait()
        let lock = NSLock()
        var events: [String] = []
        let finished = expectation(description: "second turn ran")
        DispatchQueue.global().async {
            locks.with("42", queued: { position in
                lock.lock()
                events.append("queued \(position)")
                lock.unlock()
            }, started: {
                lock.lock()
                events.append("started")
                lock.unlock()
            }) {
                lock.lock()
                events.append("ran")
                lock.unlock()
            }
            finished.fulfill()
        }
        usleep(150_000)
        lock.lock()
        XCTAssertEqual(events, ["queued 1"])
        lock.unlock()
        release.signal()
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(events, ["queued 1", "started", "ran"])
        var free: [String] = []
        locks.with("43", queued: { _ in free.append("queued") }, started: { free.append("started") }) {
            free.append("ran")
        }
        XCTAssertEqual(free, ["ran"], "a free chat doesn't announce anything")
    }

    func testQueuedTurnsAcceptEditsAndRemovalBeforeTheirPredecessorFinishes() throws {
        let turns = LiveTurns()
        let running = turns.begin(chat: "42", key: "agent", clientTurn: nil, stream: nil)
        let ran = expectation(description: "Edited message runs")
        let body: [String: Any] = ["text": "original", "prefix": "quote ", "suffix": " context"]
        let first = try XCTUnwrap(turns.enqueue(chat: "42", after: running.id, clientTurn: "first", input: body) { turn, input in
            XCTAssertEqual(input["text"] as? String, "quote edited context")
            XCTAssertEqual(input["own"] as? String, "edited")
            XCTAssertFalse(turn.changeInput(text: "late", revision: "three"))
            turn.finish(["reply": "answer"], state: .done)
            ran.fulfill()
        })
        let duplicate = turns.enqueue(chat: "42", after: running.id, clientTurn: "first", input: body) { _, _ in XCTFail("Duplicate delivery") }
        XCTAssertTrue(duplicate === first)
        let removed = try XCTUnwrap(turns.enqueue(chat: "42", after: first.id, clientTurn: "second", input: body) { _, _ in XCTFail("Removed turn ran") })
        let skipped = expectation(description: "Removed turn settles")
        removed.afterFinish { skipped.fulfill() }
        XCTAssertTrue(first.changeInput(text: "edited", revision: "one"))
        XCTAssertTrue(removed.changeInput(text: nil, revision: "two"))
        XCTAssertEqual(first.state, .queued)
        running.finish(["reply": "done"], state: .done)
        wait(for: [ran, skipped], timeout: 5)
        XCTAssertEqual(removed.state, .stopped)
        XCTAssertTrue(first.changeInput(text: "edited", revision: "one"))
    }

    func testSocketQueueHandsOnlyTheEditedMessageToHermes() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let server = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused.sock"), hooks: ClientHooks(link: { link }), journal: Journal(url: nil))
        let predecessor = server.liveTurns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        func enqueue(_ text: String, after: String, token: String = UUID().uuidString) throws -> String {
            let result = groupsRequest(server, "POST", "/v1/turns/queue", ["chat": "42", "client_turn": token, "stream": true, "after": after, "text": text])
            XCTAssertEqual(result.status, 200)
            return try XCTUnwrap(result.json["turn"] as? String)
        }
        let token = UUID().uuidString
        let first = try enqueue("original prompt", after: predecessor.id, token: token)
        XCTAssertEqual(try enqueue("original prompt", after: predecessor.id, token: token), first)
        let second = try enqueue("obsolete prompt", after: first)
        let third = try enqueue("final prompt", after: second)
        let edit = groupsRequest(server, "POST", "/v1/turns/change", ["chat": "42", "turn": first, "text": "revised prompt", "revision": UUID().uuidString])
        XCTAssertEqual(edit.json["changed"] as? Bool, true)
        let remove = groupsRequest(server, "POST", "/v1/turns/change", ["chat": "42", "turn": second, "remove": true, "revision": UUID().uuidString])
        XCTAssertEqual(remove.json["changed"] as? Bool, true)
        let finished = expectation(description: "Queue drains")
        try XCTUnwrap(server.liveTurns.turn(third)).afterFinish { finished.fulfill() }
        predecessor.finish(["reply": "ready"], state: .done)
        wait(for: [finished], timeout: 10)
        let prompts = hermes.requests.filter { $0.path == "/v1/chat/completions" }.compactMap { request -> String? in
            let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
            return (object?["messages"] as? [[String: Any]])?.last?["content"] as? String
        }
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts.first?.contains("revised prompt") == true)
        XCTAssertTrue(prompts.last?.contains("final prompt") == true)
        XCTAssertEqual(server.liveTurns.turn(second)?.state, .stopped)
    }

    func testRestartKeepsReceiptWithUnattendedReplyUntilTelegramAcknowledges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tasks.json")
        let journal = Journal(url: nil)
        func storage() -> BackgroundTasks {
            BackgroundTasks(url: file, journal: journal, link: { nil }, isAppConnected: { false }, deliver: { _ in false })
        }
        let firstStore = storage()
        let turns = LiveTurns()
        let predecessor = turns.begin(chat: "42", key: "42", clientTurn: nil, stream: nil)
        let finished = expectation(description: "Unattended reply reaches the outbox")
        let token = UUID().uuidString
        let queued = try XCTUnwrap(turns.enqueue(chat: "42", after: predecessor.id, clientTurn: token, input: ["text": "ask"], postUnattended: firstStore.postQueuedReply) { turn, _ in
            weak var payload: NSMutableString?
            autoreleasepool {
                let reply = NSMutableString(string: "answer")
                payload = reply
                XCTAssertEqual(turn.finish(["reply": reply], state: .done), .message)
            }
            XCTAssertNil(payload)
            finished.fulfill()
        })
        let revision = UUID().uuidString
        XCTAssertTrue(queued.changeInput(text: "edited", revision: revision))
        predecessor.finish(["reply": "ready"], state: .done)
        wait(for: [finished], timeout: 5)

        let reopened = storage()
        XCTAssertTrue(reopened.hasPendingDeliveries)
        let server = ClientServer(socketURL: root.appendingPathComponent("test.sock"), hooks: ClientHooks(link: { nil }), journal: journal, tasks: reopened)
        let listed = groupsRequest(server, "GET", "/v1/turns?chat=42").json["turns"] as? [[String: Any]]
        XCTAssertEqual(listed?.first?["client_turn"] as? String, token)
        XCTAssertEqual(listed?.first?["delivered"] as? String, "message")
        let replay = groupsRequest(server, "POST", "/v1/turns/queue", ["chat": "42", "after": predecessor.id, "text": "ask", "stream": true, "client_turn": token])
        XCTAssertEqual(replay.json["turn"] as? String, queued.id)
        let edit = groupsRequest(server, "POST", "/v1/turns/change", ["chat": "42", "turn": queued.id, "revision": revision, "text": "edited"])
        XCTAssertEqual(edit.json["changed"] as? Bool, true)
        XCTAssertEqual(groupsRequest(server, "POST", "/v1/turns/ack", ["chat": "42", "turn": queued.id]).status, 200)
        XCTAssertTrue(storage().queuedTurnReceipts(chat: "42").isEmpty)
        XCTAssertTrue(reopened.hasPendingDeliveries)
    }

    func testTheMessageStreamNamesItsTurnAndTheTurnCanBeListedAndReattached() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let pending = PendingRequests(url: nil, journal: Journal(url: nil))
        var hooks = ClientHooks(link: { link })
        hooks.pending = pending
        let server = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused.sock"), hooks: hooks, journal: Journal(url: nil))

        let streamed = groupsRequest(server, "POST", "/v1/message", ["chat": "42", "text": "hi", "stream": true, "client_turn": "tg-7"])
        XCTAssertEqual(streamed.status, 200)
        let lines = streamed.body.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        let id = try XCTUnwrap(lines.first?["turn"] as? String)
        XCTAssertEqual(lines.first?["client_turn"] as? String, "tg-7")
        XCTAssertNotNil(lines.last?["reply"])

        let listed = groupsRequest(server, "GET", "/v1/turns?chat=42")
        let turns = listed.json["turns"] as? [[String: Any]] ?? []
        XCTAssertEqual(turns.first?["turn"] as? String, id)
        XCTAssertEqual(turns.first?["state"] as? String, "done")
        XCTAssertEqual(turns.first?["delivered"] as? String, "stream")

        let again = groupsRequest(server, "POST", "/v1/turns/attach", ["turn": id])
        XCTAssertEqual(again.status, 200)
        XCTAssertTrue(again.body.contains("\"reply\""), "a turn its stream already received can be read again: \(again.body)")

        XCTAssertEqual(groupsRequest(server, "POST", "/v1/turns/attach", ["turn": "unknown"]).status, 404)

        _ = pending.add(chat: "42", key: "42", text: "later", remember: true, turn: "saved-turn")
        let saved = groupsRequest(server, "POST", "/v1/turns/attach", ["turn": "saved-turn"])
        XCTAssertEqual(saved.status, 200)
        XCTAssertTrue(saved.body.contains("\"saved\""), saved.body)
        XCTAssertTrue(saved.body.contains(ClientServer.interruptedReply.prefix(10)), "Telegram shows its saved-message card")
    }
}
