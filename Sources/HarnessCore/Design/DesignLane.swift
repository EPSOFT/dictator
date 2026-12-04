import Foundation

public struct DesignChange: Equatable {
    public var chat: String?
    public var screen: String
    public var title: String
    public var summary: String
    public var version: Int?
    public var versions: Int?
    public var canUndo: Bool
    public var canRedo: Bool

    public init(chat: String?, screen: String, title: String = "", summary: String = "", version: Int? = nil, versions: Int? = nil, canUndo: Bool = true, canRedo: Bool = false) {
        self.chat = chat
        self.screen = screen
        self.title = title
        self.summary = summary
        self.version = version
        self.versions = versions
        self.canUndo = canUndo
        self.canRedo = canRedo
    }

    public mutating func update(_ result: [String: Any]) {
        version = DesignLane.int(result["version"]) ?? version
        versions = DesignLane.versionCount(result["versions"]) ?? versions
        canUndo = result["canUndo"] as? Bool ?? canUndo
        canRedo = result["canRedo"] as? Bool ?? canRedo
    }
}

public final class DesignLane {
    public typealias Action = (_ name: String, _ params: [String: Any]) -> ActionOutcome
    public typealias Complete = (_ system: String, _ user: String, _ route: String) -> Result<String, HarnessFailure>

    public static let components = "components"
    public static let historyActions = ["loom_history", "loom_undo", "loom_redo", "loom_goto"]
    public static let diffLimit = 1_500
    public static let channel = "design"

    enum Reply {
        case text(String)
        case failed(String, retryable: Bool)
        case timedOut
    }

    private final class Slot: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Reply?

        var value: Reply? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func set(_ reply: Reply) {
            lock.lock()
            stored = reply
            lock.unlock()
        }
    }

    private let action: Action
    private let complete: Complete
    private let sheets: DesignCheatSheets
    private let log: (String) -> Void
    public var modelTimeout = TimeInterval(DesignModel.timeout)
    public var chat: () -> String? = { nil }
    public var applied: ((DesignChange) -> Void)?
    public var describeModel: () -> String = { "the fast lane" }
    public var refuseModel: () -> String? = { nil }

    public init(action: @escaping Action, complete: @escaping Complete, sheets: DesignCheatSheets, log: @escaping (String) -> Void) {
        self.action = action
        self.complete = complete
        self.sheets = sheets
        self.log = log
    }

    static func int(_ value: Any?) -> Int? {
        return (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
    }

    static func versionCount(_ value: Any?) -> Int? {
        if let list = value as? [Any] {
            return list.count
        }
        return int(value)
    }

    static func seconds(_ value: TimeInterval) -> String {
        return String(format: "%.2f s", value)
    }

    static func kilobytes(_ bytes: Int) -> String {
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }

    static func missing(_ message: String) -> Bool {
        return message.contains("doesn't offer") || message.hasPrefix(ActionBrokerError.unknownAction("").description)
    }

    func call(_ name: String, _ params: [String: Any]) -> Result<[String: Any], DesignFailure> {
        switch action(name, params) {
        case let .success(data):
            let object = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any] ?? [:]
            return .success(object)
        case let .failure(message):
            if DesignLane.missing(message) {
                return .failure(DesignFailure(.telegram, "This Telegram build doesn't have \(name) yet, so the fast design lane can't run there. Tell the user to update Telegram."))
            }
            if message.contains("locked screen") {
                return .failure(DesignFailure(.locked, message + ". Tell the user this screen can't be changed."))
            }
            return .failure(DesignFailure(.telegram, message))
        }
    }

    func ask(_ prompt: DesignPrompt, route: String) -> Reply {
        let slot = Slot()
        let done = DispatchSemaphore(value: 0)
        let complete = self.complete
        DispatchQueue.global(qos: .userInitiated).async {
            switch complete(prompt.system, prompt.user, route) {
            case let .success(text):
                slot.set(.text(text))
            case let .failure(error):
                slot.set(error.message.contains("didn't answer") ? .timedOut : .failed(error.message, retryable: error.retryable))
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + modelTimeout) == .success, let reply = slot.value else {
            return .timedOut
        }
        return reply
    }

    func model(_ prompt: DesignPrompt, attempt: Int) -> Result<String, DesignFailure> {
        let started = ProcessInfo.processInfo.systemUptime
        var reply = ask(prompt, route: LLMPolicy.designRoute)
        var used = describeModel()
        if case let .failed(message, retryable) = reply, !retryable, let refused = refuseModel() {
            log("model \(refused) refused the request (\(message.prefix(160))); asking again without it")
            reply = ask(prompt, route: LLMPolicy.designRoute)
            used = describeModel()
        }
        let took = ProcessInfo.processInfo.systemUptime - started
        switch reply {
        case let .text(text):
            log("model call \(attempt): \(DesignLane.kilobytes(prompt.bytes)) in, \(DesignLane.kilobytes(text.utf8.count)) out, \(DesignLane.seconds(took)) (\(used))")
            return .success(text)
        case .timedOut:
            log("model call \(attempt): \(DesignLane.kilobytes(prompt.bytes)) in, no answer in \(DesignLane.seconds(took)) (\(used))")
            return .failure(DesignFailure(.timeout, "The model didn't answer within \(Int(modelTimeout)) s, so nothing changed. Tell the user and offer to try again, or ask for a smaller change."))
        case let .failed(message, _):
            log("model call \(attempt): failed after \(DesignLane.seconds(took)): \(message.prefix(200))")
            return .failure(DesignFailure(.model, "The model call failed, so nothing changed: \(message)"))
        }
    }

    struct Rejection {
        let problem: String
        let line: Int?
    }

    static func rejection(_ result: [String: Any]) -> Rejection? {
        if let errors = result["errors"] as? [[String: Any]], let first = errors.first {
            let line = int(first["line"])
            let column = int(first["column"]).map { ":\($0)" } ?? ""
            return Rejection(problem: "it doesn't compile: \(line.map(String.init) ?? "?")\(column) \(first["message"] as? String ?? "")", line: line)
        }
        if let contract = result["contract"] as? String, !contract.isEmpty {
            return Rejection(problem: "it breaks the screen's contract: \(contract)", line: nil)
        }
        return nil
    }

    static func rejection(_ message: String) -> Rejection? {
        if let match = message.range(of: #"does not compile \((\d+):(\d+) "#, options: .regularExpression) {
            let numbers = message[match].components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
            let tail = message[match.upperBound...]
            let text = tail.range(of: "); ").map { String(tail[..<$0.lowerBound]) } ?? String(tail)
            return Rejection(problem: "it doesn't compile: \(numbers.joined(separator: ":")) \(text)", line: numbers.first.flatMap(Int.init))
        }
        if message.contains("breaks its contract") {
            return Rejection(problem: message, line: nil)
        }
        return nil
    }

    static func context(_ text: String, line: Int?) -> String {
        guard let line else {
            return ""
        }
        return DesignSource(text).numbered((line - 2) ... (line + 2))
    }

    public func change(request: String, id: String?, marks: [String: Any] = [:]) -> ToolReply {
        let started = ProcessInfo.processInfo.systemUptime
        let wish = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wish.isEmpty else {
            return .fail("Pass request: the user's words for the change.")
        }
        let caller = chat()
        let result = run(wish, id: id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", marks: marks, caller: caller)
        let total = ProcessInfo.processInfo.systemUptime - started
        switch result {
        case var .success(body):
            log("total \(DesignLane.seconds(total))")
            body["seconds"] = (total * 100).rounded() / 100
            return .ok(body)
        case let .failure(failure):
            log("stopped after \(DesignLane.seconds(total)): \(failure.message.prefix(200))")
            return .fail(failure.message)
        }
    }

    func run(_ request: String, id: String, marks: [String: Any], caller: String?) -> Result<[String: Any], DesignFailure> {
        log("start \(id.isEmpty ? "on the current screen" : id): \(request.prefix(120))")
        var clock = ProcessInfo.processInfo.systemUptime
        func lap() -> String {
            let moment = ProcessInfo.processInfo.systemUptime
            defer { clock = moment }
            return DesignLane.seconds(moment - clock)
        }
        var screen = id
        var title = ""
        var preread: [String: Any]?
        if screen.isEmpty {
            let current: [String: Any]
            switch call("loom_current_screen", [:]) {
            case let .success(object):
                current = object
            case let .failure(failure):
                log("resolve failed: \(failure.message.prefix(200))")
                if failure.kind == .telegram, failure.message.contains("loom_current_screen") {
                    return .failure(DesignFailure(.resolve, "This Telegram build can't tell which screen is open. Pass id (loom_list_screens lists them), or tell the user to update Telegram."))
                }
                return .failure(DesignFailure(.resolve, "No changeable screen is in front (\(failure.message)). Ask the user which screen they mean, or pass id from loom_list_screens."))
            }
            screen = (current["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            title = current["title"] as? String ?? ""
            guard !screen.isEmpty else {
                return .failure(DesignFailure(.resolve, "No changeable screen is in front. Ask the user which screen they mean, or pass id from loom_list_screens."))
            }
            var locked = current["locked"] as? Bool == true
            var why = "current screen"
            let candidates = DesignTarget.candidates(current)
            if !candidates.isEmpty {
                switch pick(request, candidates: candidates, primary: screen) {
                case let .success(picked):
                    if picked.candidate.id != screen {
                        screen = picked.candidate.id
                        title = picked.candidate.title
                        locked = picked.candidate.locked
                    }
                    preread = picked.read
                    why = picked.why
                case let .failure(failure):
                    log("resolve failed: \(failure.message.prefix(200))")
                    return .failure(failure)
                }
            }
            if locked {
                log("resolve id=\(screen): locked")
                return .failure(DesignFailure(.locked, "\(screen) is a locked screen: sign-in, passcode, proxy, recovery, payments, wallet and privacy screens can't be changed. Tell the user."))
            }
            log("resolve id=\(screen) (\(why), \(lap()))")
        } else {
            log("resolve id=\(screen) (given)")
        }
        let components = screen == DesignLane.components
        let read: [String: Any]
        switch preread.map({ Result<[String: Any], DesignFailure>.success($0) }) ?? call(components ? "loom_read_components" : "loom_read_screen", components ? [:] : ["id": screen]) {
        case let .success(object):
            read = object
        case let .failure(failure):
            return .failure(DesignFailure(failure.kind == .telegram ? .read : failure.kind, failure.message))
        }
        let base = read["source"] as? String ?? ""
        guard components || !base.isEmpty else {
            return .failure(DesignFailure(.read, "Telegram returned no source for \(screen)."))
        }
        let source = DesignSource(base)
        log("read \(base.utf8.count) bytes, \(source.lines.count) lines (\(lap()))")
        let sheet = sheets.sheet(action: action)
        log("cheat sheet \(DesignLane.kilobytes(sheet.text.utf8.count)) for \(sheet.key) (\(sheet.cached ? "cached" : "built"), \(lap()))")
        var keep: [ClosedRange<Int>] = []
        var extra = ""
        var asked = false
        var retried = false
        var attempt = 0
        while true {
            attempt += 1
            let prompt = DesignPrompt.make(screen: screen, title: title, request: request, sheet: sheet.text, source: source, keep: keep, extra: extra, components: components)
            log("prompt \(attempt): \(DesignLane.kilobytes(prompt.bytes)), source \(DesignLane.kilobytes(prompt.sourceBytes))\(prompt.hidden.isEmpty ? "" : ", \(prompt.hidden.count) part(s) hidden")")
            let raw: String
            switch model(prompt, attempt: attempt) {
            case let .success(text):
                raw = text
            case let .failure(failure):
                return .failure(failure)
            }
            clock = ProcessInfo.processInfo.systemUptime
            let answer: DesignAnswer
            switch DesignAnswer.parse(raw, lines: source.lines.count) {
            case let .success(parsed):
                answer = parsed
            case let .failure(failure):
                guard !retried else {
                    return .failure(DesignFailure(.answer, "The model's answer couldn't be used (\(failure.message)), so nothing changed. Offer to try again with a smaller request."))
                }
                retried = true
                log("retry: \(failure.message)")
                extra = "Your previous answer couldn't be used: \(failure.message). Reply with the JSON object only."
                continue
            }
            if let refusal = answer.refusal {
                log("the model declined: \(refusal.prefix(200))")
                return .failure(DesignFailure(.refused, "Not changed: \(refusal)"))
            }
            if !answer.need.isEmpty {
                guard !asked else {
                    return .failure(DesignFailure(.answer, "The model kept asking for hidden lines, so nothing changed. Ask the user to name the part of the screen to change."))
                }
                asked = true
                keep = answer.need
                log("the model asked for lines \(answer.need.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ", "))")
                continue
            }
            let patch: DesignPatch
            switch DesignPatch.apply(answer.edits, to: base, source: source, append: components) {
            case let .success(value):
                patch = value
            case let .failure(failure):
                guard !retried else {
                    return .failure(DesignFailure(.apply, "The edits didn't fit the screen (\(failure.message)), so nothing changed. Offer to try again."))
                }
                retried = true
                log("retry: \(failure.message)")
                keep = answer.edits.compactMap { $0.line.map { max(1, $0 - 2) ... $0 + 4 } }
                extra = DesignPrompt.retryNote(previous: answer, problem: failure.message, context: "")
                continue
            }
            var params: [String: Any] = marks
            params["request"] = request
            if !answer.summary.isEmpty {
                params["summary"] = answer.summary
            }
            if components {
                params["source"] = patch.text
            } else {
                params["id"] = screen
                params["edits"] = patch.wire
            }
            let outcome = call(components ? "loom_write_components" : "loom_edit_screen", params)
            var rejection: Rejection?
            var installed: [String: Any] = [:]
            switch outcome {
            case let .success(object):
                rejection = DesignLane.rejection(object)
                installed = object
            case let .failure(failure):
                rejection = DesignLane.rejection(failure.message)
                if rejection == nil {
                    log("apply failed (\(lap())): \(failure.message.prefix(200))")
                    return .failure(failure)
                }
            }
            if let rejection {
                log("apply \(patch.wire.count) edit(s) rejected (\(lap())): \(rejection.problem.prefix(200))")
                guard !retried else {
                    return .failure(DesignFailure(.compile, "Telegram refused the change (\(rejection.problem)), so nothing changed. Offer to try again with a simpler request."))
                }
                retried = true
                log("retry: \(rejection.problem.prefix(200))")
                keep = patch.touched + (rejection.line.map { [max(1, $0 - 3) ... $0 + 3] } ?? [])
                extra = DesignPrompt.retryNote(previous: answer, problem: rejection.problem, context: DesignLane.context(patch.text, line: rejection.line))
                continue
            }
            if components {
                sheets.forget()
            }
            log("apply \(components ? "components" : "\(patch.wire.count) edit(s)"): \(installed["version"].map { "version \($0)" } ?? "installed")\(installed["draft"] as? Bool == true ? " as the editor's draft" : "") (\(lap()))")
            return .success(reply(installed, screen: screen, title: title, summary: answer.summary, caller: caller))
        }
    }

    func pick(_ request: String, candidates: [DesignCandidate], primary: String) -> Result<(candidate: DesignCandidate, read: [String: Any]?, why: String), DesignFailure> {
        let fallback = candidates.first { $0.id == primary } ?? DesignCandidate(id: primary, title: "", kind: "screen", parent: nil, chrome: false, editable: true, locked: false, primary: true)
        let (pool, named) = DesignTarget.pool(request: request, candidates: candidates)
        let needles = DesignTarget.needles(request)
        let known = DesignTarget.knownPlaces(request)
        if !named, !known.isEmpty, case let .success(object) = call("loom_list_screens", [:]) {
            let ids = (object["screens"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            if let id = DesignTarget.listed(ids, places: known), id != primary {
                return .success((DesignCandidate(id: id, title: "", kind: "screen", parent: nil, chrome: false, editable: true, locked: false, primary: false), nil, "named place from loom_list_screens"))
            }
        }
        guard named || !needles.isEmpty || fallback.chrome else {
            return .success((fallback, nil, "current screen"))
        }
        let editable = pool.filter { $0.editable }
        var reads: [String: [String: Any]] = [:]
        if !needles.isEmpty {
            let neighbours = DesignTarget.neighbourTokens(request)
            var found: (candidate: DesignCandidate, object: [String: Any], score: (best: Int, total: Int))?
            for candidate in editable.prefix(DesignTarget.readLimit) {
                guard case let .success(object) = call("loom_read_screen", ["id": candidate.id]), let source = object["source"] as? String else {
                    continue
                }
                reads[candidate.id] = object
                let score = DesignTarget.score(source, needles: needles, neighbours: neighbours)
                guard score.best > 0 else { continue }
                if let current = found, (current.score.best, current.score.total) >= (score.best, score.total) {
                    continue
                }
                found = (candidate, object, score)
            }
            if let found {
                return .success((found.candidate, found.object, "\(named ? "named place, " : "")its source shows \(needles[0])"))
            }
            let parts = pool.filter { $0.isPart && !$0.editable }
            if !parts.isEmpty {
                return .failure(DesignFailure(.resolve, "Not changed: that part is drawn by \(DesignTarget.describeParts(parts)), a part of the screen's document that this Telegram can't change yet. Tell the user in one short line; don't change another screen instead."))
            }
        }
        guard let chosen = editable.first ?? pool.first else {
            return .success((fallback, nil, "current screen"))
        }
        if !chosen.editable, chosen.isPart {
            return .failure(DesignFailure(.resolve, "Not changed: \(DesignTarget.describeParts([chosen])) is a part of the screen's document that this Telegram can't change yet. Tell the user in one short line."))
        }
        return .success((chosen, reads[chosen.id], named ? "named place" : "current screen"))
    }

    func reply(_ installed: [String: Any], screen: String, title: String, summary: String, caller: String?) -> [String: Any] {
        var body: [String: Any] = ["screen": screen, "summary": summary.isEmpty ? "changed" : summary]
        if !title.isEmpty {
            body["title"] = title
        }
        for key in ["version", "versions", "canUndo", "canRedo", "draft", "note", "awaiting_approval"] {
            if let value = installed[key] {
                body[key] = key == "versions" ? DesignLane.versionCount(value) ?? value : value
            }
        }
        if let diff = installed["diff"] as? String, !diff.isEmpty {
            body["diff"] = diff.count > DesignLane.diffLimit ? String(diff.prefix(DesignLane.diffLimit)) + "\n…" : diff
        }
        if installed["draft"] as? Bool == true {
            body["next"] = "Saved as the unapplied draft in the open Loom editor; tell the user to press Run there."
        } else if installed["awaiting_approval"] != nil {
            body["next"] = "Telegram is waiting for the user's approval; say so in one line."
        } else {
            body["next"] = "The change is live. Reply in one short line: the user sees it and has Undo. To step back, forward or to the original use loom_undo, loom_redo or loom_goto(id, 0)."
            var change = DesignChange(chat: caller, screen: screen, title: title, summary: summary)
            change.update(installed)
            applied?(change)
        }
        return body
    }
}
