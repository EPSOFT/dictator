import Foundation

struct GoldenLayer: Codable, Equatable {
    struct File: Codable, Equatable {
        let path: String
        let bytes: Int64
        let sha256: String
    }

    struct Archive: Codable, Equatable {
        let name: String
        let bytes: Int64
        let sha256: String
    }

    let name: String
    let fingerprint: String
    let baseFingerprint: String?
    let rawBytes: Int64?
    let files: [File]
    let archive: Archive

    static func fingerprint(_ files: [File]) -> String {
        TelegramAssets.fingerprint(files.map { (path: $0.path, bytes: $0.bytes, sha256: $0.sha256) })
    }

    func validate(name expected: String, base: String?) throws {
        let baseImage = expected == "golden-base"
        let members = baseImage ? ["dictator-arm64.raw.zst", "inputs.json"] : ["check.sh", "inputs.json", "install.sh", "payload.tar.xz"]
        func hex(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        guard name == expected, baseFingerprint == base,
              baseImage ? (1...64 << 30).contains(rawBytes ?? 0) : rawBytes == nil && base != nil,
              files.map(\.path).sorted() == members,
              files.allSatisfy({ (1...16 << 30).contains($0.bytes) && hex($0.sha256) }),
              fingerprint == Self.fingerprint(files), archive.name == "dictator-\(name)-\(fingerprint).tar",
              (1...16 << 30).contains(archive.bytes), hex(archive.sha256) else {
            throw HarnessFailure("Invalid golden layer manifest for \(expected)")
        }
    }

    var directory: String { "\(name)/\(fingerprint)" }
}

struct GoldenCatalog: Codable {
    let build: String
    let layers: [String: GoldenLayer]
}
