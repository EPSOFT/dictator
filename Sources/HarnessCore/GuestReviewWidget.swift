import Foundation
import LoomWidgetKit
import ImageIO
import UniformTypeIdentifiers

public struct ReviewCard {
    public struct Action: Equatable {
        public let label: String
        public let message: String

        public init(label: String, message: String) {
            self.label = label
            self.message = message
        }
    }

    public static let defaultActions = [Action(label: CoreL10n.tr("review.action.send"), message: "Send it"), Action(label: CoreL10n.diagnostic("Try again"), message: "Try again"), Action(label: CoreL10n.tr("review.action.more"), message: "Show more options")]
    public static let maxActions = 4
    static let askLimit = LoomWidget.maxAskBytes

    public var title: String
    public var to: String
    public var text: String
    public var note: String
    public var image: Data?
    public var fileName: String
    public var fileSize: Int
    public var actions: [Action]

    public init(title: String = "", to: String = "", text: String = "", note: String = "", image: Data? = nil, fileName: String = "", fileSize: Int = 0, actions: [Action] = []) {
        self.title = title
        self.to = to
        self.text = text
        self.note = note
        self.image = image
        self.fileName = fileName
        self.fileSize = fileSize
        self.actions = actions
    }

    public static func ask(_ message: String) -> String {
        var value = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("/") {
            value.removeFirst()
        }
        while value.utf8.count > askLimit {
            value.removeLast()
        }
        return value.isEmpty ? "Send it" : value
    }

    public var state: [String: Any] {
        let shown = Array((actions.isEmpty ? ReviewCard.defaultActions : actions).prefix(ReviewCard.maxActions))
        let ext = String((fileName as NSString).pathExtension.prefix(4)).uppercased()
        return [
            "title": title.isEmpty ? CoreL10n.tr("review.readyToSend") : title,
            "to": to,
            "text": text,
            "note": note,
            "fileName": fileName,
            "fileKind": ext.isEmpty ? CoreL10n.tr("review.file") : ext,
            "fileSize": ReviewCard.sizeText(fileSize),
            "actions": shown.map { ["label": $0.label, "ask": ReviewCard.ask($0.message)] }
        ]
    }

    public static let loom = #"""
    title "Review"
    state title = ""
    state to = ""
    state text = ""
    state note = ""
    state fileName = ""
    state fileKind = ""
    state fileSize = ""
    state actions = []
    state chosen = -1

    VStack(spacing: 12, alignment: .leading) {
        HStack(spacing: 10) {
            ZStack {
                Rect().frame(width: 32, height: 32).background(.accent).cornerRadius(10)
                Image("eye").frame(width: 16, height: 16).color(.accentText)
            }
            VStack(spacing: 1, alignment: .leading) {
                Text(title).font(size: 15, weight: .semibold).lineLimit(1)
                if to != "" { Text("→ \(to)").font(size: 12).color(.secondary).lineLimit(1) }
            }
        }
        if text != "" {
            Text(text).font(size: 14).padding(h: 12, v: 10).fillWidth().background(.card).cornerRadius(14)
        }
        if fileName != "" {
            HStack(spacing: 10) {
                ZStack {
                    Rect().frame(width: 42, height: 42).background(.accent).cornerRadius(12)
                    Text(fileKind).font(size: 11, weight: .bold).color(.accentText)
                }
                VStack(spacing: 2, alignment: .leading) {
                    Text(fileName).font(size: 14, weight: .medium)
                    if fileSize != "" { Text(fileSize).font(size: 12).color(.secondary) }
                }
            }.padding(8).fillWidth().background(.card).cornerRadius(14)
        }
        if note != "" { Text(note).font(size: 12).color(.secondary) }
        for action, i in slice(actions, 0, 4) key i {
            Button(action.label) {
                if chosen < 0 {
                    chosen = i
                    emit("ask", action.ask)
                }
            }.fillWidth().opacity(chosen < 0 || chosen == i ? 1 : 0.45).background(i == 0 ? .accent : .surface).color(i == 0 ? .accentText : .accent).id("action-\(i)")
        }
    }.padding(14).fillWidth().background(.surface).cornerRadius(20)
    """#

    static func thumbnail(_ data: Data, budget: Int, limit: Int = MediaAnalyzer.pixelLimit) -> Data? {
        guard budget > 4_000, let size = MediaAnalyzer.pixelSize(data: data), Double(size.width) * Double(size.height) <= Double(limit), let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        for side in [1_100, 820, 600, 440] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            for quality in [0.82, 0.68, 0.54] {
                let out = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
                    return nil
                }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(destination), out.length <= budget {
                    return out as Data
                }
            }
        }
        return nil
    }

    static func sizeText(_ bytes: Int) -> String {
        guard bytes > 0 else {
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

}
