import Foundation

final class ToolCallScope {
    private static let threadKey = "HarnessCore.ToolCallScope"
    private static let lock = NSLock()
    private static var issued = 0

    let id: Int
    let pinned: String?
    let windowlessTaint: Bool?
    private var chosen: [String: String] = [:]
    private var exact: Set<String> = []
    private var unattributed: [String: (keys: [String], last: String?, orphaned: Bool)] = [:]
    private var endings: [() -> Void] = []

    private init(pinned: String?, windowlessTaint: Bool?) {
        self.pinned = pinned
        self.windowlessTaint = windowlessTaint
        ToolCallScope.lock.lock()
        ToolCallScope.issued += 1
        id = ToolCallScope.issued
        ToolCallScope.lock.unlock()
    }

    static var current: ToolCallScope? {
        return Thread.current.threadDictionary[threadKey] as? ToolCallScope
    }

    static func run<Value>(pinned: String? = nil, windowlessTaint: Bool? = nil, _ body: () throws -> Value) rethrows -> Value {
        let dictionary = Thread.current.threadDictionary
        let outer = dictionary[threadKey]
        let previous = outer as? ToolCallScope
        let scope = ToolCallScope(pinned: pinned ?? previous?.pinned, windowlessTaint: windowlessTaint ?? (pinned == nil ? previous?.windowlessTaint : nil))
        dictionary[threadKey] = scope
        defer {
            scope.endings.forEach { $0() }
            scope.endings = []
            if let outer {
                dictionary[threadKey] = outer
            } else {
                dictionary.removeObject(forKey: threadKey)
            }
        }
        return try body()
    }

    func key(_ link: String) -> String? {
        return chosen[link]
    }

    func choose(_ key: String, _ link: String, exact isExact: Bool = false) {
        chosen[link] = key
        if isExact {
            exact.insert(link)
        } else {
            exact.remove(link)
        }
    }

    func isExact(_ link: String) -> Bool {
        return exact.contains(link)
    }

    func settled(_ link: String) -> (keys: [String], last: String?, orphaned: Bool)? {
        return unattributed[link]
    }

    func settle(keys: [String], last: String?, orphaned: Bool = false, _ link: String) {
        unattributed[link] = (keys, last, orphaned)
    }

    func onEnd(_ ending: @escaping () -> Void) {
        endings.append(ending)
    }
}
