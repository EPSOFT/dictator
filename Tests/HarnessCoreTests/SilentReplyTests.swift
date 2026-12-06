import XCTest
@testable import HarnessCore

final class SilentReplyTests: XCTestCase {
    private func stream(_ deltas: [String]) -> String {
        var shown = ""
        let filter = SilentReplyFilter { shown += $0 }
        deltas.forEach(filter.feed)
        return shown
    }

    func testSilentReplyShowsNothing() {
        XCTAssertEqual(stream(["NO", "_RE", "PLY"]), "")
        XCTAssertEqual(stream([" \n", "NO_REPLY", "\n"]), "")
        XCTAssertTrue(SilentReplyFilter.isSilent(" NO_REPLY. "))
        XCTAssertTrue(SilentReplyFilter.isSilent("`NO_REPLY`"))
        XCTAssertTrue(SilentReplyFilter.isSilent(""))
    }

    let marker = #"[Completed terminal, read_file. Call mcp__harness__expand_history(ref="008276b17492d2561982") alone to restore.]"#

    func testOnlyWholeHistoryMarkersAreSuppressed() {
        XCTAssertTrue(HistoryMarker.matches(" \n" + marker + "\n"))
        for text in ["For example: " + marker, marker + " is an internal marker.", marker.replacingOccurrences(of: "008276b17492d2561982", with: "wrong"), "[Completed task]"] {
            XCTAssertFalse(HistoryMarker.matches(text))
            var shown = ""
            let filter = HistoryMarkerStream { shown += $0 }
            for character in text { filter.feed(String(character)) }
            filter.flush()
            XCTAssertEqual(shown, text)
        }
        let multiple = marker + "\n\n" + marker
        XCTAssertTrue(HistoryMarker.matches(multiple))
        let filter = HistoryMarkerStream { _ in XCTFail("marker fragment was forwarded") }
        for character in multiple { filter.feed(String(character)) }
    }

    func testMarkerEchoRetriesOnceInTheSameSessionWithoutRepeatingTheTask() throws {
        for second in ["The files are ready.", marker] {
            let hermes = FakeHermes()
            hermes.answer = { prompt, _ in prompt == "check the files" ? self.marker : second }
            let link = AgentLink(apiKey: "test", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
            XCTAssertTrue(link.waitUntilReady(timeout: 5))
            var shown = ""
            var status: [String] = []
            let reply = try link.message(chat: "42", text: "check the files", onDelta: { shown += $0 }, onProgress: { event in
                if let text = event["text"] as? String { status.append(text) }
            })
            let requests = hermes.requests.filter { $0.path == "/v1/chat/completions" }
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(Set(requests.compactMap { $0.header("X-Hermes-Session-Id") }), [try XCTUnwrap(reply.sessionId)])
            XCTAssertEqual(status, [CoreL10n.tr("agentLink.historyMarker.retrying")])
            XCTAssertEqual(shown, second == marker ? "" : second)
            XCTAssertEqual(reply.text, second == marker ? CoreL10n.tr("agentLink.historyMarker.repeated") : second)
        }
    }

    func testNonStreamingDetachedReplyRecoversTheOriginalSession() throws {
        let hermes = FakeHermes()
        hermes.answer = { prompt, _ in prompt == "report" ? self.marker : "done" }
        let link = AgentLink(apiKey: "test", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        XCTAssertEqual(try link.runDetached(key: "task", text: "report", timeout: 5, memory: false), "done")
        let requests = hermes.requests.filter { $0.path == "/v1/chat/completions" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests.first?.header("X-Hermes-Session-Id"))
        XCTAssertEqual(requests.last?.header("X-Hermes-Session-Id"), AgentLink.derivedSessionId("report"))
    }

    func testNormalRepliesPassThrough() {
        XCTAssertEqual(stream(["N", "ot now", ", later"]), "Not now, later")
        XCTAssertEqual(stream(["NO_REPLY", " needed, here it is"]), "NO_REPLY needed, here it is")
        XCTAssertEqual(stream(["Hello"]), "Hello")
        XCTAssertFalse(SilentReplyFilter.isSilent("NO_REPLY needed"))
    }
}

final class ProgressEventTests: XCTestCase {
    func testToolProgressFramesBecomeProgressEvents() {
        let reply = SSEReply()
        var deltas: [String] = []
        var progress: [[String: Any]] = []
        let stream = "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\nevent: hermes.tool.progress\ndata: {\"tool\":\"web_search\",\"emoji\":\"🔍\",\"label\":\"rtx 5090 price\",\"toolCallId\":\"c1\",\"status\":\"running\"}\n\nevent: hermes.status\ndata: {\"kind\":\"context\",\"text\":\"Compressing context\"}\n\nevent: hermes.tool.progress\ndata: {\"tool\":\"web_search\",\"toolCallId\":\"c1\",\"status\":\"completed\"}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"Done\"}}]}\n\ndata: [DONE]\n\n"
        for chunk in stream.utf8.map({ Data([$0]) }) {
            reply.feed(chunk, onDelta: { deltas.append($0) }, onProgress: { progress.append($0) })
        }
        XCTAssertEqual(deltas, ["Done"])
        XCTAssertEqual(reply.text, "Done")
        XCTAssertEqual(progress.count, 3)
        XCTAssertEqual(progress[0]["type"] as? String, "tool")
        XCTAssertEqual(progress[0]["label"] as? String, "rtx 5090 price")
        XCTAssertEqual(progress[1]["text"] as? String, "Compressing context")
        XCTAssertEqual(progress[2]["status"] as? String, "completed")
        XCTAssertTrue(reply.finished)
    }
}
