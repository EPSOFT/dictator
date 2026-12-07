import Foundation

public final class GuestNameLookup {
    public static let route = "/harness/resolve"
    public static let systemResolver = "127.0.0.153"
    static let wait: TimeInterval = 3
    static let maximumPending = 16
    static let refusedSuffixes = ["local", "localhost", "arpa", "invalid", "test", "onion"]

    private let resolve: (String) -> [String]
    private let lock = NSLock()
    private var pending = 0
    private let queue = DispatchQueue(label: "agent-harness.guest-names", attributes: .concurrent)

    public init(resolve: @escaping (String) -> [String] = { Host(name: $0).addresses }) {
        self.resolve = resolve
    }

    public static func acceptable(_ name: String) -> String? {
        var lowered = name.lowercased()
        if lowered.hasSuffix(".") {
            lowered.removeLast()
        }
        guard lowered.utf8.count <= 253 else { return nil }
        let labels = lowered.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
        for label in labels {
            guard (1...63).contains(label.utf8.count), label.utf8.allSatisfy(allowed.contains), label.first != "-", label.last != "-" else { return nil }
        }
        guard !last.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), !refusedSuffixes.contains(String(last)) else { return nil }
        return lowered
    }

    public func addresses(of name: String) -> [String]? {
        lock.lock()
        guard pending < GuestNameLookup.maximumPending else {
            lock.unlock()
            return nil
        }
        pending += 1
        lock.unlock()
        let done = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var result: [String]?
        queue.async { [self] in
            let found = resolve(name)
            resultLock.lock()
            result = found
            resultLock.unlock()
            lock.lock()
            pending -= 1
            lock.unlock()
            done.signal()
        }
        guard done.wait(timeout: .now() + GuestNameLookup.wait) == .success else { return nil }
        resultLock.lock()
        defer { resultLock.unlock() }
        return result.map(GuestNameLookup.numeric)
    }

    static func numeric(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses.filter { address in
            return routable(address) && seen.insert(address).inserted
        }
    }

    static func routable(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4 {
            let octets = parts.compactMap { part -> Int? in
                guard (1...3).contains(part.count), part.allSatisfy(\.isASCII), let value = Int(part), value <= 255 else { return nil }
                return value
            }
            guard octets.count == 4 else { return false }
            return octets[0] != 0 && octets[0] != 127 && !(octets[0] == 169 && octets[1] == 254)
        }
        let lowered = address.lowercased()
        guard lowered.contains(":"), lowered.allSatisfy({ "0123456789abcdef:.".contains($0) }) else { return false }
        return lowered != "::" && lowered != "::1" && !lowered.hasPrefix("fe8") && !lowered.hasPrefix("fe9") && !lowered.hasPrefix("fea") && !lowered.hasPrefix("feb") && !lowered.hasPrefix("::ffff:")
    }
}
