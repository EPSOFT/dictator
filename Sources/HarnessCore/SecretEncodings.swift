import Foundation

enum SecretEncodings {
    static let minimumEmbeddedBase64Length = 8

    static func variants(of value: String) -> [String] {
        let bytes = Array(value.utf8)
        var found: [String] = []
        func add(_ text: String) {
            guard !text.isEmpty, text != value, !found.contains(text) else { return }
            found.append(text)
        }
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let uriComponent = unreserved.union("!*'()".utf8)
        for keep in [unreserved, uriComponent, Set<UInt8>()] {
            for uppercase in [true, false] {
                let encoded = percentEncoded(bytes, keeping: keep, uppercase: uppercase)
                add(encoded)
                add(encoded.replacingOccurrences(of: "%20", with: "+"))
            }
        }
        add(hex(bytes, uppercase: false))
        add(hex(bytes, uppercase: true))
        let standard = Data(bytes).base64EncodedString()
        for text in [standard, standard.replacingOccurrences(of: "=", with: "")] {
            add(text)
            add(urlSafe(text))
        }
        for dropped in 0 ..< 3 where bytes.count > dropped {
            let tail = Array(bytes.dropFirst(dropped))
            let stableLength = tail.count / 3 * 4
            guard stableLength >= minimumEmbeddedBase64Length else { continue }
            let stable = String(Data(tail).base64EncodedString().prefix(stableLength))
            add(stable)
            add(urlSafe(stable))
        }
        return found
    }

    private static func urlSafe(_ base64: String) -> String {
        base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    private static func hex(_ bytes: [UInt8], uppercase: Bool) -> String {
        bytes.map { String(format: uppercase ? "%02X" : "%02x", $0) }.joined()
    }

    private static func percentEncoded(_ bytes: [UInt8], keeping: Set<UInt8>, uppercase: Bool) -> String {
        var text = ""
        for byte in bytes {
            if keeping.contains(byte) {
                text.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                text += String(format: uppercase ? "%%%02X" : "%%%02x", byte)
            }
        }
        return text
    }
}
