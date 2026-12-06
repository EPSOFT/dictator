import Foundation

final class EndpointMetadata: NSObject, URLSessionDataDelegate {
    static let byteLimit = 1024 * 1024

    private let finished = DispatchSemaphore(value: 0)
    private var body = Data()
    private var status: Int?
    private var oversized = false

    static func tokens(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int(exactly: number), count > 0 else { return nil }
        return count
    }

    private static func object(_ data: Data) -> [String: Any]? {
        guard data.count <= byteLimit else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func models(in data: Data) -> [[String: Any]] {
        return object(data)?["data"] as? [[String: Any]] ?? []
    }

    private static func activeContext(in data: Data) -> Int? {
        let settings = object(data)?["default_generation_settings"] as? [String: Any]
        return tokens(settings?["n_ctx"])
    }

    static func contextLength(for item: [String: Any]?, request: URLRequest, fetch: LLMKeyValidator.Fetch) -> Int? {
        let training = tokens((item?["meta"] as? [String: Any])?["n_ctx_train"])
        let advertised = ["context_length", "max_model_len", "max_context_length"].compactMap { tokens(item?[$0]) }.min()
        if training == nil, let advertised { return advertised }
        guard var root = request.url?.deletingLastPathComponent() else { return advertised ?? training }
        if root.lastPathComponent == "v1" { root.deleteLastPathComponent() }
        var props = request
        props.url = root.appendingPathComponent("props")
        props.timeoutInterval = 3
        if let reply = fetch(props), reply.status == 200, let active = activeContext(in: reply.body) {
            return min(active, advertised ?? active)
        }
        return advertised ?? training
    }

    static func fetch(_ request: URLRequest, session: URLSession = LLMKeyValidator.apiSession) -> (status: Int, body: Data)? {
        let result = EndpointMetadata()
        let task = session.dataTask(with: request)
        task.delegate = result
        task.resume()
        guard result.finished.wait(timeout: .now() + request.timeoutInterval) == .success else {
            task.cancel()
            return nil
        }
        return result.status.map { ($0, result.oversized ? Data() : result.body) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let origin = task.originalRequest?.url
        let url = request.url
        let sameOrigin = url?.scheme == origin?.scheme && url?.host == origin?.host && url?.port == origin?.port
        completionHandler(sameOrigin ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode
        oversized = response.expectedContentLength > Int64(Self.byteLimit)
        completionHandler(oversized ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if data.count > Self.byteLimit - body.count {
            oversized = true
            dataTask.cancel()
        } else if !oversized {
            body.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil && !oversized { status = nil }
        finished.signal()
    }
}
