import LoomCompilerServer
import LoomCompilerXPC
@testable import LoomWidgetKit
import XCTest

class WidgetCompilerTestCase: XCTestCase {
    private final class Delegate: NSObject, NSXPCListenerDelegate {
        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = LoomCompilerXPCInterface.service()
            connection.exportedObject = LoomCompileSession()
            connection.resume()
            return true
        }
    }

    private static let delegate = Delegate()
    private static let listener: NSXPCListener = {
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        return listener
    }()

    override class func setUp() {
        super.setUp()
        let endpoint = listener.endpoint
        LoomWidget.compiler = LoomCompilerClient(makeConnection: { NSXPCConnection(listenerEndpoint: endpoint) })
    }
}
