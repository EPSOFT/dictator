import Darwin
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: publish-cli-bundle.swift <staged bundle> <destination>\n".utf8))
    exit(2)
}

let staged = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]
if rename(staged, destination) != 0 {
    let failure = errno
    let occupied = failure == EEXIST || failure == ENOTEMPTY
    guard occupied, renamex_np(staged, destination, UInt32(RENAME_SWAP)) == 0 else {
        let code = occupied ? errno : failure
        let detail = POSIXErrorCode(rawValue: code).map { POSIXError($0).localizedDescription } ?? "error \(code)"
        FileHandle.standardError.write(Data("couldn't publish CLI bundle: \(detail)\n".utf8))
        exit(1)
    }
}
