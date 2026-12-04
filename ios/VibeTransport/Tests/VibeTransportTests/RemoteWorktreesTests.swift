import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// Working folders for tasks against a scripted host. The host's side is host/test/taskWorktree.test.mjs; the shapes were copied from it.
@MainActor
final class RemoteWorktreesTests: XCTestCase {
    func git(_ reply: @escaping (String, [String: Any]) -> [String: Any]?) async throws -> (RemoteGit, FakeWire, HostConnection) {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in reply(event, items.first as? [String: Any] ?? [:]).map { [$0] } }
        let conn = HostConnection(endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!), identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        return (RemoteGit(connection: { conn }), wire, conn)
    }

    nonisolated static let made: [String: Any] = ["success": true, "path": "/h/.tao/worktrees/shop/menu", "cwd": "/h/.tao/worktrees/shop/menu/web", "branch": "tao/menu"]
    nonisolated static let branches: [String: Any] = ["success": true, "branches": [
        ["name": "origin/main", "isRemote": true, "isCurrent": false], ["name": "main", "isRemote": false, "isCurrent": true],
        ["name": "release", "isRemote": false, "isCurrent": false],
    ] as [[String: Any]]]

    func testOfferNamesTheBranchesAndIsMissingForAnOlderHostOrAPlainFolder() async throws {
        let rows: [[String: Any]] = [["path": "/shop", "branch": "main", "isMain": true, "isTask": false], ["path": "/w/menu", "branch": "tao/menu", "isMain": false, "isTask": true]]
        let (git, _, _) = try await git { event, _ in event == "gitWorktreeList" ? ["success": true, "worktrees": rows] : Self.branches }
        let offer = try await git.taskFolderOffer(for: "/shop")
        XCTAssertEqual(offer, RemoteGit.TaskFolderOffer(current: "main", others: ["release", "origin/main"], isInTaskFolder: false))
        for (folder, inside) in [("/w/menu", true), ("/w/menu/web", true), ("/w/menu-2", false)] {
            let offer = try await git.taskFolderOffer(for: folder)
            XCTAssertEqual(offer?.isInTaskFolder, inside, folder)
        }
        let older = try await self.git { event, _ in
            event == "gitWorktreeList" ? ["success": true, "worktrees": [["path": "/shop", "branch": "main", "isMain": true] as [String: Any]]] : Self.branches
        }
        let none = try await older.0.taskFolderOffer(for: "/shop")
        XCTAssertNil(none)
        let plain = try await self.git { _, _ in ["success": false, "error": "Not a git repository"] }
        let nothing = try await plain.0.taskFolderOffer(for: "/tmp")
        XCTAssertNil(nothing)
        // Not known is not the same as not offered: the person may have chosen a separate folder.
        let (lost, wire, _) = try await self.git { _, _ in nil }
        wire.drop()
        do {
            _ = try await lost.taskFolderOffer(for: "/shop")
            XCTFail("must throw")
        } catch { XCTAssertEqual(error as? RemoteGit.GitError, .notConnected) }
    }

    func testAFolderIsMadeAndGivenToWhatStartsInIt() async throws {
        let (git, wire, _) = try await git { _, _ in Self.made }
        let cwd = try await git.withTaskFolder(of: "/shop/web", name: "Menu", base: "release") { $0.cwd }
        XCTAssertEqual(cwd, "/h/.tao/worktrees/shop/menu/web")
        XCTAssertEqual(wire.emitted("gitTaskWorktreeAdd").first?.first as? NSDictionary, ["repoPath": "/shop/web", "name": "Menu", "base": "release"] as NSDictionary)
        XCTAssertEqual(wire.emitted("gitWorktreeRemove").count, 0)
        _ = try await git.withTaskFolder(of: "/shop", name: "Menu", base: nil) { $0.branch }
        XCTAssertEqual(wire.emitted("gitTaskWorktreeAdd").last?.first as? NSDictionary, ["repoPath": "/shop", "name": "Menu"] as NSDictionary)
    }

    func testAFolderNothingCouldStartInGoesAwayAgainAndTheReasonIsKept() async throws {
        struct NoSession: Error {}
        let (git, wire, _) = try await git { _, _ in Self.made }
        do {
            try await git.withTaskFolder(of: "/shop", name: "Menu", base: nil) { _ in throw NoSession() }
            XCTFail("must throw")
        } catch { XCTAssertTrue(error is NoSession) }
        XCTAssertEqual(wire.emitted("gitWorktreeRemove").first?.first as? NSDictionary,
                       ["repoPath": "/shop", "worktreePath": "/h/.tao/worktrees/shop/menu", "confirmed": true, "force": false, "deleteBranch": "tao/menu"] as NSDictionary)
    }

    func testAFolderMadeForASheetThatWasClosedGoesAwayAgain() async throws {
        let (git, wire, _) = try await git { _, _ in Self.made }
        let task = Task {
            try await git.withTaskFolder(of: "/shop", name: "Menu", base: nil) { _ in XCTFail("nobody waits for it") }
        }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(wire.emitted("gitWorktreeRemove").count, 1)
    }

    func testTheHostsReasonReachesThePerson() async throws {
        let (git, _, _) = try await git { _, _ in ["success": false, "code": "no-commit", "error": "The repository has no commit yet"] }
        do {
            _ = try await git.addTaskWorktree(repoPath: "/shop", name: "x")
            XCTFail("must throw")
        } catch { XCTAssertEqual(error as? RemoteGit.GitError, .host("The repository has no commit yet")) }
    }

    func testLossesAndRemoval() async throws {
        let (git, wire, _) = try await git { _, payload in
            payload["probe"] as? Bool == true
                ? ["success": true, "probe": true, "branchMerged": NSNull(), "changedCount": 3, "ownCommits": 1, "sessions": [["id": "s1", "name": "Claude", "chat": false] as [String: Any]]]
                : ["success": true, "branchKept": true]
        }
        let losses = try await git.losses(removing: "/w/menu", of: "/shop")
        XCTAssertEqual(losses, RemoteGit.WorktreeLosses(changedFiles: 3, ownCommits: 1, sessions: [.init(id: "s1", name: "Claude")]))
        let kept = try await git.removeWorktree("/w/menu", of: "/shop", branch: "tao/menu", agreedTo: losses)
        XCTAssertTrue(kept)
        XCTAssertEqual(wire.emitted("gitWorktreeRemove").last?.first as? NSDictionary,
                       ["repoPath": "/shop", "worktreePath": "/w/menu", "confirmed": true, "force": true, "seenChanges": 3, "deleteBranch": "tao/menu"] as NSDictionary)
        // The person's own branch, checked out in the folder, is not deleted with it.
        try await git.removeWorktree("/w/menu", of: "/shop", branch: "my-feature", agreedTo: .init(changedFiles: 0, ownCommits: 0, sessions: []))
        XCTAssertEqual(wire.emitted("gitWorktreeRemove").last?.first as? NSDictionary,
                       ["repoPath": "/shop", "worktreePath": "/w/menu", "confirmed": true, "force": false] as NSDictionary)
        let (grown, _, _) = try await self.git { _, _ in ["success": false, "changedCount": 9, "error": "'/w/menu' contains modified or untracked files, use --force to delete it"] }
        do {
            try await grown.removeWorktree("/w/menu", of: "/shop", branch: nil, agreedTo: losses)
            XCTFail("must throw")
        } catch { XCTAssertEqual(error as? RemoteGit.GitError, .folderHasChanges) }
        let (unknown, _, _) = try await self.git { _, _ in ["success": true, "changedCount": NSNull(), "ownCommits": NSNull(), "sessions": [] as [Any]] }
        let nothing = try await unknown.losses(removing: "/w/gone", of: "/shop")
        XCTAssertEqual(nothing, RemoteGit.WorktreeLosses(changedFiles: nil, ownCommits: nil, sessions: []))
    }

    func testTheQuestionBeforeDeletingNamesOnlyWhatIsThere() {
        let clean = RemoteGit.WorktreeLosses(changedFiles: 0, ownCommits: 0, sessions: [.init(id: "s1", name: "Claude")])
        XCTAssertEqual(clean.text(branch: "tao/menu", besides: "s1"), "All changes in the folder are committed. Files git ignores, like .env, are deleted too.", "the session being closed is no news")
        let full = RemoteGit.WorktreeLosses(changedFiles: 3, ownCommits: 2, sessions: [.init(id: "s1", name: "Claude"), .init(id: "s2", name: "Tests")])
        let lines = full.text(branch: "tao/menu", besides: "s1").components(separatedBy: "\n\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("lost: 3.") && lines[1].contains("tao/menu: 2") && lines[2].hasSuffix(": Tests"), "\(lines)")
        XCTAssertTrue(RemoteGit.WorktreeLosses(changedFiles: 0, ownCommits: 2, sessions: []).text(branch: nil).contains("on no branch: 2"))
        XCTAssertFalse(RemoteGit.WorktreeLosses(changedFiles: nil, ownCommits: nil, sessions: []).text(branch: nil).contains("committed"))
    }

    func testListHidesABareRepository() async throws {
        let rows: [[String: Any]] = [["path": "/shop.git", "bare": true, "isMain": true], ["path": "/w/menu", "branch": "tao/menu", "isTask": true, "isMain": false],
                                     ["path": "/w/mine", "branch": NSNull(), "isTask": false, "isMain": false]]
        let (git, _, _) = try await git { _, _ in ["success": true, "worktrees": rows] }
        let list = try await git.worktrees(repoPath: "/w/menu")
        XCTAssertEqual(list, [.init(path: "/w/menu", branch: "tao/menu", isMain: false, isTask: true), .init(path: "/w/mine", branch: nil, isMain: false, isTask: false)])
    }

    func testTheSessionListCarriesBranchAndFolder() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { _, _ in [[
            ["id": "a", "name": "Task", "cwd": "/w/menu", "git": ["branch": "tao/menu", "worktree": ["path": "/w/menu", "main": "/shop", "isTask": true] as [String: Any]] as [String: Any]],
            ["id": "b", "name": "Main", "cwd": "/shop", "git": ["branch": "main", "worktree": NSNull()] as [String: Any]],
            ["id": "c", "name": "Detached", "git": ["branch": NSNull(), "worktree": NSNull()] as [String: Any]],
            ["id": "d", "name": "Plain", "git": NSNull()], ["id": "e", "name": "Older host"],
        ] as [[String: Any]]] }
        let conn = HostConnection(endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!), identity: DeviceIdentity(deviceId: "d"),
                                  credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"), wire: wire)
        try await conn.open(timeout: 2)
        let list = try await TerminalSession.list(on: conn)
        XCTAssertEqual(list.map(\.git), [.init(branch: "tao/menu", worktree: .init(path: "/w/menu", main: "/shop", isTask: true)), .init(branch: "main"), .init(), nil, nil])
    }
}
