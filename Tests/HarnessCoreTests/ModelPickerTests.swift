import Foundation
import XCTest
@testable import HarnessCore

final class ModelPickerTests: XCTestCase {
    private func provider(isLocal: Bool = false, signIn: Bool = false) -> LLMProvider {
        return LLMProvider(id: "fixture", title: "Test provider", baseURL: "", defaultModel: "default-model", preferredModels: ["preferred-one", "preferred-two"], keyPage: "", isLocal: isLocal, signIn: signIn)
    }

    func testDefaultsThenExactPreferencesThenHighestIDForFirstMatchingPrefix() {
        let picker = provider()
        XCTAssertEqual(picker.pickModel(from: ["preferred-one", "default-model", "preferred-two"]), "default-model")
        XCTAssertEqual(picker.pickModel(from: ["preferred-one-z", "preferred-two", "preferred-two-z"]), "preferred-two")
        XCTAssertEqual(picker.pickModel(from: ["preferred-two-z", "preferred-one-a", "preferred-one-b"]), "preferred-one-b")
        XCTAssertEqual(picker.pickModel(from: ["unrelated-z", "unrelated-a"]), "default-model")
    }

    func testLocalFallbackUsesFirstAlphabeticalNonEmbeddingModelAndSignInUsesCatalogOrder() {
        XCTAssertEqual(provider(isLocal: true).pickModel(from: ["zeta", "alpha-embed", "beta"]), "beta")
        XCTAssertEqual(provider(isLocal: true).pickModel(from: ["zeta-embed", "alpha-embed"]), "zeta-embed")
        XCTAssertEqual(provider(signIn: true).pickModel(from: ["zeta", "beta"]), "zeta")
        XCTAssertEqual(provider(isLocal: true).pickModel(from: []), "default-model")
    }
}
