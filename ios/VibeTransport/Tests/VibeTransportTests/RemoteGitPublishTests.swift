import XCTest
@testable import VibeTransport
import VibeTransportTesting
import VibeProtocol

@MainActor
final class RemoteGitPublishTests: XCTestCase {
    private func makeGit(_ reply: @escaping (String, [String: Any]) -> [String: Any]) async throws -> (RemoteGit, HostConnection) {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in [reply(event, items.first as? [String: Any] ?? [:])] }
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "ios-test-publish"),
            credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        return (RemoteGit(connection: { conn }), conn)
    }

    func testStatusReadsTheOpenPullRequestAndTheCLIState() async throws {
        let (git, conn) = try await makeGit { event, _ in
            XCTAssertEqual(event, "gitPrStatus")
            return ["success": true, "gh": "ready", "branch": "tao/x",
                    "pr": ["number": 12, "url": "https://github.com/o/r/pull/12", "state": "OPEN", "title": "Fix"]]
        }
        defer { conn.close() }
        let status = try await git.pullRequestStatus(repoPath: "/repo")
        XCTAssertEqual(status.cli, .ready)
        XCTAssertEqual(status.branch, "tao/x")
        XCTAssertEqual(status.pullRequest?.number, 12)
        XCTAssertEqual(status.pullRequest?.isOpen, true)
        XCTAssertNil(status.problem)
    }

    func testStatusParsingCoversMissingSignedOutAndAProblem() {
        XCTAssertEqual(RemoteGit.parsePullRequestStatus(["success": true, "gh": "missing"]).cli, .missing)
        let out = RemoteGit.parsePullRequestStatus(["success": true, "gh": "loggedOut", "detail": "error connecting to api.github.com"])
        XCTAssertEqual(out.cli, .loggedOut)
        XCTAssertEqual(out.problem, "error connecting to api.github.com")
        let s = RemoteGit.parsePullRequestStatus(["success": true, "gh": "ready", "branch": "main", "pr": NSNull(),
                                                  "prError": "no known GitHub host"])
        XCTAssertNil(s.pullRequest)
        XCTAssertEqual(s.problem, "no known GitHub host")
    }

    func testCreateSendsTrimmedTitleAndReturnsTheLink() async throws {
        let (git, conn) = try await makeGit { event, dict in
            XCTAssertEqual(event, "gitCreatePr")
            XCTAssertEqual(dict["title"] as? String, "Add split view")
            XCTAssertEqual(dict["base"] as? String, "main")
            XCTAssertEqual(dict["draft"] as? Bool, true)
            return ["success": true, "existing": false, "url": "https://github.com/o/r/pull/3"]
        }
        defer { conn.close() }
        let made = try await git.createPullRequest(repoPath: "/repo", title: "  Add split view \n", base: "main", draft: true)
        XCTAssertEqual(made.url.absoluteString, "https://github.com/o/r/pull/3")
        XCTAssertFalse(made.existing)
    }

    func testCreateWithoutTitleLeavesItToTheCommits() async throws {
        let (git, conn) = try await makeGit { _, dict in
            XCTAssertNil(dict["title"], "an empty title is not sent, so the host fills from the commits")
            return ["success": true, "existing": true, "url": "https://github.com/o/r/pull/9"]
        }
        defer { conn.close() }
        let made = try await git.createPullRequest(repoPath: "/repo", title: "   ")
        XCTAssertTrue(made.existing)
    }

    func testHostReasonCodesBecomeTypedErrors() async throws {
        for (code, expected) in [("ghMissing", RemoteGit.GitError.ghMissing), ("ghLoggedOut", .ghLoggedOut),
                                 ("detached", .detached), ("noRemote", .noRemote)] {
            let (git, conn) = try await makeGit { _, _ in ["success": false, "code": code, "error": "x"] }
            do {
                _ = try await git.createPullRequest(repoPath: "/repo")
                XCTFail("\(code) should throw")
            } catch let err as RemoteGit.GitError {
                XCTAssertEqual(err, expected)
            }
            conn.close()
        }
        let (git, conn) = try await makeGit { _, _ in ["success": false, "code": "pushFailed", "error": "rejected (fetch first)"] }
        defer { conn.close() }
        do {
            _ = try await git.push(repoPath: "/repo")
            XCTFail("a refused push should throw")
        } catch let err as RemoteGit.GitError {
            XCTAssertEqual(err, .host("rejected (fetch first)"))
        }
    }

    func testANonWebLinkIsRefused() async throws {
        let (git, conn) = try await makeGit { _, _ in ["success": true, "url": "file:///etc/passwd"] }
        defer { conn.close() }
        do {
            _ = try await git.createPullRequest(repoPath: "/repo")
            XCTFail("a non-web link must not come back as a pull request")
        } catch HostError.badReply {
        } catch {
            XCTFail("expected badReply, got \(error)")
        }
        let status = RemoteGit.parsePullRequestStatus(["success": true, "gh": "ready", "branch": "b",
                                                       "pr": ["number": 1, "url": "file:///Applications/X.app", "state": "OPEN"]])
        XCTAssertNil(status.pullRequest, "the status must not hand a non-web link to the browser button either")
    }
}
