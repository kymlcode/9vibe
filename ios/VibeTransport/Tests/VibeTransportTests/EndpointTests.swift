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

    // Starscream sets RSV1 on PONG/close once deflate is negotiated and ws servers refuse it (docs/relay-design.md).
    func testCompressionIsOffForEveryKindOfEndpoint() {
        let backend = URL(string: "https://9vibe.cc")!
        XCTAssertFalse(HostEndpoint(url: backend).compress)
        XCTAssertFalse(HostEndpoint.resolved(address: backend, backend: backend, apiKeyHead: head).compress, "relay")
        XCTAssertFalse(HostEndpoint.resolved(address: URL(string: "https://abc.trycloudflare.com")!, backend: backend, apiKeyHead: head).compress, "tunnel")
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

    func testOnlyAKeyHeadIsEverSent() {
        let backend = URL(string: "https://9vibe.cc")!
        let relay = { (value: String) in HostEndpoint.resolved(address: backend, backend: backend, apiKeyHead: value).extraHeaders }
        XCTAssertEqual(relay(head), ["x-9vibe-head": head])
        for bad in ["\(head)-mnpqrstu", "sk-abcd1234-qrstuvwx\n", " \(head)", "garbage", "", "sk-ABCD1234-qrstuvwx", "sk-abcd1234-qrstuvw0", "sk-abcd1234-qrstuvwxy"] {
            XCTAssertTrue(relay(bad).isEmpty, "\(bad.debugDescription) must not become a header")
        }
    }
}
