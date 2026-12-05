import XCTest
@testable import HarnessCore

final class ModelEgressTests: XCTestCase {
    private func decision(_ path: String, method: String = "POST", provider: String = "openrouter") -> LLMDecision {
        return LLMPolicy(defaultModel: "m", allowedModels: ["m"], maxTokens: 1024, provider: provider).decide(path: path, method: method, body: Data("{}".utf8))
    }

    private func isRejected(_ decision: LLMDecision) -> Bool {
        if case .reject = decision {
            return true
        }
        return false
    }

    func testUploadEndpointsNeverReachTheProvider() {
        for path in ["/llm/v1/files", "/llm/v1/files/abc/content", "/llm/v1/uploads", "/llm/v1/uploads/part", "/llm/v1/batches", "/llm/v1/fine_tuning/jobs", "/llm/v1/assistants", "/llm/v1/backend-api/files", "/llm/v1/chat/completions/../files", "/llm/files", "/v1/files"] {
            XCTAssertTrue(isRejected(decision(path)), path)
        }
    }

    func testOnlyModelEndpointsAreForwarded() {
        XCTAssertFalse(isRejected(decision("/llm/v1/chat/completions")))
        XCTAssertFalse(isRejected(decision("/llm/v1/models", method: "GET")))
        XCTAssertTrue(isRejected(decision("/llm/v1/embeddings", provider: "chatgpt")))
        XCTAssertFalse(isRejected(decision("/llm/v1/models", method: "GET", provider: "chatgpt")))
    }

    func testEncodedTraversalAndSeparatorsNeverPassTheEndpointCheck() {
        let hostile = [
            "chat/completions/%2e%2e/%2e%2e/admin/keys", "chat/completions/%2E%2E/files", "chat/completions/.%2e/files",
            "chat/completions/%252e%252e/files", "chat/completions/%25252e%25252e/files", "models/%2e%2e/files",
            "chat%2fcompletions", "models%2ffiles", "models/..%2ffiles", "models%5cfiles", "models/a%5c..%5cb", "models\\files",
            "models/a%00b", "models/a%0ab", "models/a%0d%0ab", "models//files", "models/", "models/./x", "models/%2e/x",
            "models/a%3fb", "models/a%23b", "models/a%", "models/%zz", "models/%c3%28", "models/caf\u{e9}", "models/a b",
            "chat/complet%69ons", "%63hat/completions", "chat/completions/%2e%2e%2f%2e%2e%2ffiles", "models/%252f"
        ]
        for path in hostile {
            for provider in ["openrouter", "chatgpt"] {
                XCTAssertTrue(isRejected(decision("/llm/v1/" + path, provider: provider)), path)
            }
        }
    }

    func testOnlyWellFormedQueriesAreForwarded() {
        for query in ["a=%zz", "a=%", "a=b c", "a=\u{0}", "a=é", String(repeating: "a", count: 3000)] {
            XCTAssertFalse(LLMPolicy.isForwardableQuery(query), query)
        }
        for query in ["", "limit=10", "category=programming&order=top", "a=%3A%2F", "q=a+b"] {
            XCTAssertTrue(LLMPolicy.isForwardableQuery(query), query)
        }
    }

    func testLegitimateEndpointPathsStillForwardUnchanged() {
        for path in ["chat/completions", "models", "models/anthropic/claude-sonnet-5.5", "models/openai/gpt-5.5/endpoints", "models/foo%3Abar", "embeddings", "key", "generation"] {
            guard case let .forward(forwarded, _, _) = decision("/llm/v1/" + path, method: "GET", provider: "openrouter") else {
                XCTFail(path)
                continue
            }
            XCTAssertEqual(forwarded, path)
        }
    }
}
