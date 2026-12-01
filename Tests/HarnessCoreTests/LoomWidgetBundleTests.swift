import XCTest
import LoomWidgetKit
@testable import HarnessCore

final class LoomWidgetBundleTests: XCTestCase {
    func testPackagedAppFindsTheWidgetGuideInsideItsResources() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Dictator.app")
        defer { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
        let contents = temporary.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "org.telegram.agent-harness.widget-bundle-test", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: LoomWidget.bundle.bundleURL, to: resources.appendingPathComponent("AgentHarness_LoomWidgetKit.bundle"))
        let app = try XCTUnwrap(Bundle(url: temporary))
        let packaged = try XCTUnwrap(LoomWidget.resourceBundle(in: app))
        XCTAssertTrue(packaged.bundleURL.path.hasPrefix(resources.path))
        let guide = try XCTUnwrap(packaged.url(forResource: "loom-widgets", withExtension: "md"))
        XCTAssertFalse(try String(contentsOf: guide, encoding: .utf8).isEmpty)
        XCTAssertNotNil(packaged.resourceURL?.appendingPathComponent("Examples"))
    }

    func testPackagedAppFindsTheGuestRequestContextInsideItsResources() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Dictator.app")
        defer { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
        let contents = temporary.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "org.telegram.agent-harness.core-bundle-test", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: CoreL10n.bundle.bundleURL, to: resources.appendingPathComponent("AgentHarness_HarnessCore.bundle"))
        let app = try XCTUnwrap(Bundle(url: temporary))
        let packaged = try XCTUnwrap(CoreL10n.resourceBundle(in: app))
        XCTAssertNotNil(packaged.url(forResource: "request_context", withExtension: "py"))
    }

    func testSourcesReachResourcesOnlyThroughAppSafeBundles() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for line in lines where line.contains("Bundle.module") {
                XCTAssertTrue(line.contains("resourceBundle(in: .main) ?? (Bundle.main.bundleURL.pathExtension == \"app\" ? Bundle.main : Bundle.module)"), "\(file.lastPathComponent): \(line)")
            }
        }
    }

    func testTheGuideAndExamplesLoad() {
        XCTAssertFalse(LoomWidget.guide.isEmpty)
        let names = LoomWidget.exampleNames
        XCTAssertFalse(names.isEmpty)
        XCTAssertEqual(names, names.sorted())
        for name in names {
            XCTAssertFalse(LoomWidget.example(name)?.isEmpty ?? true, name)
        }
        XCTAssertNil(LoomWidget.example("missing-example"))
    }
}
