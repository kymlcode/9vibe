import XCTest
@testable import MacCore

final class ShellEnvironmentTests: XCTestCase {
    func testParsesNulSeparatedEnv() {
        let data = Data("PATH=/opt/homebrew/bin:/usr/bin\0EMPTY=\0WEIRD=a=b\0=bad\0".utf8)
        let env = ShellEnvironment.parse(data)
        XCTAssertEqual(env["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(env["EMPTY"], "")
        XCTAssertEqual(env["WEIRD"], "a=b")
        XCTAssertNil(env[""])
    }

    func testMergedPathPutsLoginFirstWithoutDuplicates() {
        let merged = ShellEnvironment.mergedPATH(current: "/usr/bin:/bin:/usr/sbin", login: "/opt/homebrew/bin:/usr/bin::/Users/me/.local/bin")
        XCTAssertEqual(merged, "/opt/homebrew/bin:/usr/bin:/Users/me/.local/bin:/bin:/usr/sbin")
        XCTAssertEqual(ShellEnvironment.mergedPATH(current: "/usr/bin", login: nil), "/usr/bin")
    }

    func testApplyImportsOnlyLookupVariables() {
        let login = ["PATH": "/opt/homebrew/bin", "LANG": "zh_CN.UTF-8", "SECRET_TOKEN": "x", "NODE_OPTIONS": "--require evil"]
        let env = ShellEnvironment.apply(login, to: ["PATH": "/usr/bin", "HOME": "/Users/me"])
        XCTAssertEqual(env["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(env["LANG"], "zh_CN.UTF-8")
        XCTAssertEqual(env["HOME"], "/Users/me")
        XCTAssertNil(env["SECRET_TOKEN"], "never import credentials from the shell")
        XCTAssertNil(env["NODE_OPTIONS"], "never import code-injection variables")
    }

    func testCaptureRunsRealShellAndCacheIsPrivate() throws {
        let captured = ShellEnvironment.capture(shell: "/bin/sh", timeout: 5)
        XCTAssertNotNil(captured?["PATH"])
        XCTAssertTrue(Set(captured?.keys.map { $0 } ?? []).isSubset(of: Set(ShellEnvironment.imported)))
        XCTAssertNil(ShellEnvironment.capture(shell: "/nonexistent/shell"))

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("env.json")
        ShellEnvironment.store(["PATH": "/x"], at: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(ShellEnvironment.cachedOrCapture(shell: "/nonexistent", cacheURL: url)?["PATH"], "/x")
    }
}
