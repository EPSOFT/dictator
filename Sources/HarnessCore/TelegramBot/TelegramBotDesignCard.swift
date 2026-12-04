import Foundation

public struct TelegramBotDesignButton: Equatable {
    public enum Step: String, CaseIterable {
        case undo = "u"
        case redo = "r"
        case original = "o"

        public var action: String {
            switch self {
            case .undo: return "loom_undo"
            case .redo: return "loom_redo"
            case .original: return "loom_goto"
            }
        }

        var label: String {
            switch self {
            case .undo: return "↩︎ " + CoreL10n.tr("telegramBotDesign.undo")
            case .redo: return "↪︎ " + CoreL10n.tr("telegramBotDesign.redo")
            case .original: return "⏮ " + CoreL10n.tr("telegramBotDesign.original")
            }
        }

        var done: String {
            switch self {
            case .undo: return CoreL10n.tr("telegramBotDesign.done.undo")
            case .redo: return CoreL10n.tr("telegramBotDesign.done.redo")
            case .original: return CoreL10n.tr("telegramBotDesign.done.original")
            }
        }
    }

    public let step: Step
    public let token: String

    public static let prefix = "d:"

    public static func data(_ step: Step, token: String) -> String {
        return prefix + step.rawValue + ":" + token
    }

    public static func parse(_ data: String) -> TelegramBotDesignButton? {
        let parts = data.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "d", let step = Step(rawValue: String(parts[1])), parts[2].count == 32, parts[2].allSatisfy(\.isHexDigit) else {
            return nil
        }
        return TelegramBotDesignButton(step: step, token: String(parts[2]))
    }
}

public struct TelegramBotDesignCard: Equatable {
    public static let lifetime: TimeInterval = 24 * 3600
    public static let limit = 32

    public var change: DesignChange
    public let owner: TelegramBotOwner
    public let created: Date
    public var message: Int64?

    public init(change: DesignChange, owner: TelegramBotOwner, created: Date, message: Int64? = nil) {
        self.change = change
        self.owner = owner
        self.created = created
        self.message = message
    }

    public var steps: [TelegramBotDesignButton.Step] {
        var steps: [TelegramBotDesignButton.Step] = []
        if change.canUndo {
            steps.append(.undo)
        }
        if change.canRedo {
            steps.append(.redo)
        }
        if change.version != 0 {
            steps.append(.original)
        }
        return steps
    }

    public func keyboard(_ token: String) -> [String: Any] {
        let row = steps.map { ["text": $0.label, "callback_data": TelegramBotDesignButton.data($0, token: token)] }
        return ["inline_keyboard": row.isEmpty ? [[[String: String]]]() : [row]]
    }

    public var body: TelegramBotFormatted {
        var out = TelegramBotTextBuilder()
        out.append("🎨 ")
        let start = out.length
        out.append(String((change.summary.isEmpty ? CoreL10n.tr("telegramBotDesign.changed") : change.summary).prefix(200)))
        out.mark("bold", from: start)
        let place = change.title.isEmpty ? change.screen : change.title
        let version: String
        switch change.version {
        case 0?:
            version = CoreL10n.tr("telegramBotDesign.original")
        case let number?:
            version = CoreL10n.tr("telegramBotDesign.version", CoreL10n.argument(number))
        case nil:
            version = ""
        }
        out.append("\n" + place + (version.isEmpty ? "" : " · " + version))
        return out.formatted
    }
}
