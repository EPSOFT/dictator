import AppKit
import Carbon
import Foundation
import OSAKit

enum NotesCommand: String {
    case folders, folder, search, read, inspect, create, append
}

protocol MacNoteStore: MacAppPermission {
    func run(_ command: NotesCommand, arguments: [String]) throws -> [String: Any]
}

struct NotesScript {
    static func execute(source: String, arguments: [Any], handler: String = "dispatch") throws -> [String: Any] {
        guard let language = OSALanguage(forName: "JavaScript") else { throw HarnessFailure(CoreL10n.message("macApp.unavailable")) }
        let instance = OSALanguageInstance(language: language)
        let script = OSAScript(source: source, from: nil, languageInstance: instance, using: [])
        var error: NSDictionary?
        guard let result = script.executeHandler(withName: handler, arguments: arguments, error: &error)?.stringValue,
              result.utf8.count <= 160 * 1024, let object = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else {
            throw HarnessFailure(CoreL10n.message("notes.unavailable"))
        }
        return object
    }

    static func source() throws -> String {
        guard let url = CoreL10n.bundle.url(forResource: "MacNotes", withExtension: "js") else { throw HarnessFailure(CoreL10n.message("macApp.unavailable")) }
        return try String(contentsOf: url, encoding: .utf8)
    }
}

final class AppleEventNoteStore: MacNoteStore {
    private let bundleID = "com.apple.Notes"
    private let queue = DispatchQueue(label: "Dictator.Notes", qos: .userInitiated)
    private let execute: (NotesCommand, [String]) throws -> [String: Any]

    init(execute: @escaping (NotesCommand, [String]) throws -> [String: Any] = { command, args in
        try NotesScript.execute(source: NotesScript.source(), arguments: [command.rawValue, args])
    }) {
        self.execute = execute
    }

    private var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }

    private func probe(_ app: NSRunningApplication, ask: Bool) -> MacAppAccess {
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAECountElements), targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyDirectObject))
        event.setParam(NSAppleEventDescriptor(typeCode: OSType(cFolder)), forKeyword: AEKeyword(keyAEObjectClass))
        var options: NSAppleEventDescriptor.SendOptions = [.waitForReply, .neverInteract]
        if !ask { options.insert(.init(rawValue: UInt(kAEDoNotPromptForUserConsent))) }
        let code: Int
        do {
            let reply = try event.sendEvent(options: options, timeout: ask ? 120 : 2)
            code = Int(reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0)
        } catch {
            code = (error as NSError).code
        }
        switch code {
        case 0: return .granted
        case Int(errAEEventNotPermitted): return .denied
        default: return .undetermined
        }
    }

    var access: MacAppAccess {
        guard let running else { return .inactive }
        return probe(running, ask: false)
    }

    private func launch() throws -> NSRunningApplication {
        if let running { return running }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in done.signal() }
        guard done.wait(timeout: .now() + 15) == .success, let running else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
        return running
    }

    func prepareForUse() throws {
        _ = try launch()
    }

    func requestAccess(_ completion: @escaping (Error?) -> Void) {
        queue.async {
            do {
                guard self.probe(try self.launch(), ask: true) == .granted else { throw HarnessFailure(CoreL10n.message("macApp.denied", MacAppPlugin.notes.name)) }
                completion(nil)
            } catch { completion(error) }
        }
    }

    func run(_ command: NotesCommand, arguments: [String]) throws -> [String: Any] {
        try queue.sync {
            var args = arguments
            var temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            if command == .append {
                guard arguments.count == 3 else { throw MacToolField.invalid("append") }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                temporary = directory
                let file = directory.appendingPathComponent("Append.txt")
                try Data(arguments[2].utf8).write(to: file, options: .atomic)
                args[2] = file.path
            }
            let result = try execute(command, args)
            switch result["error"] as? String {
            case "changed": throw HarnessFailure(CoreL10n.message("macApp.changed"))
            case "page": throw MacToolField.invalid("page_token")
            case .some: throw HarnessFailure(CoreL10n.message("notes.unavailable"))
            case nil: return result
            }
        }
    }
}
