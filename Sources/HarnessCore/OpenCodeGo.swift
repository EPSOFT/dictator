import CryptoKit
import Foundation

enum OpenCodeGo {
    static let sessionHeader = "x-opencode-session"

    static func matches(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "opencode.ai",
              url.port == nil || url.port == 443 else { return false }
        let path = url.pathComponents.dropFirst().prefix(2)
        return path.elementsEqual(["inference", "go"]) || path.elementsEqual(["zen", "go"])
    }

    static func configure(_ request: inout URLRequest, session: String? = nil) {
        guard matches(request.url) else { return }
        let scope = session.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let identifier = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        request.setValue(identifier, forHTTPHeaderField: sessionHeader)
        request.setValue("Dictator/1.0", forHTTPHeaderField: "User-Agent")
    }
}
