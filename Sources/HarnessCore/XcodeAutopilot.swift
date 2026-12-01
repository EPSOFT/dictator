import Foundation

enum XcodeAutopilot {
    static let openTool = "XcodeOpenWorkspace"

    static func handles(_ server: MacMCPServer) -> Bool {
        return server.id == "xcode" || (server.command == "xcrun" && server.args.first == "mcpbridge")
    }

    static func needsApproval(_ text: String) -> Bool {
        return text.contains("isn't approved to use Xcode")
    }

    static func stillResolving(_ text: String) -> Bool {
        return text.contains("timed out waiting for hasResolvedInitialRunDestination")
    }

    static let notOpen = "I couldn't get the open workspace from Xcode. Open your project and respond to the macOS Automation prompt if it appears, then ask again. You can also tell me the workspace path. Xcode may ask separately to allow the agent."

    static func openWorkspacePath() -> String? {
        let script = """
        if application id "com.apple.dt.Xcode" is running then
            tell application id "com.apple.dt.Xcode"
                try
                    return path of active workspace document
                end try
                try
                    return path of first workspace document
                end try
            end tell
        end if
        return ""
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        return workspacePath(from: process)
    }

    static func workspacePath(from process: Process, timeout: TimeInterval = 60) -> String? {
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else {
            return nil
        }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            ChildProcesses.finish([process], grace: 0.2)
            return nil
        }
        guard process.terminationStatus == 0,
              let data = try? output.fileHandleForReading.readToEnd() else {
            return nil
        }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
