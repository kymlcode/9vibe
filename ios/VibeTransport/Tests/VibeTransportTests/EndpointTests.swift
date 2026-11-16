import XCTest
@testable import VibeTransport

final class EndpointTests: XCTestCase {
    private let head = "sk-abcd1234-qrstuvwx"

    func testBackendOwnAddressIsARelayAndGetsTheHeadHeader() {
        let backend = URL(string: "https://9vibe.cc")!
        let e = HostEndpoint.resolved(address: URL(string: "https://9vibe.cc")!, backend: backend, apiKeyHead: head)
        XCTAssertEqual(e.extraHeaders, ["x-9vibe-head": head])
        XCTAssertEqual(e.path, "/socket.io")
    }

    func testCaseAndDefaultPortAreTheSameOrigin() {
        let e = HostEndpoint.resolved(address: URL(string: "https://9VIBE.cc:443")!, backend: URL(string: "https://9vibe.cc")!, apiKeyHead: head)
        XCTAssertEqual(e.extraHeaders["x-9vibe-head"], head)
    }

    func testATunnelOrLanAddressGetsNoHeader() {
        let backend = URL(string: "https://9vibe.cc")!
        for other in ["https://abc.trycloudflare.com", "http://192.168.1.5:2308", "https://9vibe.cc:8443", "http://9vibe.cc", "https://evil.9vibe.cc"] {
            let e = HostEndpoint.resolved(address: URL(string: other)!, backend: backend, apiKeyHead: head)
            XCTAssertTrue(e.extraHeaders.isEmpty, other)
        }
    }

    func testNoBackendMeansNoHeader() {
        XCTAssertTrue(HostEndpoint.resolved(address: URL(string: "https://9vibe.cc")!, backend: nil, apiKeyHead: head).extraHeaders.isEmpty)
    }

    func testOnlyTheHeadIsEverSent() {
        let e = HostEndpoint.resolved(address: URL(string: "https://9vibe.cc")!, backend: URL(string: "https://9vibe.cc")!, apiKeyHead: head)
        XCTAssertFalse(e.extraHeaders.values.contains { $0.split(separator: "-").count > 3 }, "a key with a TAIL must never reach a header")
    }
}
