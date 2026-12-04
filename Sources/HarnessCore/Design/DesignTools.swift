import Foundation

public enum DesignTools {
    public static let changeDesign = "change_design"

    public static let tools: [[String: Any]] = [
        ToolCatalog.tool(changeDesign, "The one call for any change to how one of Telegram's own screens looks or is laid out: sizes, spacing, colours, fonts, order, showing or hiding parts, the window layout. Pass the user's words as request; nothing needs to be read first. Dictator takes the screen in front (or id), makes the edit with a fast model, and Telegram applies it at once with an Undo card for the user. App-wide spacing or size (\"make everything more compact\") is id \"components\". Returns a summary, the version and a short diff. To step back, forward or to an earlier look use mcp__telegram__loom_undo, loom_redo, loom_goto and loom_history.", [
            "request": ["type": "string", "description": "The user's words for the change, as they said them."],
            "id": ["type": "string", "description": "Only when the user means another screen than the one in front: its id from loom_list_screens, or \"components\" for spacing and sizes across the app."],
        ], required: ["request"])
    ]

    public static let names: Set<String> = [changeDesign]

    static let screenId: [String: Any] = ["type": "string", "description": "Screen id, as change_design or loom_list_screens returned it; \"components\" for the app-wide component library."]

    public static let telegramFallbacks: [[String: Any]] = [
        ["name": "loom_current_screen", "group": "screen", "title": "Current screen", "subtitle": "The screen the user is looking at", "rule": "allow",
         "description": "The Loom screen the user is looking at: {id, title, locked, overridden}. With the floating assistant, the screen of the window under it.", "parameters": [String: Any](), "required": [String]()],
        ["name": "loom_history", "group": "screen", "title": "Screen history", "subtitle": "Earlier looks of a screen", "rule": "allow",
         "description": "The versions of a screen's look: {current, versions: [{version, request, date, summary}]}. Version 0 is the original.", "parameters": ["id": screenId], "required": ["id"]],
        ["name": "loom_undo", "group": "screen", "title": "Undo a screen change", "subtitle": "Back one step", "rule": "allow",
         "description": "Steps a screen back to its previous look at once (steps, default 1). Returns {diff, version, versions, canUndo, canRedo}.", "parameters": ["id": screenId, "steps": ["type": "integer", "minimum": 1, "description": "How many steps back, default 1."]], "required": ["id"]],
        ["name": "loom_redo", "group": "screen", "title": "Redo a screen change", "subtitle": "Forward one step", "rule": "allow",
         "description": "Steps a screen forward again after an undo, at once (steps, default 1). Returns {diff, version, versions, canUndo, canRedo}.", "parameters": ["id": screenId, "steps": ["type": "integer", "minimum": 1, "description": "How many steps forward, default 1."]], "required": ["id"]],
        ["name": "loom_goto", "group": "screen", "title": "Restore a screen version", "subtitle": "Go to an earlier look", "rule": "allow",
         "description": "Shows a screen as it was at a version from loom_history, at once; version 0 is the original. The history is kept, so loom_redo still works. Returns {diff, version, versions, canUndo, canRedo}.", "parameters": ["id": screenId, "version": ["type": "integer", "minimum": 0, "description": "The version from loom_history; 0 is the original."]], "required": ["id", "version"]],
    ]

    static func withFallbacks(_ tools: [[String: Any]]) -> [[String: Any]] {
        let present = Set(tools.compactMap { $0["name"] as? String })
        return tools + telegramFallbacks.filter { !present.contains($0["name"] as? String ?? "") }
    }

    public static func marks(_ arguments: ToolArguments) -> [String: Any] {
        var marks: [String: Any] = [:]
        if arguments.bool(InjectionGuard.taintedParameter) == true {
            marks[InjectionGuard.taintedParameter] = true
            if let said = arguments.optionalString(InjectionGuard.saidParameter) {
                marks[InjectionGuard.saidParameter] = said
            }
        }
        return marks
    }
}

public final class DesignChanges {
    public static let lifetime: TimeInterval = 900

    private let lock = NSLock()
    private var latest: [String: (change: DesignChange, at: Date)] = [:]
    private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public func note(_ change: DesignChange) {
        guard let chat = change.chat else {
            return
        }
        lock.lock()
        let moment = now()
        latest = latest.filter { moment.timeIntervalSince($0.value.at) < DesignChanges.lifetime }
        latest[chat] = (change, moment)
        lock.unlock()
    }

    public func take(chat: String) -> DesignChange? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = latest.removeValue(forKey: chat), now().timeIntervalSince(entry.at) < DesignChanges.lifetime else {
            return nil
        }
        return entry.change
    }
}
