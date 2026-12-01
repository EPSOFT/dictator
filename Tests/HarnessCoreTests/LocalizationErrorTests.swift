import XCTest
@testable import HarnessCore

final class LocalizationErrorTests: XCTestCase {
    func testWrappingKeepsEnglishDiagnosticsAndLocalizedPresentation() {
        let text = CoreL10n.message("agentLink.notConnected", language: "ru")
        let original = HarnessFailure(text, retryable: true)
        let wrapped = HarnessFailure(original as Error, retryable: original.retryable)
        XCTAssertEqual(wrapped.message, "the VM is not running")
        XCTAssertEqual(wrapped.description, original.description)
        XCTAssertEqual(wrapped.localizedMessage, "ВМ не запущена")
        XCTAssertEqual(HarnessMessage.text(wrapped), "ВМ не запущена")
        XCTAssertEqual(HarnessMessage.diagnostic(wrapped), "the VM is not running")
        XCTAssertTrue(wrapped.retryable)
        XCTAssertFalse(HarnessFailure(original as Error).retryable)
    }

    func testClipboardDiagnosticsKeepTheOriginalActionAndStatus() {
        let error = DictationPasteError.pasteboard("open the clipboard", -1)
        XCTAssertEqual(HarnessMessage.diagnostic(error), "Dictator couldn't open the clipboard (status -1)")
    }

    func testReviewWidgetUsesDirectionalLayoutAndKeepsActionProtocol() {
        let state = ReviewCard(text: "A draft").state
        XCTAssertEqual(state["text"] as? String, "A draft")
        XCTAssertEqual(state["title"] as? String, CoreL10n.tr("review.readyToSend"))
        XCTAssertEqual((state["actions"] as? [[String: String]])?.first?["ask"], "Send it")
    }

    func testBuiltInMCPGuideUsesDisplayCopyAndCustomGuideIsPreserved() throws {
        let english = CoreL10n.string("localMCP.files.guide", language: "en")
        var server = MacMCPServer(id: "files", name: "Files", command: "npx", args: [], setupHint: english)
        XCTAssertEqual(server.localizedSetupHint, CoreL10n.tr("localMCP.files.guide"))
        XCTAssertEqual(server.setupHint, english)
        XCTAssertEqual(server.localizedName, CoreL10n.tr("service.files.name"))
        server.setupHint = "My own instructions"
        XCTAssertEqual(server.localizedSetupHint, "My own instructions")
    }
}
