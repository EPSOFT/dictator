import Foundation

enum MessageWriter {
    case socket(SocketWriter)
    case deferred(LiveTurn)

    var socket: SocketWriter? {
        if case let .socket(writer) = self { return writer }
        return nil
    }

    var turn: LiveTurn? {
        if case let .deferred(turn) = self { return turn }
        return nil
    }

    var failed: Bool { socket?.failed == true }

    func writeHead(status: Int, headers: [(String, String)], contentLength: Int?) {
        socket?.writeHead(status: status, headers: headers, contentLength: contentLength)
    }

    func writeLine(_ object: [String: Any]) {
        switch self {
        case let .socket(writer):
            writer.writeLine(object)
        case let .deferred(turn):
            if object["reply"] != nil {
                turn.finish(object, state: .done)
            } else if object["error"] != nil {
                turn.finish(object, state: .failed)
            } else if object["turn"] == nil {
                turn.emit(object)
            }
        }
    }

    func respondJSON(status: Int, _ object: [String: Any]) {
        if let socket {
            socket.respondJSON(status: status, object)
        } else {
            writeLine(object)
        }
    }
}
