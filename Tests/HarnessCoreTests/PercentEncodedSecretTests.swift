import XCTest
@testable import HarnessCore

final class PercentEncodedSecretTests: XCTestCase {
    private let token = "ghp_1234567890abcdef1234567890abcdef12345678"
    private let encoded = "%67hp%5f1234567890abc%64ef1234567890abcdef12345678"

    func testMixedEscapesAreRedactedWithoutChangingSurroundingBytes() throws {
        let patterns = SecretRedactionPatterns(values: ["TOKEN": token, "OTHER": "café: secret"])
        let message = "keep %2f and %3G: \(encoded) and caf%C3%a9:%20secret, then keep %2"
        let data = try JSONSerialization.data(withJSONObject: ["text": message])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: patterns.redact(data)) as? [String: String])
        XCTAssertEqual(json["text"], "keep %2f and %3G: [secret TOKEN] and [secret OTHER], then keep %2")
    }

    func testASecretIsRedactedAcrossEveryPossibleChunkBoundary() {
        let patterns = SecretRedactionPatterns(values: ["TOKEN": token])
        let input = Data(("prefix " + encoded + " suffix %4").utf8)
        for split in input.indices {
            let redactor = ModelResponseRedactor(patterns: patterns)
            var output = redactor.feed(input[..<split])
            output.append(redactor.feed(input[split...]))
            output.append(redactor.finish())
            XCTAssertEqual(String(decoding: output, as: UTF8.self), "prefix [secret TOKEN] suffix %4", "split at \(split)")
        }
        let redactor = ModelResponseRedactor(patterns: patterns)
        var output = Data()
        for byte in input {
            output.append(redactor.feed(Data([byte])))
        }
        output.append(redactor.finish())
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "prefix [secret TOKEN] suffix %4")
    }

    func testHexDigitsInsideAnEscapeOnlyParticipateInLiteralMatches() {
        let patterns = SecretRedactionPatterns(values: ["TOKEN": "41_token"])
        let text = "%41%5Ftoken %41_token"
        let expected = "%41%5Ftoken %[secret TOKEN]"
        XCTAssertEqual(String(decoding: patterns.redact(Data(text.utf8)), as: UTF8.self), expected)

        let redactor = ModelResponseRedactor(patterns: patterns)
        var streamed = redactor.feed(Data("%41".utf8))
        streamed.append(redactor.feed(Data("%5Ftoken %41_token".utf8)))
        streamed.append(redactor.finish())
        XCTAssertEqual(String(decoding: streamed, as: UTF8.self), expected)
    }

    func testEscapesSplitAcrossModelDeltasAreRedacted() throws {
        let patterns = SecretRedactionPatterns(values: ["TOKEN": token])
        let redactor = ModelResponseRedactor(patterns: patterns)
        redactor.eventStream = true
        var output = Data()
        for fragment in ["prefix %", "6", "7hp%5", "f1234567", "890abc%", "64ef1234567890abcdef12345678", " suffix"] {
            output.append(redactor.feed(ResponsesStreamTranslator.sse(["choices": [["index": 0, "delta": ["content": fragment]]]])))
        }
        output.append(redactor.feed(Data("data: [DONE]\n\n".utf8)))
        output.append(redactor.finish())
        let contents = try String(decoding: output, as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("data: {") }
            .map { line in
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any])
                let choice = try XCTUnwrap((json["choices"] as? [[String: Any]])?.first)
                let delta = try XCTUnwrap(choice["delta"] as? [String: String])
                return try XCTUnwrap(delta["content"])
            }
        XCTAssertEqual(contents.joined(), "prefix [secret TOKEN] suffix")
    }
}
