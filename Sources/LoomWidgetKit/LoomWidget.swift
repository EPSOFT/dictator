import AppKit
import Foundation
import LoomCompiler
import LoomCompilerXPC
import LoomCore
import LoomWidgets
@_spi(LoomTools) import Loom3D
@_spi(LoomTools) import LoomUI

public enum LoomWidget {
    public static let payloadVersion = 1
    public static let maxSourceBytes = LoomWidgetProfile.maximumSourceBytes
    public static let maxStateBytes = 16 * 1024
    public static let maxAskBytes = 60
    public static let maxRequestBytes = 64
    public static let allowedLibraries = Set(LoomWidgetProfile.libraries.libraries.keys)
    static var compiler = LoomCompilerClient(makeConnection: { NSXPCConnection(serviceName: "org.telegram.Dictator.LoomCompile") })

    public struct Diagnostic: Error, Equatable, CustomStringConvertible {
        public let message: String
        public let line: Int
        public let column: Int

        public init(_ message: String, line: Int = 0, column: Int = 0) {
            self.message = message
            self.line = line
            self.column = column
        }

        public var description: String {
            line > 0 ? "line \(line), column \(column): \(message)" : message
        }

        public var json: [String: Any] {
            var out: [String: Any] = ["error": message]
            if line > 0 {
                out["line"] = line
                out["column"] = column
            }
            return out
        }
    }

    public struct Preview {
        public let png: Data
        public let width: Int
        public let height: Int
        public let tree: [[String: Any]]
        public let events: [[String: Any]]
        public let state: [String: Any]
        public let notes: [String]
        public let warnings: [Diagnostic]
        public let errors: [String]
    }

    public static func libraries() -> LoomLibraries {
        LoomWidgetProfile.libraries
    }

    public static func sourceProblem(_ source: String) -> Diagnostic? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Diagnostic("widget.loom is empty")
        }
        if source.utf8.count > maxSourceBytes {
            return Diagnostic("the widget is \(source.utf8.count) bytes of Loom source; the limit is \(maxSourceBytes)")
        }
        if source.unicodeScalars.contains(where: { $0.value == 0 }) || source.utf8.starts(with: Document.magic) {
            return Diagnostic("widgets are sent as .loom source only; compiled .loomb bytecode is never accepted")
        }
        return nil
    }

    public static func compile(_ source: String) -> Result<Document, Diagnostic> {
        compileWithWarnings(source).map(\.document)
    }

    public static func compileWithWarnings(_ source: String) -> Result<(document: Document, warnings: [Diagnostic]), Diagnostic> {
        if let problem = sourceProblem(source) {
            return .failure(problem)
        }
        do {
            let result = try compiler.compileWidget(source)
            var warnings = result.warnings.map { Diagnostic($0.message, line: $0.line, column: $0.column) }
            if let missing = keyboardProblem(source) {
                warnings.append(missing)
            }
            return .success((result.document, warnings))
        } catch let error as LoomCompilation.Failure {
            return .failure(Diagnostic(error.message, line: error.line, column: error.column))
        } catch {
            return .failure(Diagnostic(String(describing: error)))
        }
    }

    static func keyboardProblem(_ source: String) -> Diagnostic? {
        let isGame = ["Scene3D(", "Physics(", "Sprite("].contains { source.contains($0) }
        guard isGame, !source.contains("on key("), !source.contains(".input(") else {
            return nil
        }
        return Diagnostic("this game has no keyboard controls: add on key(code, down) { … } that maps the arrows, WASD and space to the same actions as the on-screen buttons, so a focused widget plays with the keyboard")
    }

    public static func check(_ source: String) -> Diagnostic? {
        if case let .failure(diagnostic) = compile(source) {
            return diagnostic
        }
        return nil
    }

    public static func stateProblem(_ state: [String: Any]?) -> Diagnostic? {
        guard let state, !state.isEmpty else {
            return nil
        }
        guard JSONSerialization.isValidJSONObject(state), let data = try? JSONSerialization.data(withJSONObject: state) else {
            return Diagnostic("state must be a JSON object of slot values")
        }
        if data.count > maxStateBytes {
            return Diagnostic("state is \(data.count) bytes of JSON; the limit is \(maxStateBytes)")
        }
        return nil
    }

    public static func payload(source: String, width: Int, height: Int, name: String, state: [String: Any]?) -> [String: Any] {
        var widget: [String: Any] = [
            "loom": source,
            "loomVersion": payloadVersion,
            "width": min(max(width, 0), 600),
            "height": min(max(height, 0), 16_384)
        ]
        if !name.isEmpty {
            widget["name"] = name
        }
        if let state, !state.isEmpty {
            widget["state"] = state
        }
        return widget
    }

    public static func isProjectID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return id.utf8.count <= 100 && parts.count == 2 && parts[0] == "assistant" && !parts[1].isEmpty &&
            parts[1].utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
    }

    public static func projectPayload(_ project: String, width: Int, height: Int) -> [String: Any] {
        ["project": project, "width": min(max(width, 0), 600), "height": min(max(height, 0), 16_384)]
    }

    public static func render(_ source: String, width: Int = 360, height: Int = 0, dark: Bool = false, state: [String: Any] = [:], actions: [[String: Any]] = []) -> Result<Preview, Diagnostic> {
        let document: Document
        let warnings: [Diagnostic]
        switch compileWithWarnings(source) {
        case let .success(compiled):
            document = compiled.document
            warnings = compiled.warnings
        case let .failure(diagnostic):
            return .failure(diagnostic)
        }
        if let problem = stateProblem(state) {
            return .failure(problem)
        }
        let work = { () -> Result<Preview, Diagnostic> in
            LoomView.withSoftwareSnapshot {
                renderNow(document, warnings: warnings, width: width, height: height, dark: dark, state: state, actions: actions)
            }
        }
        if Thread.isMainThread {
            return work()
        }
        return DispatchQueue.main.sync(execute: work)
    }

    private static func renderNow(_ document: Document, warnings: [Diagnostic], width: Int, height: Int, dark: Bool, state: [String: Any], actions: [[String: Any]]) -> Result<Preview, Diagnostic> {
        let w = CGFloat(min(max(width, 200), 600))
        let initial = state.mapValues { LoomWidget.value($0) }
        let theme: LoomTheme = dark ? .dark : .light
        var events: [[String: Any]] = []
        var notes: [String] = []
        var errors: [String] = []
        let diagnostics = LoomDiagnostics()
        diagnostics.onEntry = { entry in
            if entry.kind == "error" {
                errors.append(entry.name)
            }
        }
        func make(_ h: CGFloat) -> LoomView {
            let view = diagnostics.withRecording {
                LoomWidgetSession.makeView(document: document, state: initial, theme: theme, locale: Locale.current.identifier,
                                           frame: NSRect(x: 0, y: 0, width: w, height: h))
            }
            view.setPlaybackActive(true)
            view.onEmit = { [unowned view] name, values in
                let redactor = view.runtime.redactor()
                events.append(["event": name, "args": values.map { redactor.value($0).jsonObject }])
            }
            view.updateNow()
            return view
        }
        var h = CGFloat(height > 0 ? min(height, 1600) : 1600)
        if height <= 0 {
            let probe = make(h)
            let size = probe.layoutEngine.size(probe.runtime.root, CGSize(width: w, height: .infinity))
            h = size.height.isFinite ? min(1600, max(40, ceil(size.height))) : 480
            events.removeAll()
            errors.removeAll()
        }
        let view = make(h)
        for action in actions {
            if let target = action["tap"] as? String {
                guard let element = view.findTappable(target) else {
                    notes.append("nothing tappable matches \"\(target)\"")
                    continue
                }
                view.tap(element)
            } else if let values = action["set"] as? [String: Any] {
                for (key, value) in values {
                    view.runtime.set(key, LoomWidget.value(value))
                }
            }
            view.updateNow()
        }
        let capture = { view.snapshotPNG(scale: 2) }
        let image: Data?
        if let scene = view.plugin(LoomScenePlugin.self), scene.stats.metal {
            image = scene.withSnapshot(capture) ?? nil
        } else {
            image = capture()
        }
        guard let png = image else {
            return .failure(Diagnostic("the preview couldn't be drawn"))
        }
        let redactor = view.runtime.redactor()
        var final: [String: Any] = [:]
        for slot in document.state {
            final[slot.name] = view.runtime.value(of: slot.name).map { redactor.slot(slot.name, $0).jsonObject } ?? NSNull()
        }
        for event in events {
            if let problem = eventProblem(event) {
                notes.append(problem)
            }
        }
        return .success(Preview(png: png, width: Int(w), height: Int(h), tree: view.agentTree(limit: 200), events: events, state: final, notes: notes, warnings: warnings, errors: errors))
    }

    public static func verify(_ source: String, state: [String: Any]?, width: Int, height: Int) -> Diagnostic? {
        if let problem = stateProblem(state) {
            return problem
        }
        for dark in [false, true] {
            switch render(source, width: width == 0 ? 360 : width, height: height, dark: dark, state: state ?? [:]) {
            case let .failure(problem):
                return problem
            case let .success(preview):
                if let warning = preview.warnings.first {
                    return Diagnostic("fix this warning first: \(warning.message)", line: warning.line, column: warning.column)
                }
                if let error = preview.errors.first {
                    return Diagnostic("the widget failed while rendering\(dark ? " in the dark theme" : ""): \(error)")
                }
                if let note = preview.notes.first {
                    return Diagnostic(note)
                }
            }
        }
        return nil
    }

    static func eventProblem(_ event: [String: Any]) -> String? {
        let name = event["event"] as? String ?? ""
        let text = (event["args"] as? [Any])?.first as? String ?? ""
        switch name {
        case "ask":
            if text.isEmpty || text.utf8.count > maxAskBytes || text.hasPrefix("/") {
                return "emit(\"ask\", text) needs 1-\(maxAskBytes) bytes of text that doesn't start with /"
            }
        case "request":
            if text.isEmpty || text.utf8.count > maxRequestBytes {
                return "emit(\"request\", data) needs 1-\(maxRequestBytes) bytes of data"
            }
        default:
            return "the app ignores emit(\"\(name)\"); widgets emit only \"ask\" and \"request\""
        }
        return nil
    }
}

extension LoomWidget {
    public static func resourceBundle(in application: Bundle) -> Bundle? {
        guard let url = application.resourceURL?.appendingPathComponent("AgentHarness_LoomWidgetKit.bundle") else { return nil }
        return Bundle(url: url)
    }

    public static let bundle: Bundle = resourceBundle(in: .main) ?? (Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module)

    static var resources: URL? {
        bundle.resourceURL
    }

    public static var guide: String {
        guard let url = bundle.url(forResource: "loom-widgets", withExtension: "md"), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return text
    }

    public static let exampleNames: [String] = {
        guard let folder = resources?.appendingPathComponent("Examples"), let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return []
        }
        return files.filter { $0.hasSuffix(".loom") }.map { String($0.dropLast(".loom".count)) }.sorted()
    }()

    public static func example(_ name: String) -> String? {
        guard exampleNames.contains(name), let url = resources?.appendingPathComponent("Examples/\(name).loom") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public static let docsLimit = 8000

    public static let docsIndex: LoomDocIndex = {
        var sections = LoomDocs.engineSections(libraries: libraries())
        sections += LoomDocs.markdownSections(guide, id: "widget", topic: "widget", kind: "widget")
        for name in exampleNames {
            guard let source = example(name) else { continue }
            let text = "Example widget \(name) (send it with widget_docs(\"example \(name)\")):\n\n```loom\n" + source + "\n```"
            sections.append(LoomDocSection(id: "example/\(name)", title: "\(name) example", kind: "example", names: name, text: text))
        }
        return LoomDocIndex(sections)
    }()

    static func read(_ id: String, _ part: Int) -> String {
        "widget_docs(\"\(id)\(part > 1 ? " \(part)" : "")\")"
    }

    public static func docs(_ query: String) -> String? {
        let words = query.split(separator: " ").map(String.init)
        let part = words.count == 2 ? Int(words[1]) : nil
        switch words.first {
        case "games" where words.count == 1:
            return "Start with example platformer, example arcade or example beacon. Use Physics or Scene3D, fixedTick, physics contacts, keyboard input and press controls. Look up game, physics, scene3d and input."
        case "guide" where words.count == 1:
            return guide
        case "examples" where words.count == 1:
            return "Use example <name>: " + exampleNames.joined(separator: ", ")
        case "example" where words.count == 2:
            return example(words[1])
        case "libraries" where words.count == 1:
            return "Use library <name>: " + allowedLibraries.sorted().joined(separator: ", ")
        case "library" where words.count == 2 && allowedLibraries.contains(words[1]):
            guard let library = libraries().libraries[words[1]] else { return nil }
            return LoomDocIndex.clip(LoomDocs.librariesReference(LoomLibraries([library])), docsLimit)
        case "library" where words.count == 2:
            return nil
        case "search" where words.count > 1:
            let text = words.dropFirst().joined(separator: " ")
            return docsIndex.search(text, budget: 6000) { read($0, 1) } ?? LoomDocs.noMatches(text)
        default:
            if let first = words.first, words.count == 1 || part != nil {
                if let text = LoomDocs.page(first) {
                    return LoomDocIndex.contents(text, title: first, part: part ?? 1, limit: docsLimit) { read(first, $0) }
                }
                if let text = docsIndex.read(first, part: part ?? 1, limit: docsLimit, read: read) { return text }
            }
            if let text = LoomDocs.lookup(query, limit: 4000) {
                let hint = "\n… Narrow the query to a symbol or topic section."
                return text.count <= 4000 ? text : String(text.prefix(4000 - hint.count)) + hint
            }
            return docsIndex.search(query, budget: 6000) { read($0, 1) }
        }
    }
}

extension LoomWidget {
    static func value(_ json: Any) -> Value {
        switch json {
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return .bool(n.boolValue)
        case let n as NSNumber: return n.doubleValue == n.doubleValue.rounded() && abs(n.doubleValue) < 1e15 ? .int(n.intValue) : .double(n.doubleValue)
        case let s as String: return .string(s)
        case let a as [Any]: return .list(a.map(value))
        case let d as [String: Any]: return .record(d.mapValues(value))
        default: return .null
        }
    }
}

extension Value {
    var jsonObject: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(b): return b
        case let .int(i): return i
        case let .double(d): return d.isFinite ? d : 0
        case let .string(s): return s
        case let .list(l): return l.map { $0.jsonObject }
        case let .record(r): return r.dictionary.mapValues { $0.jsonObject }
        case let .spans(s): return s.asValueList().jsonObject
        }
    }
}
