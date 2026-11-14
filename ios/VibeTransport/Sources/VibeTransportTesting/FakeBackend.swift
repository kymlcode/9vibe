import Foundation
import VibeTransport

/// Answers the backend's `POST /api/connect` from a closure, so the tests control exactly what a (possibly hostile) backend says.
public final class FakeBackend: URLProtocol {
    nonisolated(unsafe) public static var handler: ((URLRequest) throws -> (Int, Data))?
    nonisolated(unsafe) public static var requests: [URLRequest] = []

    /// A client whose every request is answered by `h` (status, body); a thrown error is a network failure.
    public static func client(_ h: @escaping (URLRequest) throws -> (Int, Data)) -> BackendClient {
        handler = h
        requests = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FakeBackend.self]
        return BackendClient(baseURL: URL(string: "https://backend.test")!, session: URLSession(configuration: cfg))
    }

    public override class func canInit(with request: URLRequest) -> Bool { true }
    public override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    public override func startLoading() {
        Self.requests.append(request)
        do {
            let (status, body) = try Self.handler!(request)
            let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    public override func stopLoading() {}
}
