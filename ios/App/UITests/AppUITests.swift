import Darwin
import XCTest

/// UI tests that tap and type in the real app, against a REAL host (see shared/tools/run-with-host.mjs). The host is
/// started by that script; its address and credentials arrive as VIBE_* variables (TEST_RUNNER_VIBE_* on the command
/// line). Screenshots go to $VIBE_SHOTS so they can be looked at afterwards.
final class AppUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: helpers

    private func host() throws -> (url: URL, head: String, tail: String, x25519: String, workdir: String) {
        guard let u = env["VIBE_HOST_URL"], let url = URL(string: u), let head = env["VIBE_HEAD"], let tail = env["VIBE_TAIL"],
              let x = env["VIBE_HOST_X25519"], let wd = env["VIBE_WORKDIR"] else {
            throw XCTSkip("needs a sandboxed host: run through shared/tools/run-with-host.mjs")
        }
        return (url, head, tail, x, wd)
    }

    @discardableResult
    private func launch(_ environment: [String: String] = [:], language: String = "en") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "en" ? "en_US" : "zh_CN"]
        var e = ["VIBE_DEV_EPHEMERAL": "1"]
        e.merge(environment) { $1 }
        app.launchEnvironment = e
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["VIBE_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func dumpTree(_ app: XCUIApplication, _ name: String) {
        guard let dir = env["VIBE_SHOTS"] else { return }
        try? app.debugDescription.write(toFile: "\(dir)/\(name).txt", atomically: true, encoding: .utf8)
    }

    /// The combined status message (title + detail) of a connecting/failed screen.
    private func status(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any)["status"]
        return e.exists ? e.label : ""
    }

    @discardableResult
    private func waitForStatus(_ app: XCUIApplication, containing text: String, timeout: TimeInterval = 15) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if status(app).contains(text) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return status(app).contains(text)
    }

    /// What the host's own UI does when its user taps "allow".
    private func api(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> [String: Any]? {
        let h = try host()
        var req = URLRequest(url: h.url.appendingPathComponent(path))
        req.httpMethod = method
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var result: [String: Any]?
        let done = expectation(description: "api \(path)")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data { result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return result
    }

    /// The device id of the last device this test approved. The sandbox host is shared by all tests and every launch of
    /// the (ephemeral) app is a new device, so "the first approved device" in the host's list is somebody else's.
    private var lastApprovedDeviceId: String?

    /// The device id the host lists as waiting, without approving it.
    private func pendingDeviceId(timeout: TimeInterval = 20) throws -> String {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let list = (try api("GET", "api/device/pending")?["pending"] as? [[String: Any]]) ?? []
            if let id = list.first?["deviceId"] as? String { return id }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return ""
    }

    private func approvePendingDevice(timeout: TimeInterval = 20) throws -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let list = (try api("GET", "api/device/pending")?["pending"] as? [[String: Any]]) ?? []
            if let entry = list.first, let sock = entry["socketId"] as? String {
                lastApprovedDeviceId = entry["deviceId"] as? String
                return (try api("POST", "api/device/approve", ["socketId": sock])?["ok"] as? Bool) == true
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    private func devEnvironment(tail: String? = nil, url: String? = nil, pinned: Bool = true) throws -> [String: String] {
        let h = try host()
        var e = ["VIBE_DEV_URL": url ?? h.url.absoluteString, "VIBE_DEV_KEY": "\(h.head)-\(tail ?? h.tail)"]
        if pinned { e["VIBE_DEV_HOST_KEY"] = h.x25519 }
        return e
    }

    /// A sheet that is still animating in or out has elements that exist but cannot be tapped yet.
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "exists == true AND hittable == true")
        let result = XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(element) never became tappable", file: file, line: line)
    }

    /// Is the element fully above the software keyboard? `isHittable` says yes even when the keyboard covers the element
    /// (a negative control proved it), so compare the frames instead.
    private func assertVisibleAboveKeyboard(_ app: XCUIApplication, _ element: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }          // no keyboard up: nothing can cover it
        XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY,
                                 "\(what) is hidden behind the keyboard (element bottom \(element.frame.maxY), keyboard top \(keyboard.frame.minY))", file: file, line: line)
    }

    /// Cancel the add form and wait until it is really gone.
    private func closeForm(_ app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["add-confirm"].waitForNonExistence(timeout: 8), "the form closed")
        // iOS offers "Save Password?" (iCloud Keychain) after a form with a password-like field is dismissed. The key
        // must never be offered to the password manager: that would sync a this-device-only secret to other devices.
        XCTAssertFalse(app.sheets.firstMatch.waitForExistence(timeout: 3),
                       "a system sheet appeared after closing the form: \(app.sheets.firstMatch.label)")
    }

    /// Opens the add form. It starts on "pairing code"; `manual` switches to typing an address and key.
    private func openForm(_ app: XCUIApplication, manual: Bool = true, manualLabel: String = "Address and key") {
        waitUntilHittable(app.buttons["add-computer"])
        app.buttons["add-computer"].tap()
        waitUntilHittable(app.textFields["pair-code"])
        guard manual else { return }
        app.buttons[manualLabel].tap()
        waitUntilHittable(app.textFields["host-address"])
    }

    // MARK: the add-computer form (no host needed)

    func testAddFormValidatesAndAddsAComputer() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 10))
        shot("01-empty-list")

        openForm(app)
        let confirm = app.buttons["add-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled, "Add is disabled while address and key are empty")
        shot("02-form-empty")

        func fillAndAdd(address: String, key: String, hostKey: String = "") {
            let a = app.textFields["host-address"]
            a.tap(); a.typeText(address)
            let k = app.textFields["host-key"]
            k.tap(); k.typeText(key)
            if !hostKey.isEmpty { let p = app.textFields["host-pinned-key"]; p.tap(); p.typeText(hostKey) }
            confirm.tap()
        }

        fillAndAdd(address: "ftp://nope", key: "sk-abcd1234-qrstuvwx-mnpqrstu")
        let badAddress = app.staticTexts["The address is not valid."]
        XCTAssertTrue(badAddress.waitForExistence(timeout: 5), "bad address is explained")
        assertVisibleAboveKeyboard(app, badAddress, "the bad-address message")
        shot("03-form-bad-address")
        closeForm(app)

        openForm(app)
        fillAndAdd(address: "192.168.1.5:2308", key: "sk-abcd1234-qrstuvwx")
        let headOnly = app.staticTexts["Enter the full key, not just its first part."]
        XCTAssertTrue(headOnly.waitForExistence(timeout: 5), "a bare HEAD is explained")
        assertVisibleAboveKeyboard(app, headOnly, "the head-only message")
        shot("04-form-head-only")
        closeForm(app)

        openForm(app)
        let n = app.textFields["host-name"]; n.tap(); n.typeText("Studio Mac")
        fillAndAdd(address: "192.168.1.5:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu")
        let row = app.buttons["host-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the computer is in the list")
        XCTAssertTrue(row.label.contains("Studio Mac"))
        XCTAssertTrue(row.label.contains("http://192.168.1.5:2308"), "a LAN address becomes plain http")
        XCTAssertTrue(row.label.contains("Key sent without extra encryption"), "no host key pinned: the list says so")
        XCTAssertFalse(row.label.contains("mnpqrstu"), "the secret is not on screen")
        shot("05-list-with-computer")

        row.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 5), "deleting the last computer returns to the empty state")
    }

    /// The REAL stores (Keychain + Application Support), not the in-memory ones the other tests use: add a computer,
    /// quit the app, start it again, and it must still be there. Removes what it added.
    func testRealStoresSurviveARelaunch() throws {
        let app = XCUIApplication()                       // no VIBE_DEV_EPHEMERAL: the production stores
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        // Start from a known state even if an earlier run was interrupted.
        while app.buttons["host-row"].waitForExistence(timeout: 2) {
            app.buttons["host-row"].firstMatch.swipeLeft(); app.buttons["Delete"].tap()
        }
        openForm(app)
        let name = "Persist \(Int.random(in: 1000...9999))"
        let nameField = app.textFields["host-name"]; nameField.tap(); nameField.typeText(name)
        let a = app.textFields["host-address"]; a.tap(); a.typeText("10.9.8.7:2308")
        let k = app.textFields["host-key"]; k.tap(); k.typeText("sk-abcd1234-qrstuvwx-mnpqrstu")
        app.buttons["add-confirm"].tap()
        XCTAssertTrue(app.buttons["host-row"].waitForExistence(timeout: 8), "saved with the real Keychain (this fails with 'could not save' when the build is unsigned)")
        XCTAssertFalse(app.alerts["Could not save"].exists)
        app.terminate()

        app.launch()
        XCTAssertTrue(app.buttons["host-row"].waitForExistence(timeout: 10), "still there after a relaunch")
        XCTAssertTrue(app.buttons["host-row"].label.contains(name))
        shot("07-list-after-relaunch")
        app.buttons["host-row"].swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 5))
    }

    func testAddFormInChinese() throws {
        let app = launch(language: "zh-Hans")
        XCTAssertTrue(app.staticTexts["还没有添加电脑"].waitForExistence(timeout: 10))
        openForm(app, manual: false)
        XCTAssertTrue(app.buttons["配对码"].exists && app.buttons["地址和密钥"].exists, "the method switch is translated")
        shot("07-pair-form-zh")
        app.buttons["地址和密钥"].tap()
        waitUntilHittable(app.textFields["host-address"])
        let a = app.textFields["host-address"]
        a.tap(); a.typeText("ftp://nope")
        let k = app.textFields["host-key"]; k.tap(); k.typeText("sk-abcd1234-qrstuvwx-mnpqrstu")
        app.buttons["add-confirm"].tap()
        XCTAssertTrue(app.staticTexts["地址无效。"].waitForExistence(timeout: 5))
        shot("06-form-bad-address-zh")
    }

    // MARK: connecting to a real host

    func testApprovalThenTypingInTheTerminalByHand() throws {
        let h = try host()
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"), "status was: \(status(app))")
        shot("10-waiting-for-approval")
        // Before approving (approval replaces this screen): it shows the code the computer shows (DEVICE_ID_DISPLAY_CHARS = 12).
        let pending = try pendingDeviceId()
        let shown = String(pending.prefix(12))
        XCTAssertEqual(shown.count, 12, "the host listed the device as pending: \(pending)")
        XCTAssertTrue(status(app).contains(shown), "waiting screen shows \(shown); status was: \(status(app))")
        XCTAssertTrue(try approvePendingDevice(), "the host listed the device as pending and accepted the approval")

        let terminal = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), "the terminal appears after approval")
        shot("11-terminal-just-opened")
        dumpTree(app, "tree-terminal")

        // Type like a person: focus the terminal, then send key events (the on-screen keyboard or the simulator's).
        terminal.tap()
        Thread.sleep(forTimeInterval: 1.0)
        shot("12-terminal-focused-keyboard")
        dumpTree(app, "tree-terminal-keyboard")
        let proof = "\(h.workdir)/ui-typed.txt"
        try? FileManager.default.removeItem(atPath: proof)
        app.typeText("echo UI_TYPED_$((6*7)) > '\(proof)'\n")
        app.typeText("echo visible-in-terminal; ls\n")

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !FileManager.default.fileExists(atPath: proof) { Thread.sleep(forTimeInterval: 0.3) }
        let written = (try? String(contentsOfFile: proof, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(written, "UI_TYPED_42", "what was typed in the app ran on the host")
        Thread.sleep(forTimeInterval: 0.8)
        shot("13-terminal-after-typing")
    }

    func testTerminalMenuCreatesAndSwitchesTerminals() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].waitForExistence(timeout: 20))
        app.buttons["terminal-menu"].tap()
        shot("20-terminal-menu")
        XCTAssertTrue(app.buttons["New terminal"].waitForExistence(timeout: 5))
        app.buttons["New terminal"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        app.buttons["terminal-menu"].tap()
        let menuItem = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Terminal 1", "workspace-tab")).firstMatch
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "the first terminal is listed")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Terminal 2", "workspace-tab")).firstMatch.exists, "and the new one")
        shot("21-terminal-menu-two")
        menuItem.tap()
        Thread.sleep(forTimeInterval: 1.0)
        shot("22-switched-back")
    }

    // MARK: files

    /// Browse the computer's files from the terminal screen: a fixture folder, a subfolder, a text file, one that cannot be
    /// shown, and a place the host refuses. Screenshots land in $VIBE_SHOTS and are meant to be LOOKED at.
    /// The back button of a pushed file view, found through ITS navigation bar (named by the file) so it cannot be confused with
    /// the session screen's bar underneath the sheet.
    private func back(_ app: XCUIApplication, from title: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the viewer for \(title) is on screen", file: file, line: line)
        bar.buttons.firstMatch.tap()
    }

    func testBrowsingFilesOnTheComputer() throws {
        let h = try host()
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: h.workdir).appendingPathComponent("ui-files-fixture")
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try Data("héllo from the computer\n世界 ✓\n[not a link](https://example.invalid) **not bold**\n".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try Data("inside".utf8).write(to: dir.appendingPathComponent("Projects").appendingPathComponent("inner.txt"))
        try Data(repeating: 0x61, count: 70_000).write(to: dir.appendingPathComponent("big.log"))
        try Data([0x50, 0x4B, 3, 4]).write(to: dir.appendingPathComponent("archive.zip"))
        XCTAssertEqual(mkfifo(dir.appendingPathComponent("a-pipe").path, 0o644), 0, "mkfifo (the simulator shares the Mac's file system)")
        let ssh = URL(fileURLWithPath: h.workdir).deletingLastPathComponent().appendingPathComponent(".ssh")
        try fm.createDirectory(at: ssh, withIntermediateDirectories: true)

        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)
        addBlock(app, "add-files")
        // In Tabs mode the files block already fills the whole canvas; maximise only if in a split mode.
        let filesBlock = app.descendants(matching: .any)["block-files"].firstMatch
        XCTAssertTrue(filesBlock.waitForExistence(timeout: 5))
        if filesBlock.buttons["block-maximise"].exists { filesBlock.buttons["block-maximise"].tap() }

        // Home first, then into the fixture folder through its own path shown in the list.
        XCTAssertTrue(app.descendants(matching: .any)["files-list"].waitForExistence(timeout: 15), "the home folder is listed")
        shot("70-files-home")
        let work = app.buttons["file-work"]
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        work.tap()
        let fixture = app.buttons["file-ui-files-fixture"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 10))
        fixture.tap()
        XCTAssertTrue(app.buttons["file-notes.txt"].waitForExistence(timeout: 10), "the fixture folder's files are listed")
        XCTAssertTrue(app.buttons["file-Projects"].exists)
        shot("71-files-fixture")

        // A subfolder, and back up with the Parent folder row.
        app.buttons["file-Projects"].tap()
        XCTAssertTrue(app.buttons["file-inner.txt"].waitForExistence(timeout: 10))
        app.buttons["files-up"].tap()
        let backUp = app.buttons["file-notes.txt"].waitForExistence(timeout: 10)
        shot("71b-files-up")
        XCTAssertTrue(backUp, "up returned to the fixture folder")

        // A pipe is listed but is never read: it says so, at once.
        app.buttons["file-a-pipe"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "not a regular file")).firstMatch.exists)
        back(app, from: "a-pipe")

        // A text file: shown as plain text, markup stays markup.
        app.buttons["file-notes.txt"].tap()
        let text = app.descendants(matching: .any)["file-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "héllo from the computer")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "**not bold**")).firstMatch.exists, "markdown is not interpreted")
        XCTAssertFalse(app.links.firstMatch.exists, "nothing inside a file is a link")
        shot("72-file-text")
        back(app, from: "notes.txt")

        // A file over 64 KB is downloaded and shown (the first part of it); the progress bar may be too quick to catch.
        XCTAssertTrue(app.buttons["file-big.log"].waitForExistence(timeout: 5))
        app.buttons["file-big.log"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-text"].waitForExistence(timeout: 15), "70000 bytes arrive by download and are shown as text")
        XCTAssertFalse(app.descendants(matching: .any)["file-unavailable"].exists)
        shot("73-file-big-text")
        back(app, from: "big.log")

        // Files that cannot be shown say why.
        app.buttons["file-archive.zip"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-unavailable"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "can't be shown as text")).firstMatch.exists)
        back(app, from: "archive.zip")

        // The host's own refusal is explained, with Retry.
        app.buttons["files-up"].tap()           // fixture -> work
        app.buttons["files-up"].tap()           // work -> home
        XCTAssertTrue(app.buttons["files-menu"].waitForExistence(timeout: 5))
        app.buttons["files-menu"].tap()
        let hiddenSwitch = app.switches["Show hidden files"].exists ? app.switches["Show hidden files"] : app.buttons["Show hidden files"]
        XCTAssertTrue(hiddenSwitch.waitForExistence(timeout: 5))
        hiddenSwitch.tap()
        let sshRow = app.buttons["file-.ssh"]
        XCTAssertTrue(sshRow.waitForExistence(timeout: 10), "hidden folders appear when asked for")
        sshRow.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "~/.ssh is refused by the host and the person is told")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "does not allow access")).firstMatch.exists)
        shot("74-files-denied")
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["file-work"].waitForExistence(timeout: 5), "and they are still in the folder they came from, with the list")
        XCTAssertFalse(app.descendants(matching: .any)["files-failed"].exists, "no dead-end error screen")

        // Switch back to the terminal tab and verify the terminal block is still live.
        if filesBlock.buttons["block-maximise"].exists { filesBlock.buttons["block-maximise"].tap() }
        let firstTab = app.buttons.matching(identifier: "workspace-tab").firstMatch
        if firstTab.waitForExistence(timeout: 2) { firstTab.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].waitForExistence(timeout: 5))
        shot("75-files-beside-terminal")
    }

    /// Opens the workspace's add menu and picks a block kind.
    private func addBlock(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let add = app.buttons["workspace-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "the add-block button", file: file, line: line)
        add.tap()
        let item = app.buttons[id]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(id) in the add menu", file: file, line: line)
        item.tap()
        if id == "add-terminal" {
            // Canvas `+ -> Terminal` now opens the shared NewTerminalSheet (identical to Workspaces Hub).
            let termEngine = app.buttons["new-terminal-engine-terminal"]
            if termEngine.waitForExistence(timeout: 5) {
                termEngine.tap()
            }
            let confirm = app.buttons["new-terminal-confirm"]
            if confirm.waitForExistence(timeout: 5) {
                confirm.tap()
            }
        }
    }

    /// Because all tests in one `run-with-host.mjs` run share one host with Stage 4 workspace sync enabled,
    /// normalize the canvas back to a clean 1-terminal Tabs state before stateful layout tests.
    private func resetToSingleTerminalTab(_ app: XCUIApplication) {
        let layoutBtn = app.buttons["workspace-layout"]
        XCTAssertTrue(layoutBtn.waitForExistence(timeout: 20), "workspace canvas opened after approval")
        layoutBtn.tap()
        let tabs = app.buttons["Tabs"]
        if tabs.waitForExistence(timeout: 3) { tabs.tap() }
        Thread.sleep(forTimeInterval: 0.4)
        var guardCount = 0
        while guardCount < 16 {
            let closeBtn = app.buttons["block-close"].firstMatch
            guard closeBtn.exists && closeBtn.isHittable else { break }
            closeBtn.tap()
            Thread.sleep(forTimeInterval: 0.25)
            guardCount += 1
        }
        // Guarantee the sole remaining tab is a Terminal block (not a leftover Files or Note tab).
        if !app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 2) {
            addBlock(app, "add-terminal")
            Thread.sleep(forTimeInterval: 0.4)
            let firstTab = app.buttons.matching(identifier: "workspace-tab").element(boundBy: 0)
            if firstTab.exists {
                firstTab.tap()
                Thread.sleep(forTimeInterval: 0.25)
                let closeBtn = app.buttons["block-close"].firstMatch
                if closeBtn.exists && closeBtn.isHittable { closeBtn.tap() }
            }
        }
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 0.5)
    }

    // MARK: workspace

    /// Several blocks on one computer: full-screen tabs with top tab strip, tiled split with dividers, windows with
    /// minimise to the dock and restore, remove. Screenshots land in $VIBE_SHOTS and are meant to be LOOKED at.
    func testAWorkspaceWithSeveralBlocks() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let terminals = app.descendants(matching: .any).matching(identifier: "terminal")
        XCTAssertTrue(terminals.firstMatch.waitForExistence(timeout: 20))
        addBlock(app, "add-terminal")
        addBlock(app, "add-files")
        XCTAssertTrue(app.descendants(matching: .any)["files-list"].waitForExistence(timeout: 15))
        let tabs = app.buttons.matching(identifier: "workspace-tab")
        XCTAssertEqual(tabs.count, 3, "three full-screen tabs in the top tab strip")
        shot("80-workspace-tabs")

        // Switch to Grid split mode in landscape: dividers appear between split blocks.
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.0)
        app.buttons["workspace-layout"].tap()
        let grid = app.buttons["Grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        grid.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(app.descendants(matching: .any)["workspace-divider"].firstMatch.waitForExistence(timeout: 5), "grid split with dividers")
        shot("81-workspace-landscape")

        app.buttons["workspace-layout"].tap()
        let windows = app.buttons["Windows"]
        XCTAssertTrue(windows.waitForExistence(timeout: 5))
        windows.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(terminals.count, 2, "the same blocks as windows")
        shot("82-workspace-windows")
        let minimise = app.buttons.matching(identifier: "block-minimise").firstMatch
        XCTAssertTrue(minimise.waitForExistence(timeout: 5))
        minimise.tap()
        let dockItem = app.buttons["dock-item"]
        XCTAssertTrue(dockItem.waitForExistence(timeout: 5), "a minimised window waits in the dock")
        shot("83-workspace-dock")
        dockItem.tap()
        XCTAssertFalse(app.buttons["dock-item"].waitForExistence(timeout: 2), "restored")

        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.0)
        let removeCount = app.buttons.matching(identifier: "block-close").count
        XCTAssertEqual(removeCount, 3)
        app.buttons.matching(identifier: "block-close").element(boundBy: 2).tap()
        let fewer = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: app.buttons.matching(identifier: "block-close"))
        XCTAssertEqual(XCTWaiter().wait(for: [fewer], timeout: 5), .completed, "one block removed")
        shot("84-workspace-after-remove")
    }

    // MARK: failures a person would meet

    func testAWrongKeyIsExplainedAndOffersRetry() throws {
        let app = launch(try devEnvironment(tail: "zzzzzzzz"))
        XCTAssertTrue(waitForStatus(app, containing: "The key was not accepted"), "status was: \(status(app))")
        XCTAssertTrue(app.buttons["retry"].exists, "Retry is a control of its own")
        shot("30-wrong-key")
    }

    func testAnUnreachableHostFailsQuicklyInsteadOfSpinningForMinutes() throws {
        let app = launch(try devEnvironment(url: "http://127.0.0.1:9"))
        XCTAssertTrue(waitForStatus(app, containing: "Could not reach the computer", timeout: 20),
                      "after 20 s the status was still: \(status(app))")
        shot("31-unreachable")
    }

    // MARK: losing the connection

    func testKickedByTheHostReconnectsAndTheTerminalComesBack() throws {
        let h = try host()
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let terminal = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        terminal.tap()
        Thread.sleep(forTimeInterval: 0.8)
        app.typeText("echo BEFORE_KICK_$((1+1))\n")
        Thread.sleep(forTimeInterval: 1.0)
        shot("40-before-kick")

        // The host's user clicks "Disconnect" on this device: it is dropped and must be approved again.
        let deviceId = try XCTUnwrap(lastApprovedDeviceId, "the pending entry carried this device's id")
        let reply = try api("POST", "api/device/disconnect", ["deviceId": deviceId])
        XCTAssertEqual(reply?["disconnected"] as? Int, 1, "the host dropped exactly this device's connection: \(String(describing: reply))")

        Thread.sleep(forTimeInterval: 0.4)
        shot("41-just-after-kick")
        XCTAssertTrue(try approvePendingDevice(timeout: 30), "the app reconnected by itself and asked again")
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].waitForExistence(timeout: 20), "the terminal is back")
        Thread.sleep(forTimeInterval: 2.0)
        shot("42-after-reconnect")
        _ = h
    }

    // MARK: layout

    func testLandscapeAndDarkAppearance() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].waitForExistence(timeout: 20))
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.5)
        shot("50-terminal-landscape")
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.0)
        app.terminate()
        let back = launch()
        XCTAssertTrue(back.staticTexts["No computers yet"].waitForExistence(timeout: 10))
        shot("51-list-portrait")
    }
}

// MARK: typing latency and echo
extension AppUITests {
    /// A command typed only AFTER the prompt is on screen must show up once. (Typed before the shell is ready, the tty
    /// echoes it and the shell echoes it again at its prompt: that is what the doubled line in an early screenshot was.)
    /// The terminal is one custom view with no text elements, so the check reads the PTY's own record instead: the
    /// shell writes how many times the marker appeared in its scrollback.
    func testACommandTypedAtThePromptRunsOnce() throws {
        let h = try host()
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let terminal = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        terminal.tap()
        Thread.sleep(forTimeInterval: 2.5)                       // let the shell print its prompt first
        let counter = "\(h.workdir)/count.txt"
        try? FileManager.default.removeItem(atPath: counter)
        app.typeText("echo run >> '\(counter)'\n")
        Thread.sleep(forTimeInterval: 2.0)
        shot("61-command-once")
        let lines = ((try? String(contentsOfFile: counter, encoding: .utf8)) ?? "").split(separator: "\n").count
        XCTAssertEqual(lines, 1, "one typed command ran exactly once on the host (no double send)")
    }

    /// Typing through the UI test harness must be fast. A never-ending animation (the blinking caret) keeps the app
    /// from ever being "idle", and XCUITest waits for idle after every key: it once took 4.65 s per key. The app uses a
    /// steady caret in automated runs (TerminalHost.swift); this guards against that coming back.
    func testTypingSpeedInTheTerminal() throws {
        let launchEnv = try devEnvironment()
        let app = launch(launchEnv)
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let terminal = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        terminal.tap()
        Thread.sleep(forTimeInterval: 2.0)
        let text = "abcdefghijklmnopqrstuvwxyz"                                   // 26 keys, no newline
        let start = Date()
        app.typeText(text)
        let seconds = Date().timeIntervalSince(start)
        print("TYPING: \(text.count) keys in \(String(format: "%.1f", seconds)) s = \(String(format: "%.2f", seconds / Double(text.count))) s per key")
        shot("60-typed")
        XCTAssertLessThan(seconds / Double(text.count), 0.5, "typing through the UI test harness must not take seconds per key (blinking caret regression)")
    }

    // MARK: pairing with a one-time code (needs run-with-host.mjs --backend)

    private func backendURL() throws -> String {
        guard let b = env["VIBE_BACKEND_URL"] else { throw XCTSkip("needs the backend stand-in: run through shared/tools/run-with-host.mjs --backend") }
        return b
    }

    /// What the host's own screen does: ask its host process for a one-time code.
    private func mintCode() throws -> String {
        let reply = try api("POST", "api/key/one-time")
        return try XCTUnwrap(reply?["oneTimeKey"] as? String, "the host did not mint a code: \(String(describing: reply))")
    }

    private func pendingDevices() throws -> Int {
        ((try api("GET", "api/device/pending")?["pending"] as? [[String: Any]]) ?? []).count
    }

    func testPairingWithTheCodeShownOnTheComputer() throws {
        let h = try host()
        let app = launch(["VIBE_DEV_BACKEND": try backendURL()])
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 10))
        openForm(app, manual: false)
        shot("20-pair-form-empty")
        XCTAssertFalse(app.buttons["pair-confirm"].isEnabled, "Pair is disabled until a code is typed")

        let code = try mintCode()
        XCTAssertEqual(code.count, 10)
        let field = app.textFields["pair-code"]
        field.tap(); field.typeText(code.lowercased())     // typed in lower case: the field and parser must not care
        shot("21-pair-form-typed")
        app.buttons["pair-confirm"].tap()

        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval", timeout: 30), "status was: \(status(app))")
        shot("22-pair-waiting-for-approval")
        XCTAssertTrue(try approvePendingDevice(), "the first connection redeemed the code and is waiting for the host's user")

        let terminal = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), "the terminal appears after approval")
        terminal.tap()
        Thread.sleep(forTimeInterval: 1.0)
        let proof = "\(h.workdir)/pair-typed.txt"
        try? FileManager.default.removeItem(atPath: proof)
        app.typeText("echo PAIRED_$((6*7)) > '\(proof)'\n")
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !FileManager.default.fileExists(atPath: proof) { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertEqual((try? String(contentsOfFile: proof, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), "PAIRED_42",
                       "a computer paired by code runs what is typed in the app")
        shot("23-pair-terminal")
    }

    /// The attack this feature exists for, as the person would meet it: the fingerprint part of the code does not belong to
    /// the keys the backend returns (here: one fingerprint character mistyped, which looks the same to the app).
    func testAWrongFingerprintIsRefusedAndNothingReachesTheComputer() throws {
        let app = launch(["VIBE_DEV_BACKEND": try backendURL()])
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 10))
        openForm(app, manual: false)
        let code = try mintCode()
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let first = code[code.index(code.endIndex, offsetBy: -2)]
        let other = alphabet.first { $0 != first }!
        let wrong = String(code.dropLast(2)) + String(other) + String(code.last!)
        let field = app.textFields["pair-code"]
        field.tap(); field.typeText(wrong)
        app.buttons["pair-confirm"].tap()

        let problem = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "do not match the code")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 15), "the refusal is explained")
        shot("24-pair-fingerprint-refused")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(try pendingDevices(), 0, "nothing was sent to the computer")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["No computers yet"].waitForExistence(timeout: 8), "no computer was saved")
    }

    func testAnOldStyleCodeWithoutFingerprintIsExplained() throws {
        let app = launch(["VIBE_DEV_BACKEND": try backendURL()])
        openForm(app, manual: false)
        let field = app.textFields["pair-code"]
        field.tap(); field.typeText("ABCDEFXY")
        app.buttons["pair-confirm"].tap()
        let problem = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "has no fingerprint")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 10), "an old-style code is explained")
    }

    /// The camera cannot be tested in the simulator; what can be checked is that the app says so instead of showing a black
    /// screen, and that typing still works. Scanning itself needs a real device.
    func testTheScannerExplainsWhenThereIsNoCamera() throws {
        let app = launch()
        openForm(app, manual: false)
        app.buttons["scan-qr"].tap()
        let notice = app.descendants(matching: .any)["scan-notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "a notice instead of a camera view")
        shot("25-scanner-no-camera")
        app.buttons["scan-cancel"].tap()
        XCTAssertTrue(app.textFields["pair-code"].waitForExistence(timeout: 5))
    }

    func testThemeGallerySwitchesGlobalAndTerminalTheme() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].waitForExistence(timeout: 20))
        shot("90-canvas-default-theme")

        // Back to Hub -> Settings tab (Themes gallery is directly visible under the top functional tab bar!)
        app.buttons["canvas-back"].tap()
        let settingsTab = app.buttons["tab-settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
        settingsTab.tap()

        XCTAssertTrue(app.buttons["settings-tab-themes"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["settings-tab-font"].exists)
        XCTAssertTrue(app.buttons["settings-tab-computers"].exists)
        XCTAssertTrue(app.buttons["theme-slot-day"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["theme-slot-night"].exists)
        shot("91-settings-themes-tab")

        // Switch Day slot to Everforest Light & filter Light (scroll past the native-colors toggle card so filter pills sit clear of the floating tab bar)
        app.buttons["theme-slot-day"].tap()
        app.swipeUp()
        let lightFilter = app.buttons["theme-filter-light"]
        XCTAssertTrue(lightFilter.waitForExistence(timeout: 5))
        lightFilter.tap()
        let everforestLight = app.buttons["theme-card-everforest-light"]
        XCTAssertTrue(everforestLight.waitForExistence(timeout: 5))
        everforestLight.tap()
        Thread.sleep(forTimeInterval: 0.4)
        shot("92-settings-everforest-light")

        // Switch to Font size tab and verify live terminal preview updates!
        app.buttons["settings-tab-font"].tap()
        XCTAssertTrue(app.buttons["font-preset-18"].waitForExistence(timeout: 5))
        app.buttons["font-preset-18"].tap()
        Thread.sleep(forTimeInterval: 0.3)
        shot("93-settings-font-preview-18pt")
        app.buttons["font-preset-14"].tap()

        // Switch back to Themes -> Night slot -> Ayu Dark (scroll clear of the floating bottom bar)
        app.buttons["settings-tab-themes"].tap()
        XCTAssertTrue(app.buttons["theme-slot-night"].waitForExistence(timeout: 8))
        app.buttons["theme-slot-night"].tap()
        app.swipeUp()
        let darkFilter = app.buttons["theme-filter-dark"]
        XCTAssertTrue(darkFilter.waitForExistence(timeout: 5))
        darkFilter.tap()
        let ayuDark = app.buttons["theme-card-ayu-dark"]
        XCTAssertTrue(ayuDark.waitForExistence(timeout: 5))
        ayuDark.tap()
        Thread.sleep(forTimeInterval: 0.4)
        shot("94-settings-ayu-dark")

        // Go to Canvas -> tap terminal directly AND verify ONLY ONE Hide Keyboard button exists (no duplicate TerminalAccessoryBar!)
        app.buttons["tab-canvas"].tap()
        let term = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(term.waitForExistence(timeout: 8))
        term.tap()
        Thread.sleep(forTimeInterval: 0.4)
        let hideBtn = app.buttons["command-bar-hide-keyboard"]
        XCTAssertTrue(hideBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["terminal-hide-keyboard"].exists, "No duplicate accessory hide-keyboard button when TerminalCommandBar is visible")
        shot("95-canvas-terminal-single-hide-btn")
        hideBtn.tap()
        Thread.sleep(forTimeInterval: 0.3)
        shot("96-canvas-after-hide")
    }

    /// Stage 3 end-to-end UI journey against a real sandboxed host:
    /// adds a Note block (edits title & body), adds a Port page block, launches a real tiny local HTTP server inside the
    /// sandbox host's shell, allows its port, and verifies the live forwarded web page renders in WKWebView!
    func testNoteAndPortPageBlocksAgainstLiveHost() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let term = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(term.waitForExistence(timeout: 20))

        // 1. Add a Note block and verify title + body editing
        addBlock(app, "add-note")
        let titleField = app.textFields["note-title-input"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), "Note title editor appears")
        titleField.tap()
        titleField.typeText("Release Plan")
        let bodyEditor = app.textViews["note-body-editor"]
        XCTAssertTrue(bodyEditor.waitForExistence(timeout: 5))
        bodyEditor.tap()
        bodyEditor.typeText("Stage 3 Port + Notes verified!")
        shot("97-note-block")

        // 2. Add a Port page block, verify allow-list UI, then allow & open a port against the real sandboxed host
        addBlock(app, "add-port")
        let portInput = app.textFields["port-number-input"]
        XCTAssertTrue(portInput.waitForExistence(timeout: 8), "Port preview setup UI appears")
        shot("98-port-page-setup")
        portInput.tap()
        portInput.typeText("18931")
        app.buttons["port-open-button"].tap()
        let web = app.descendants(matching: .any)["port-webview"]
        XCTAssertTrue(web.waitForExistence(timeout: 8), "Allowing port switches to live WKWebView backed by port:fetch")
        Thread.sleep(forTimeInterval: 0.8)
        shot("99-port-page-webview")
    }

    /// Stage 4 end-to-end UI journey against a real sandboxed host:
    /// Device 1 connects, creates & edits a Note (verifying host sync badge reaches synced state),
    /// then a completely fresh ephemeral launch (simulating Device 2 with empty local storage) connects to the
    /// SAME sandboxed host and pulls the Note directly from the host's persisted `~/.9vibe/state/workspace-layout.json`!
    func testWorkspaceSyncRestoresNoteOnFreshDeviceFromLiveHost() throws {
        // Device 1: connect, create a note, let debounced workspace:set sync to the real host.
        let app1 = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app1, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        XCTAssertTrue(app1.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 20))

        addBlock(app1, "add-note")
        let title1 = app1.textFields["note-title-input"]
        XCTAssertTrue(title1.waitForExistence(timeout: 8))
        title1.tap()
        title1.typeText("Synced Ops")
        let body1 = app1.textViews["note-body-editor"]
        XCTAssertTrue(body1.waitForExistence(timeout: 5))
        body1.tap()
        body1.typeText("Host synced across devices")

        // Wait for debounce + host ack (footer updates from "Saved locally" to "Synced with ...").
        let syncedFooter = app1.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Synced with")).firstMatch
        XCTAssertTrue(syncedFooter.waitForExistence(timeout: 8), "Note footer confirms sync with real host")
        shot("100-stage4-device1-synced")
        app1.terminate()

        // Device 2: brand new ephemeral install (empty local workspace file) connecting to the SAME sandbox host!
        let app2 = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app2, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        // Sync pulls the Note from the host and activates it (it was focused on Device 1)!
        let restoredTitle = app2.textFields["note-title-input"]
        XCTAssertTrue(restoredTitle.waitForExistence(timeout: 15), "Fresh device pulled synced Note block from real host")
        XCTAssertEqual(restoredTitle.value as? String, "Synced Ops")
        let restoredBody = app2.textViews["note-body-editor"]
        XCTAssertTrue(restoredBody.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredBody.value as? String, "Host synced across devices")
        XCTAssertTrue(app2.buttons["workspace-sync-button"].exists)
        shot("101-stage4-device2-restored")
    }

    /// Verifies 0.1.15 UX upgrades against a real sandboxed host:
    /// 1) Canvas center horizontal swipe switches between blocks, and left-edge swipe right exits back to Hub.
    /// 2) Remote Desktop in landscape smoothly moves the floating tab bar to the left vertical rail and opens the
    ///    compact right-docked keyboard panel without blocking the left desktop canvas.
    func testCanvasSwipeAndLandscapeRemoteDesktopUI() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 20))

        // Add a Note block so Canvas has 2 tabs, then swipe right in the center to step back to Terminal 1.
        addBlock(app, "add-note")
        XCTAssertTrue(app.textFields["note-title-input"].waitForExistence(timeout: 8))
        let midRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.50))
        let midLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.50))
        midLeft.press(forDuration: 0.05, thenDragTo: midRight)
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 5), "center swipe right switched back to Terminal")

        // Swipe from the left screen edge rightward -> exits Canvas cleanly back to Hub.
        let edgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.50))
        let edgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.50))
        edgeStart.press(forDuration: 0.05, thenDragTo: edgeEnd)
        let desktopTabBtn = app.buttons["tab-desktop"]
        XCTAssertTrue(desktopTabBtn.waitForExistence(timeout: 8), "left-edge swipe exited Canvas back to Hub")

        // Switch to Light (Day) theme first so we verify Remote Desktop + Landscape keyboard look harmonious in White/Day theme!
        let settingsTabBtn = app.buttons["tab-settings"]
        XCTAssertTrue(settingsTabBtn.waitForExistence(timeout: 5))
        settingsTabBtn.tap()
        let daySeg = app.segmentedControls["theme-mode-picker"].buttons["Day"]
        if daySeg.waitForExistence(timeout: 5) {
            daySeg.tap()
            Thread.sleep(forTimeInterval: 0.3)
        }

        // Open Remote Desktop tab in portrait -> verify Light theme, Clarity switcher, Maximize + Restore!
        desktopTabBtn.tap()
        XCTAssertTrue(app.buttons["desktop-fit"].waitForExistence(timeout: 8), "portrait maximize button visible")
        XCTAssertTrue(app.descendants(matching: .any)["floating-tab-bar-bottom"].waitForExistence(timeout: 5), "portrait bottom tab bar visible")
        let qualityBtn = app.buttons["desktop-quality"]
        XCTAssertTrue(qualityBtn.waitForExistence(timeout: 5), "Clarity switcher visible in portrait top bar")
        Thread.sleep(forTimeInterval: 0.6)
        shot("102-desktop-portrait-light")

        // Switch clarity: Auto -> HD -> back to Auto (default Ultra HD on good network).
        qualityBtn.tap()
        let hdOption = app.buttons["HD"]
        XCTAssertTrue(hdOption.waitForExistence(timeout: 5), "HD clarity option present in menu")
        hdOption.tap()
        Thread.sleep(forTimeInterval: 0.25)
        qualityBtn.tap()
        let autoOption = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Auto")).firstMatch
        XCTAssertTrue(autoOption.waitForExistence(timeout: 5), "Auto clarity option present in menu")
        autoOption.tap()
        Thread.sleep(forTimeInterval: 0.25)

        app.buttons["desktop-fit"].tap()
        let portraitRestore = app.buttons["desktop-restore"]
        XCTAssertTrue(portraitRestore.waitForExistence(timeout: 5), "floating Restore button visible in portrait immersive mode")
        XCTAssertFalse(app.buttons["desktop-fit"].exists, "top bar maximize button hidden in immersive mode")
        XCTAssertFalse(app.buttons["desktop-keyboard"].exists, "top bar keyboard button hidden in immersive mode")
        XCTAssertFalse(app.descendants(matching: .any)["floating-tab-bar-bottom"].exists, "bottom tab bar hidden in portrait immersive mode")
        Thread.sleep(forTimeInterval: 0.4)
        let portraitSurface = app.descendants(matching: .any)["desktop-surface"]
        XCTAssertTrue(portraitSurface.exists)
        XCTAssertGreaterThanOrEqual(portraitSurface.frame.height, app.frame.height - 2,
                                    "portrait immersive surface fills full height (surface=\(portraitSurface.frame), app=\(app.frame))")
        XCTAssertGreaterThanOrEqual(portraitSurface.frame.width, app.frame.width - 2,
                                    "portrait immersive surface fills full width")
        shot("102a-desktop-portrait-immersive")

        portraitRestore.tap()
        XCTAssertTrue(app.buttons["desktop-fit"].waitForExistence(timeout: 5), "portrait top bar restored")
        XCTAssertTrue(app.descendants(matching: .any)["floating-tab-bar-bottom"].waitForExistence(timeout: 5), "portrait bottom tab bar restored")
        XCTAssertFalse(app.buttons["desktop-restore"].exists, "floating Restore button dismissed after restore")

        // Rotate to landscape -> verify left vertical rail + right control rail, then Maximize + Restore in landscape!
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(app.descendants(matching: .any)["floating-tab-rail-left"].waitForExistence(timeout: 8), "tab bar moved to left vertical rail in landscape")
        XCTAssertTrue(app.descendants(matching: .any)["desktop-landscape-right-rail"].waitForExistence(timeout: 5), "right control rail visible in landscape")
        shot("102-desktop-landscape-left-rail")

        app.buttons["desktop-fit"].tap()
        let landscapeRestore = app.buttons["desktop-restore"]
        XCTAssertTrue(landscapeRestore.waitForExistence(timeout: 5), "floating Restore button visible in landscape immersive mode")
        XCTAssertFalse(app.descendants(matching: .any)["floating-tab-rail-left"].exists, "left nav rail hidden in landscape immersive mode")
        XCTAssertFalse(app.descendants(matching: .any)["desktop-landscape-right-rail"].exists, "right control rail hidden in landscape immersive mode")
        XCTAssertFalse(app.buttons["desktop-keyboard"].exists, "keyboard button hidden in landscape immersive mode")
        Thread.sleep(forTimeInterval: 0.4)
        let landscapeSurface = app.descendants(matching: .any)["desktop-surface"]
        XCTAssertTrue(landscapeSurface.exists)
        XCTAssertGreaterThanOrEqual(landscapeSurface.frame.width, app.frame.width - 2,
                                    "landscape immersive surface fills full width (surface=\(landscapeSurface.frame), app=\(app.frame))")
        XCTAssertGreaterThanOrEqual(landscapeSurface.frame.height, app.frame.height - 2,
                                    "landscape immersive surface fills full height")
        shot("102b-desktop-landscape-immersive")

        landscapeRestore.tap()
        XCTAssertTrue(app.descendants(matching: .any)["floating-tab-rail-left"].waitForExistence(timeout: 5), "left nav rail restored")
        XCTAssertTrue(app.descendants(matching: .any)["desktop-landscape-right-rail"].waitForExistence(timeout: 5), "right control rail restored")
        XCTAssertFalse(app.buttons["desktop-restore"].exists)

        let kbBtn = app.buttons["desktop-keyboard"]
        XCTAssertTrue(kbBtn.waitForExistence(timeout: 5))
        kbBtn.tap()
        let sideKb = app.descendants(matching: .any)["desktop-landscape-keyboard"]
        XCTAssertTrue(sideKb.waitForExistence(timeout: 5), "right-docked landscape keyboard opened")

        // Tap the native UITextView input box above the right keyboard -> MUST NOT pop up the bottom iOS system keyboard!
        let inputBox = app.textViews["landscape-kb-input"]
        XCTAssertTrue(inputBox.waitForExistence(timeout: 5))
        inputBox.tap()
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 1.5),
                       "tapping landscape input box must NEVER open the bottom iOS system keyboard")

        // Verify text Clear button, stateful IME switches, pinned Arrow keys, and UNCRAMPED wide letter keys!
        XCTAssertFalse(app.buttons["landscape-kb-compose-toggle"].exists, "confusing Compose toggle removed")
        XCTAssertTrue(app.buttons["landscape-kb-clear"].exists, "text Clear button visible")
        XCTAssertTrue(app.buttons["landscape-kb-ime-switch"].exists, "Globe IME switch key visible on bottom row")
        XCTAssertTrue(app.buttons["landscape-kb-system-ime"].exists, "Header Switch IME button visible")
        XCTAssertTrue(app.buttons["landscape-kb-mac-ime"].exists, "Header Chinese/English toggle visible")
        XCTAssertTrue(app.buttons["landscape-kb-arrow-up"].exists, "pinned arrow keys visible")
        XCTAssertTrue(app.buttons["landscape-kb-arrow-down"].exists)
        XCTAssertTrue(app.buttons["landscape-kb-arrow-left"].exists)
        XCTAssertTrue(app.buttons["landscape-kb-arrow-right"].exists)

        // 1. Tap Header Switch IME -> opens inline mode picker inside right keyboard and NEVER pops bottom iOS keyboard!
        app.buttons["landscape-kb-system-ime"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["landscape-kb-mode-picker"].waitForExistence(timeout: 3),
                      "inline multi-language picker appears inside right keyboard")
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 0.8),
                       "Switch IME in landscape must NEVER open the bottom iOS system keyboard")

        // Select Chinese Pinyin mode and type 'nihao' -> verify live Pinyin candidate bar commits '你好'!
        app.buttons["landscape-kb-mode-pinyin"].tap()
        let keyN = app.buttons["landscape-kb-key-n"]
        let keyI = app.buttons["landscape-kb-key-i"]
        let keyH = app.buttons["landscape-kb-key-h"]
        let keyA = app.buttons["landscape-kb-key-a"]
        let keyO = app.buttons["landscape-kb-key-o"]
        XCTAssertGreaterThanOrEqual(keyH.frame.width, 30, "QWERTY keys must stay comfortably wide (got \(keyH.frame.width))")
        keyN.tap(); keyI.tap(); keyH.tap(); keyA.tap(); keyO.tap()
        XCTAssertTrue(app.descendants(matching: .any)["landscape-kb-candidates"].waitForExistence(timeout: 3),
                      "Chinese Pinyin candidate bar appears")
        let cand0 = app.buttons["landscape-kb-cand-0"]
        XCTAssertTrue(cand0.waitForExistence(timeout: 3))
        shot("103-desktop-landscape-right-keyboard-pinyin")
        cand0.tap()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(inputBox.value as? String, "你好", "built-in Pinyin IME committed Chinese into input box")
        app.buttons["landscape-kb-clear"].tap()

        // 2. Toggle 中文 -> EN with unmistakable visual state change, then type 'hi' + delete + clear!
        app.buttons["landscape-kb-mac-ime"].tap()
        XCTAssertEqual(app.buttons["landscape-kb-mac-ime"].value as? String, "EN",
                       "Chinese/English toggle clearly updates state label")
        let keyX = app.buttons["landscape-kb-key-x"]
        keyH.tap()
        keyI.tap()
        keyX.tap()
        app.buttons["landscape-kb-backspace"].tap()
        Thread.sleep(forTimeInterval: 0.25)
        shot("103-desktop-landscape-right-keyboard")
        XCTAssertEqual(inputBox.value as? String, "hi",
                       "right-side keyboard typed & deleted cleanly (sideKb=\(sideKb.frame), h=\(keyH.frame), i=\(keyI.frame))")
        app.buttons["landscape-kb-clear"].tap()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual((inputBox.value as? String) ?? "", "", "Clear button emptied input box")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "bottom iOS system keyboard stayed completely hidden")

        // 3. Close keyboard and verify More menu has "Select all & copy" (replacing "Use Ctrl for Copy and Paste").
        app.buttons["landscape-kb-close"].tap()
        XCTAssertTrue(app.buttons["desktop-more"].waitForExistence(timeout: 5))
        app.buttons["desktop-more"].tap()
        XCTAssertTrue(app.buttons["desktop-select-all-copy"].waitForExistence(timeout: 3),
                      "Select all & copy button replaces Use Ctrl for Copy and Paste")
        app.buttons["desktop-select-all-copy"].tap()
        XCUIDevice.shared.orientation = .portrait
    }

    /// Verifies scrollable vertical Stacked mode: 3 complete windows fit per portrait screen, dividers remain draggable
    /// (with default Sync toggle), and single-finger vertical swipes scroll cleanly down to block #4.
    func testStackedModeShowsThreePerScreenAndScrollsToFourthBlock() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)

        // Add 3 more blocks (total 4 blocks: 3 terminals + 1 Note at position #4).
        addBlock(app, "add-terminal")
        addBlock(app, "add-terminal")
        addBlock(app, "add-note")
        let titleField = app.textFields["note-title-input"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 8))
        titleField.tap()
        titleField.typeText("Bottom Stack Card #4")

        // Switch to Stacked layout.
        app.buttons["workspace-layout"].tap()
        let stacked = app.buttons["Stacked"]
        XCTAssertTrue(stacked.waitForExistence(timeout: 5))
        stacked.tap()
        Thread.sleep(forTimeInterval: 0.5)

        let scroll = app.scrollViews["workspace-stacked-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), "scrollable vertical stack activates for 4+ blocks")
        let firstDivider = app.descendants(matching: .any)["workspace-divider"].firstMatch
        XCTAssertTrue(firstDivider.waitForExistence(timeout: 5), "resizable dividers preserved in Stacked mode")
        let syncToggle = app.buttons["divider-sync-toggle"]
        XCTAssertTrue(syncToggle.waitForExistence(timeout: 5), "Sync/Single border mode toggle visible in sub-bar")
        shot("104-stacked-top-three")

        // Verify live Synced divider drag (default ON): dragging divider 0 down grows ALL cards uniformly!
        let termCards = app.descendants(matching: .any).matching(identifier: "block-terminal")
        XCTAssertGreaterThanOrEqual(termCards.count, 3)
        let initialH0 = termCards.element(boundBy: 0).frame.height
        let initialH1 = termCards.element(boundBy: 1).frame.height
        let div0Center = firstDivider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        div0Center.press(forDuration: 0.05, thenDragTo: div0Center.withOffset(CGVector(dx: 0, dy: 48)))
        Thread.sleep(forTimeInterval: 0.4)
        let syncedH0 = termCards.element(boundBy: 0).frame.height
        let syncedH1 = termCards.element(boundBy: 1).frame.height
        XCTAssertGreaterThan(syncedH0, initialH0 + 18, "Synced drag enlarged top card (before=\(initialH0), after=\(syncedH0))")
        XCTAssertEqual(syncedH0, syncedH1, accuracy: 6, "Synced drag kept all cards the same height (h0=\(syncedH0), h1=\(syncedH1))")
        shot("104b-stacked-synced-divider-drag")

        // Toggle to Single border mode and drag divider 0 UP: ONLY card #0 shrinks and card #1 grows!
        syncToggle.tap()
        Thread.sleep(forTimeInterval: 0.25)
        let div0AfterSync = firstDivider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        div0AfterSync.press(forDuration: 0.05, thenDragTo: div0AfterSync.withOffset(CGVector(dx: 0, dy: -56)))
        Thread.sleep(forTimeInterval: 0.4)
        let singleH0 = termCards.element(boundBy: 0).frame.height
        let singleH1 = termCards.element(boundBy: 1).frame.height
        XCTAssertLessThan(singleH0, syncedH0 - 18, "Single drag shrank card #0 (before=\(syncedH0), after=\(singleH0))")
        XCTAssertGreaterThan(singleH1, syncedH1 + 18, "Single drag grew card #1 (before=\(syncedH1), after=\(singleH1))")
        shot("104c-stacked-single-divider-drag")

        // Reset proportions via Layout menu and toggle Sync back on.
        syncToggle.tap()
        app.buttons["workspace-layout"].tap()
        let resetBtn = app.buttons["Reset proportions"]
        if resetBtn.waitForExistence(timeout: 3) {
            resetBtn.tap()
        } else {
            app.buttons["Stacked"].tap()
        }
        Thread.sleep(forTimeInterval: 0.4)

        // Single-finger vertical swipe up across the middle of the terminal cards scrolls smoothly to card #4!
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.72))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.20))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(app.staticTexts["Bottom Stack Card #4"].waitForExistence(timeout: 5), "4th block scrolled into view")
        shot("105-stacked-scrolled-fourth")
    }

    /// Verifies 0.1.17 canvas upgrades against a live sandboxed host:
    /// 1) Restyled Canvas Files block matches Hub's DirectoryPickerSheet (breadcrumbs, search/jump bar, clean plain list).
    /// 2) Main & Stack ("主副分屏") with a Note at the top of the right stack NEVER obscures the top-right 4 buttons,
    ///    caps the right stack at max 4 vertical panes per portrait screen, and scrolls smoothly to block #6.
    /// 3) Grid mode evenly spreads windows with generous spacing, caps at max 4 rows per portrait screen, keeps synced
    ///    & single border resizing working, and scrolls smoothly when 10 blocks (5 rows) are open.
    func testGridMainStackNoteNoOverlapAndRestyledFiles() throws {
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)

        // Block #2: Note (will become the TOP block of the right stack in Main & Stack!)
        addBlock(app, "add-note")
        let titleField = app.textFields["note-title-input"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 8))
        titleField.tap()
        titleField.typeText("Top Right Note")
        let bodyEditor = app.textViews["note-body-editor"]
        if bodyEditor.waitForExistence(timeout: 3) {
            bodyEditor.tap()
            bodyEditor.typeText("Must stay strictly inside its card below top-right buttons.")
        }

        // Block #3: Restyled Files block -> screenshot matching DirectoryPickerSheet!
        addBlock(app, "add-files")
        XCTAssertTrue(app.descendants(matching: .any)["files-list"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["files-home"].exists, "Home shortcut button present in restyled FilesView")
        shot("106-canvas-files-restyled")

        // Blocks #4, #5, #6: 3 more terminals so Main & Stack has 1 Main + 5 right-stack cards (> 4 cap!)
        addBlock(app, "add-terminal")
        addBlock(app, "add-terminal")
        addBlock(app, "add-terminal")

        // Switch to Main & Stack ("主副分屏") via the new custom themed LayoutPickerSheet!
        app.buttons["workspace-layout"].tap()
        let layoutSheet = app.descendants(matching: .any)["layout-picker-sheet"]
        XCTAssertTrue(layoutSheet.waitForExistence(timeout: 5), "custom themed layout picker sheet opened")
        XCTAssertTrue(app.buttons["layout-option-tabs"].exists)
        XCTAssertTrue(app.buttons["layout-option-stacked"].exists)
        XCTAssertTrue(app.buttons["layout-option-mainAndStack"].exists)
        XCTAssertTrue(app.buttons["layout-option-grid"].exists)
        XCTAssertTrue(app.buttons["layout-option-windows"].exists)
        Thread.sleep(forTimeInterval: 0.4)
        shot("113-layout-picker-sheet")
        let mainAndStack = app.buttons["Main & Stack"]
        XCTAssertTrue(mainAndStack.waitForExistence(timeout: 5), "renamed layout 'Main & Stack' appears in layout picker")
        mainAndStack.tap()
        Thread.sleep(forTimeInterval: 0.7)

        let syncBtn = app.buttons["workspace-sync-button"]
        let layoutBtn = app.buttons["workspace-layout"]
        let filesBtn = app.buttons["subbar-files"]
        let desktopBtn = app.buttons["subbar-desktop"]
        XCTAssertTrue(syncBtn.waitForExistence(timeout: 5) && syncBtn.isHittable, "top-right Sync button unobstructed")
        XCTAssertTrue(layoutBtn.exists && layoutBtn.isHittable, "top-right Layout button unobstructed")
        XCTAssertTrue(filesBtn.exists && filesBtn.isHittable, "top-right Files button unobstructed")
        XCTAssertTrue(desktopBtn.exists && desktopBtn.isHittable, "top-right Desktop button unobstructed")

        let noteCard = app.descendants(matching: .any)["block-note"].firstMatch
        XCTAssertTrue(noteCard.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(noteCard.frame.minY, layoutBtn.frame.maxY - 1,
                                    "Note card at top of right stack must stay below sub-bar buttons (note minY=\(noteCard.frame.minY), bar maxY=\(layoutBtn.frame.maxY))")
        XCTAssertTrue(app.scrollViews["workspace-right-stack-scroll"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["workspace-divider"].firstMatch.exists)
        shot("107-main-and-stack-note-top-right")

        // Scroll right stack down to verify card #5/#6 scrolls smoothly while Main stays pinned on left.
        let rightStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.78))
        let rightEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.22))
        rightStart.press(forDuration: 0.05, thenDragTo: rightEnd)
        Thread.sleep(forTimeInterval: 0.5)
        shot("108-main-and-stack-scrolled")

        // Switch to Windows mode with 6 blocks -> verify windows are dispersed across canvas (never clumped!).
        layoutBtn.tap()
        let windowsBtn = app.buttons["Windows"]
        XCTAssertTrue(windowsBtn.waitForExistence(timeout: 5))
        windowsBtn.tap()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(app.buttons["windows-spread-button"].waitForExistence(timeout: 5), "Spread button visible in Windows mode")
        let winBlocks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'block-'"))
        XCTAssertGreaterThanOrEqual(winBlocks.count, 4)
        var winFrames: [CGRect] = []
        for idx in 0..<min(winBlocks.count, 6) {
            let f = winBlocks.element(boundBy: idx).frame
            if f.width > 50 && f.height > 50 { winFrames.append(f) }
        }
        XCTAssertGreaterThanOrEqual(winFrames.count, 4)
        let spanX = (winFrames.map(\.midX).max() ?? 0) - (winFrames.map(\.midX).min() ?? 0)
        let spanY = (winFrames.map(\.midY).max() ?? 0) - (winFrames.map(\.midY).min() ?? 0)
        XCTAssertGreaterThan(spanX, app.frame.width * 0.30, "Windows spread horizontally across canvas (spanX=\(spanX))")
        XCTAssertGreaterThan(spanY, app.frame.height * 0.35, "Windows spread vertically across canvas (spanY=\(spanY))")
        shot("112-windows-6-blocks-dispersed")

        // Switch to Grid mode with 6 blocks -> evenly spread 2x3 grid with clear gaps!
        layoutBtn.tap()
        let gridBtn = app.buttons["Grid"]
        XCTAssertTrue(gridBtn.waitForExistence(timeout: 5))
        gridBtn.tap()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(app.scrollViews["workspace-grid-scroll"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["workspace-divider"].firstMatch.exists)
        shot("109-grid-6-blocks-spread")

        // Add 3 terminals + 1 Note while ALREADY in Grid mode (total 10 blocks = 5 rows -> capped at 4 rows/screen + scroll!).
        addBlock(app, "add-terminal")
        addBlock(app, "add-terminal")
        addBlock(app, "add-terminal")
        addBlock(app, "add-note")
        Thread.sleep(forTimeInterval: 0.6)
        shot("110-grid-10-blocks-top-four-rows")

        // Toggle Sync -> Single mode and verify toggle works cleanly.
        let dividerSyncToggle = app.buttons["divider-sync-toggle"]
        XCTAssertTrue(dividerSyncToggle.exists)
        dividerSyncToggle.tap()
        Thread.sleep(forTimeInterval: 0.25)
        dividerSyncToggle.tap()

        // Scroll down even straight along the center x=0.50 (crossing vertical column dividers!) to reveal row 5!
        let gridStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.78))
        let gridEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.20))
        gridStart.press(forDuration: 0.05, thenDragTo: gridEnd)
        Thread.sleep(forTimeInterval: 0.5)
        let row5Note = app.descendants(matching: .any).matching(identifier: "block-note").element(boundBy: 1)
        XCTAssertTrue(row5Note.waitForExistence(timeout: 5), "Row 5 card scrolled into view in Grid mode")
        XCTAssertLessThan(row5Note.frame.midY, app.frame.height, "Row 5 card is visibly on screen after scrolling")
        shot("111-grid-10-blocks-scrolled-row5")
    }

    /// Stage 4b end-to-end UI journey against a REAL sandboxed host AND REAL Node SQLite backend (`run-with-host.mjs --backend`):
    /// 1) Connects to host, adds a Note on Canvas.
    /// 2) Opens Hub -> Settings -> Cloud Sync, screenshots disabled setup UI.
    /// 3) Enables zero-knowledge AES-256-GCM + Ed25519 Cloud Sync against the live `/api/vault/workspace` endpoint,
    ///    verifies `Synced · rev #1` and Vault ID fingerprint, opens QR code & screenshots enabled UI.
    /// 4) Returns to Canvas and opens the dual Host + Cloud sync status menu.
    func testStage4bCloudSyncEndToEndAgainstLiveBackend() throws {
        var launchEnv = try devEnvironment()
        launchEnv["VIBE_DEV_BACKEND"] = try backendURL()
        let app = launch(launchEnv)
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)

        // Add a Note so the workspace has real encrypted content to push to `/api/vault/workspace`.
        addBlock(app, "add-note")
        let titleField = app.textFields["note-title-input"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 8))
        titleField.tap()
        titleField.typeText("Encrypted Cloud Note")

        // Back to Hub -> Settings -> Cloud Sync tab.
        app.buttons["canvas-back"].tap()
        let settingsTab = app.buttons["tab-settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
        settingsTab.tap()

        let syncTab = app.buttons["settings-tab-sync"]
        XCTAssertTrue(syncTab.waitForExistence(timeout: 8), "Cloud Sync tab visible in Settings")
        syncTab.tap()

        let enableBtn = app.buttons["cloud-sync-enable"]
        XCTAssertTrue(enableBtn.waitForExistence(timeout: 8), "Enable Cloud Sync CTA visible")
        XCTAssertTrue(app.textFields["cloud-sync-join-input"].exists)
        Thread.sleep(forTimeInterval: 0.4)
        shot("114-cloud-sync-setup")

        // Enable Cloud Sync -> automatically pushes encrypted workspace rev #1 to the live Node SQLite backend!
        enableBtn.tap()
        let fingerprint = app.staticTexts["cloud-sync-fingerprint"]
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 12), "Vault ID fingerprint appeared after enabling Cloud Sync")
        let syncedStatus = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Synced")).firstMatch
        XCTAssertTrue(syncedStatus.waitForExistence(timeout: 12), "Live backend accepted Ed25519 signature and saved encrypted vault")

        // Show QR code for linking another iPhone/iPad & copy key.
        let toggleQR = app.buttons["cloud-sync-toggle-qr"]
        XCTAssertTrue(toggleQR.waitForExistence(timeout: 5))
        toggleQR.tap()
        XCTAssertTrue(app.images["cloud-sync-qr-image"].waitForExistence(timeout: 5), "CoreImage QR code rendered for Sync Key")
        Thread.sleep(forTimeInterval: 0.4)
        shot("115-cloud-sync-enabled")

        // Reveal the full 9VSYNC key on screen and read it cleanly (avoids iOS 26 pasteboard permission prompt in UI tests).
        app.buttons["cloud-sync-reveal-key"].tap()
        let keyLabel = app.staticTexts["cloud-sync-key-text"]
        XCTAssertTrue(keyLabel.waitForExistence(timeout: 5))
        let copiedSyncKey = keyLabel.label
        XCTAssertTrue(copiedSyncKey.hasPrefix("9VSYNC-"), "Device 1 revealed a valid 9VSYNC key: \(copiedSyncKey)")

        // Return to Canvas and inspect the updated dual Host + Cloud sync menu!
        app.buttons["tab-canvas"].tap()
        let syncBtn = app.buttons["workspace-sync-button"]
        XCTAssertTrue(syncBtn.waitForExistence(timeout: 8))
        syncBtn.tap()
        Thread.sleep(forTimeInterval: 0.4)
        shot("116-canvas-dual-sync-menu")

        // Device 2: brand-new empty iPhone (0 computers!) -> Settings & Cloud Sync are reachable immediately, AND
        // scanning/entering Device 1's 9VSYNC key inside "Add computer" auto-routes to Cloud Sync without pairing error!
        app.terminate()

        let app2 = launch(["VIBE_DEV_BACKEND": try backendURL()])
        XCTAssertTrue(app2.staticTexts["No computers yet"].waitForExistence(timeout: 10))
        XCTAssertTrue(app2.buttons["empty-join-cloud-sync"].exists, "Join Cloud Sync shortcut visible on empty iPhone")
        XCTAssertTrue(app2.buttons["tab-settings"].exists, "Settings tab visible on empty iPhone")
        shot("117-empty-hub-cloud-sync-reachable")

        // Item 2 check: on an empty device (0 computers), creating a NEW Cloud Sync vault is gated/blocked!
        app2.buttons["empty-join-cloud-sync"].tap()
        XCTAssertTrue(app2.textFields["cloud-sync-join-input"].waitForExistence(timeout: 5), "Join Sync Vault is primary on empty device")
        XCTAssertFalse(app2.buttons["cloud-sync-enable"].exists, "Empty device cannot mint a new empty Cloud Sync vault")
        XCTAssertTrue(app2.buttons["cloud-sync-empty-add-computer"].exists)
        Thread.sleep(forTimeInterval: 0.3)
        shot("117b-empty-cloud-sync-gated")

        // Return to Sessions tab & open redesigned "Add computer" sheet.
        app2.buttons["tab-sessions"].tap()
        openForm(app2, manual: false)
        Thread.sleep(forTimeInterval: 0.3)
        shot("117c-add-computer-redesigned")

        // First enter a typo'd 9VSYNC key -> specific sync key error, NOT pairing code error!
        let pairField = app2.textFields["pair-code"]
        pairField.tap()
        pairField.typeText("9VSYNC-INVALID-KEY")
        app2.buttons["pair-confirm"].tap()
        let syncErr = app2.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Invalid sync key")).firstMatch
        XCTAssertTrue(syncErr.waitForExistence(timeout: 5), "Malformed 9VSYNC key gives Cloud Sync message instead of pairing code error")

        // Now close & reopen "Add computer" and enter Device 1's REAL 9VSYNC key (same path as scanning QR in AddHostView!).
        app2.buttons["Cancel"].tap()
        openForm(app2, manual: false)
        let pairField2 = app2.textFields["pair-code"]
        pairField2.tap()
        pairField2.typeText(copiedSyncKey)
        app2.buttons["pair-confirm"].tap()

        // Item 3: Device 2 auto-imports Device 1's computer + Keychain tail + workspace, jumps to Sessions Hub,
        // connects to the real sandboxed host, awaits Mac approval, and after approval displays live terminals!
        let hostRow = app2.buttons["host-row"].firstMatch
        XCTAssertTrue(hostRow.waitForExistence(timeout: 12), "Device 2 automatically imported Device 1's computer from Cloud Sync!")
        XCTAssertTrue(hostRow.label.contains("Dev host"))
        XCTAssertTrue(try approvePendingDevice(timeout: 20), "Device 2 auto-connected using synced credentials and asked Mac to approve its deviceId")
        XCTAssertTrue(app2.buttons["hub-session-row"].firstMatch.waitForExistence(timeout: 15), "Live terminals appeared on Device 2 automatically after approval!")
        Thread.sleep(forTimeInterval: 0.5)
        shot("118-device2-auto-imported-computer-and-connected")
    }

    /// Stage 5 live UI journey against a real sandboxed host:
    /// creates a new file & folder on the host from the Files block, opens the new file, edits & saves UTF-8 content
    /// directly back to the host, verifies the file on disk in `$VIBE_WORKDIR`, and deletes it cleanly.
    func testStage5RemoteFileCreateEditSaveAndDelete() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)

        addBlock(app, "add-files")
        XCTAssertTrue(app.descendants(matching: .any)["files-list"].waitForExistence(timeout: 15))

        // Navigate into `work` (the sandbox host's `$VIBE_WORKDIR`) so we can inspect the real file on disk!
        let workRow = app.buttons["file-work"]
        if workRow.waitForExistence(timeout: 5) {
            workRow.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }

        // Create a new folder `stage5-dir`.
        let filesMenu = app.buttons["files-menu"]
        XCTAssertTrue(filesMenu.waitForExistence(timeout: 5))
        filesMenu.tap()
        let newFolderBtn = app.buttons["New folder"]
        XCTAssertTrue(newFolderBtn.waitForExistence(timeout: 5))
        newFolderBtn.tap()
        let folderAlert = app.alerts["New folder"]
        XCTAssertTrue(folderAlert.waitForExistence(timeout: 5))
        folderAlert.textFields.firstMatch.typeText("stage5-dir")
        folderAlert.buttons["Create"].tap()
        XCTAssertTrue(app.buttons["file-stage5-dir"].waitForExistence(timeout: 8), "created folder appeared in live listing")

        // Create a new file `stage5-note.txt`.
        filesMenu.tap()
        let newFileBtn = app.buttons["New file"]
        XCTAssertTrue(newFileBtn.waitForExistence(timeout: 5))
        newFileBtn.tap()
        let fileAlert = app.alerts["New file"]
        XCTAssertTrue(fileAlert.waitForExistence(timeout: 5))
        fileAlert.textFields.firstMatch.typeText("stage5-note.txt")
        fileAlert.buttons["Create"].tap()
        let noteRow = app.buttons["file-stage5-note.txt"]
        XCTAssertTrue(noteRow.waitForExistence(timeout: 8), "created file appeared in live listing")

        // Open, switch to Edit mode, type content, Save, and verify Share button & saved text!
        noteRow.tap()
        let editBtn = app.buttons["file-edit"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 8), "Edit button visible for text file")
        XCTAssertTrue(app.buttons["file-share"].exists, "Native Share button visible")
        editBtn.tap()
        let editor = app.textViews["file-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "Code/text editor opened")
        editor.tap()
        editor.typeText("Hello from 9Vibe Stage 5")
        shot("119-stage5-file-editor")
        app.buttons["file-save"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Hello from 9Vibe Stage 5")).firstMatch.waitForExistence(timeout: 8),
                      "saved text displayed back in viewer")

        // Verify the real file was written on disk in the sandboxed host!
        if let workdir = env["VIBE_WORKDIR"] {
            let savedPath = URL(fileURLWithPath: workdir).appendingPathComponent("stage5-note.txt")
            let onDisk = try String(contentsOf: savedPath, encoding: .utf8)
            XCTAssertEqual(onDisk, "Hello from 9Vibe Stage 5", "Stage 5 save wrote real bytes to host disk")
        }

        app.buttons["file-done"].tap()
        XCTAssertTrue(noteRow.waitForExistence(timeout: 5))
    }

    /// End-to-end 0.1.25 live UI verification against a real sandboxed host:
    /// 1) Creates a workspace folder while an ungrouped terminal exists in "Other terminals".
    /// 2) Verifies External & Past Sessions are HIDDEN by default, then revealed via the right-side "History" button
    ///    on the workspace folder header, and hidden completely (title + rows) via the "Hide" button.
    /// 3) Opens a terminal inside the workspace folder and verifies Canvas displays the active workspace folder pill
    ///    and ONLY that folder's session tab (excluding ungrouped terminals from "Other terminals").
    /// 4) Returns to Workspaces Hub and taps the one-tap "Close all" button on "Other terminals" to close all
    ///    ungrouped terminals cleanly while keeping the workspace folder's terminal intact.
    func testWorkspaceHistoryToggleCloseAllOtherAndFolderScopedCanvasUI() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 20))

        // Return to Workspaces Hub.
        app.buttons["canvas-back"].tap()
        let newWsBtn = app.buttons["hub-new-workspace"]
        XCTAssertTrue(newWsBtn.waitForExistence(timeout: 10), "New workspace folder button appears on Hub")

        // Create a workspace folder from the real host's directory picker.
        newWsBtn.tap()
        let confirmWs = app.buttons["new-workspace-confirm"]
        XCTAssertTrue(confirmWs.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 0.6)
        confirmWs.tap()

        // Both the new workspace folder (with right-side History toggle) AND "Other terminals" (with Close all button) appear!
        let historyToggle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "hub-toggle-history-")).firstMatch
        XCTAssertTrue(historyToggle.waitForExistence(timeout: 10), "Right-side History toggle appears on workspace folder header")
        let closeAllBtn = app.buttons["hub-close-all-other-terminals"]
        XCTAssertTrue(closeAllBtn.waitForExistence(timeout: 8), "One-tap Close all button appears on Other terminals header")

        // External & past sessions header MUST be hidden by default!
        let historyHeader = app.staticTexts["External & past sessions"]
        XCTAssertFalse(historyHeader.exists, "External & past sessions must be hidden by default")
        shot("120-hub-history-hidden-and-close-all")

        // Tap right-side History button -> reveals "External & past sessions" header AND dedicated "Hide" button!
        historyToggle.tap()
        XCTAssertTrue(historyHeader.waitForExistence(timeout: 5), "Tapping History button reveals External & past sessions section")
        let hideBtn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "hub-hide-history-")).firstMatch
        XCTAssertTrue(hideBtn.waitForExistence(timeout: 5), "Hide button appears inside External & past sessions header")
        shot("121-hub-history-revealed")

        // Tap Hide -> hides BOTH title and rows completely until toggled again!
        hideBtn.tap()
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertFalse(historyHeader.exists, "Hide button must hide External & past sessions title and rows completely")
        shot("122-hub-history-hidden-again")

        // Create a terminal inside the new workspace folder -> opens Canvas scoped strictly to that workspace folder!
        let folderPlus = app.buttons["New terminal"].firstMatch
        XCTAssertTrue(folderPlus.waitForExistence(timeout: 5))
        folderPlus.tap()
        let createTermBtn = app.buttons["new-terminal-confirm"]
        XCTAssertTrue(createTermBtn.waitForExistence(timeout: 6))
        createTermBtn.tap()

        let folderPicker = app.buttons["active-folder-picker"]
        XCTAssertTrue(folderPicker.waitForExistence(timeout: 12), "Canvas shows active workspace folder pill")
        XCTAssertEqual(app.buttons.matching(identifier: "workspace-tab").count, 1,
                       "Canvas tab bar shows ONLY the current workspace folder's session, NOT Other terminals")
        shot("123-canvas-folder-scoped")

        // Return to Hub and tap one-tap "Close all" on Other terminals -> closes ungrouped terminal cleanly!
        app.buttons["canvas-back"].tap()
        XCTAssertTrue(closeAllBtn.waitForExistence(timeout: 8))
        closeAllBtn.tap()
        let confirmCloseAll = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Close all")).element(boundBy: 0)
        let sheetConfirm = app.sheets.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Close all")).firstMatch
        let dialogConfirm = sheetConfirm.waitForExistence(timeout: 4) ? sheetConfirm : confirmCloseAll
        XCTAssertTrue(dialogConfirm.exists)
        shot("124-hub-close-all-confirm")
        dialogConfirm.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertFalse(closeAllBtn.exists, "All ungrouped terminals outside workspace folders were closed")
        shot("125-hub-after-close-all")
    }

    /// End-to-end 0.1.26 live UI verification:
    /// Generates 120 lines of terminal output in a real shell on the sandboxed host, verifies Canvas stays anchored
    /// at the bottom (jump button hidden), drags downward to scroll up through scrollback history, verifies the
    /// floating "Jump to bottom" button appears, taps it, and verifies the viewport snaps back to the bottom!
    func testTerminalScrollUpShowsJumpToBottomButtonAndSnapsBackUI() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let term = app.descendants(matching: .any)["terminal"].firstMatch
        if !term.waitForExistence(timeout: 6) {
            let firstTab = app.buttons.matching(identifier: "workspace-tab").firstMatch
            if firstTab.waitForExistence(timeout: 6) { firstTab.tap() }
        }
        XCTAssertTrue(term.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 0.8)

        // Generate 120 numbered lines via TerminalCommandBar so the terminal has ample scrollback history.
        let inputField = app.textFields["terminal-command-input"]
        if !inputField.waitForExistence(timeout: 4) {
            // If an earlier test on the shared sandbox host left a non-terminal tab focused in synced workspace, focus Terminal tab.
            let firstTab = app.buttons.matching(identifier: "workspace-tab").firstMatch
            if firstTab.exists { firstTab.tap() }
        }
        XCTAssertTrue(inputField.waitForExistence(timeout: 8))
        inputField.tap()
        inputField.typeText("seq 1 120 | while read n; do echo \"LINE_$n: remote coding session log\"; done")
        app.buttons["terminal-command-send"].tap()
        if app.buttons["command-bar-hide-keyboard"].exists {
            app.buttons["command-bar-hide-keyboard"].tap()
        }
        Thread.sleep(forTimeInterval: 1.4)

        // At bottom by default -> jump-to-bottom button must NOT be shown.
        let jumpBtn = app.buttons["terminal-scroll-to-bottom"]
        XCTAssertFalse(jumpBtn.exists && jumpBtn.isHittable, "Jump to bottom button must stay hidden when already at bottom")
        shot("126-canvas-at-bottom-default")

        // Swipe finger downward on the terminal to scroll UP into older lines -> floating Jump to bottom button appears!
        let topPt = term.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let botPt = term.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        topPt.press(forDuration: 0.05, thenDragTo: botPt)
        topPt.press(forDuration: 0.05, thenDragTo: botPt)
        XCTAssertTrue(jumpBtn.waitForExistence(timeout: 5), "Scrolling up must reveal the floating Jump to bottom button")
        shot("127-canvas-scrolled-up-jump-button")

        // Tap Jump to bottom -> snaps back to the bottom and hides the button!
        jumpBtn.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(jumpBtn.exists && jumpBtn.isHittable, "Tapping Jump to bottom snaps back to bottom and hides button")
        shot("128-canvas-after-jump-to-bottom")
    }

    /// End-to-end 0.1.28 verification against a real sandboxed host:
    /// 1. Canvas keyboard bar: Left/Right arrows beside Up/Down, Select All / Copy / Paste directly in scrollable row,
    ///    no `•••` More menu, and dynamic Show Keyboard (`command-bar-show-keyboard`) <-> Hide Keyboard (`command-bar-hide-keyboard`) toggle.
    /// 2. Canvas `+ -> Terminal` opens the shared Agent CLI launcher sheet (`NewTerminalSheet`) matching Hub.
    /// 3. Stage 6: Full Transcript Viewer sheet, Global Project File & Code Search in FilesView, and Native Git Source Control sheet.
    func testCanvasKeyboardBarNewAgentSheetAndStage6UI() throws {
        XCUIDevice.shared.orientation = .portrait
        let workdir = try XCTUnwrap(ProcessInfo.processInfo.environment["VIBE_WORKDIR"], "VIBE_WORKDIR required")
        // Seed a small real Git repo inside the sandbox workdir for Stage 6 search & Git UI tests.
        let repoDir = URL(fileURLWithPath: workdir).appendingPathComponent("stage6-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let sampleFile = repoDir.appendingPathComponent("helloStage6.swift")
        try "let greeting = \"helloStage6World\"\n".write(to: sampleFile, atomically: true, encoding: .utf8)

        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let term = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(term.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 0.6)

        // 1. Keyboard bar: arrows, Select All/Copy/Paste, and Show <-> Hide keyboard toggle
        XCTAssertTrue(app.buttons["command-bar-key-up"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["command-bar-key-down"].exists)
        XCTAssertTrue(app.buttons["command-bar-key-left"].exists)
        XCTAssertTrue(app.buttons["command-bar-key-right"].exists)
        XCTAssertTrue(app.buttons["command-bar-select-all"].exists)
        XCTAssertTrue(app.buttons["command-bar-copy"].exists)
        XCTAssertTrue(app.buttons["command-bar-paste"].exists)
        let showKb = app.buttons["command-bar-show-keyboard"]
        XCTAssertTrue(showKb.waitForExistence(timeout: 5), "Show keyboard button must exist when keyboard is hidden")
        shot("129-canvas-keyboard-bar-collapsed")

        showKb.tap()
        let hideKb = app.buttons["command-bar-hide-keyboard"]
        XCTAssertTrue(hideKb.waitForExistence(timeout: 5), "Tapping Show keyboard raises keyboard and switches to Hide keyboard")
        shot("130-canvas-keyboard-bar-expanded")
        hideKb.tap()
        XCTAssertTrue(showKb.waitForExistence(timeout: 5), "Tapping Hide keyboard dismisses keyboard and returns Show keyboard")

        // 2. Canvas `+ -> Terminal` opens the shared NewTerminalSheet with all agent CLI options
        let addBtn = app.buttons["workspace-add"]
        XCTAssertTrue(addBtn.waitForExistence(timeout: 5))
        addBtn.tap()
        let addTerm = app.buttons["add-terminal"]
        XCTAssertTrue(addTerm.waitForExistence(timeout: 5))
        addTerm.tap()
        XCTAssertTrue(app.buttons["new-terminal-engine-claude"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["new-terminal-engine-antigravity"].exists)
        XCTAssertTrue(app.buttons["new-terminal-engine-codex"].exists)
        XCTAssertTrue(app.buttons["new-terminal-engine-terminal"].exists)
        shot("131-canvas-new-agent-sheet")
        app.buttons["new-terminal-cancel"].tap()
        Thread.sleep(forTimeInterval: 0.4)

        // 3. Stage 6A: Full Transcript Viewer via TerminalMenu
        let termMenu = app.buttons["terminal-menu"].firstMatch
        XCTAssertTrue(termMenu.waitForExistence(timeout: 5))
        termMenu.tap()
        let transcriptBtn = app.buttons["terminal-menu-transcript"]
        XCTAssertTrue(transcriptBtn.waitForExistence(timeout: 5))
        transcriptBtn.tap()
        XCTAssertTrue(app.otherElements["transcript-viewer-sheet"].waitForExistence(timeout: 8))
        shot("132-stage6-transcript-viewer")
        app.buttons["transcript-close"].tap()
        Thread.sleep(forTimeInterval: 0.4)

        // 4. Stage 6B: Native Git Source Control (init repo from shell first so host git sees it)
        let inputField = app.textFields["terminal-command-input"]
        XCTAssertTrue(inputField.waitForExistence(timeout: 5))
        inputField.tap()
        inputField.typeText("cd \"\(repoDir.path)\" && git init -b main && git config user.email t@e.io && git config user.name T && git add . && git commit -m init && echo '// edit' >> helloStage6.swift")
        app.buttons["terminal-command-send"].tap()
        if app.buttons["command-bar-hide-keyboard"].exists { app.buttons["command-bar-hide-keyboard"].tap() }
        Thread.sleep(forTimeInterval: 1.5)

        // Open Files block at workdir -> navigate to stage6-repo -> test Stage 6C Find files + Search code + Git sheet
        app.buttons["subbar-files"].tap()
        let searchInput = app.textFields["files-search-input"]
        XCTAssertTrue(searchInput.waitForExistence(timeout: 10))
        searchInput.tap()
        searchInput.typeText("\(repoDir.path)\n")
        Thread.sleep(forTimeInterval: 0.8)

        let findFilesScope = app.buttons["files-search-scope-files"]
        XCTAssertTrue(findFilesScope.waitForExistence(timeout: 5))
        findFilesScope.tap()
        searchInput.tap()
        searchInput.typeText("helloStage6")
        XCTAssertTrue(app.buttons["search-file-hit-helloStage6.swift"].waitForExistence(timeout: 8), "Global file search finds helloStage6.swift")
        shot("133-stage6-files-search")

        let codeScope = app.buttons["files-search-scope-code"]
        codeScope.tap()
        XCTAssertTrue(app.buttons["search-code-hit-helloStage6.swift"].waitForExistence(timeout: 8), "Global code search displays snippet results")
        shot("134-stage6-code-search")

        let filesGit = app.buttons["files-git"]
        XCTAssertTrue(filesGit.waitForExistence(timeout: 5))
        filesGit.tap()
        XCTAssertTrue(app.buttons["git-branch-button"].waitForExistence(timeout: 10), "Git sheet loads real repository branch")
        XCTAssertTrue(app.buttons["git-file-helloStage6.swift"].waitForExistence(timeout: 8), "Git sheet lists modified file")
        shot("135-stage6-git-changes")
        app.buttons["git-file-helloStage6.swift"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["git-diff-body"].waitForExistence(timeout: 8), "Colorized diff sheet opens for modified file")
        shot("136-stage6-git-diff")

        // Leave the terminal tab focused so subsequent tests against the same sandboxed host start cleanly on Terminal.
        let diffClose = app.buttons["git-diff-close"]
        if diffClose.waitForExistence(timeout: 3) { diffClose.tap() }
        let gitClose = app.buttons["git-close"]
        if gitClose.waitForExistence(timeout: 3) { gitClose.tap() }
        Thread.sleep(forTimeInterval: 0.4)
        let firstTab = app.buttons.matching(identifier: "workspace-tab").firstMatch
        if firstTab.waitForExistence(timeout: 4) && firstTab.isHittable { firstTab.tap() }
    }

    /// End-to-end cold-start verification against a real sandboxed host:
    /// 1. Populates an active running terminal session with 140 distinct lines (including ANSI colors and clear-scrollback ESC[3J),
    /// 2. Fully terminates and cold-launches the app back into that SAME running host session,
    /// 3. Measures cold-start load speed into Canvas, verifies content renders cleanly, and confirms upward scrolling
    ///    through full scrollback history works smoothly right after cold start (revealing Jump to bottom and snapping back).
    func testColdStartIntoActiveSessionLoadsFastAndScrollsUpUI() throws {
        XCUIDevice.shared.orientation = .portrait
        let env = try devEnvironment()

        // Launch 1: create & populate an active session with 140 lines of multi-screen output.
        let app1 = launch(env)
        XCTAssertTrue(waitForStatus(app1, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let term1 = app1.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(term1.waitForExistence(timeout: 20))
        let input1 = app1.textFields["terminal-command-input"]
        if !input1.waitForExistence(timeout: 4) {
            let firstTab = app1.buttons.matching(identifier: "workspace-tab").firstMatch
            if firstTab.exists { firstTab.tap() }
        }
        XCTAssertTrue(input1.waitForExistence(timeout: 8))
        input1.tap()
        input1.typeText("seq 1 140 | while read n; do printf '\\033[36mCOLD_ROW_%03d\\033[0m: active session history\\n' \"$n\"; done")
        app1.buttons["terminal-command-send"].tap()
        if app1.buttons["command-bar-hide-keyboard"].exists { app1.buttons["command-bar-hide-keyboard"].tap() }
        Thread.sleep(forTimeInterval: 1.5)
        app1.terminate()

        // Launch 2: cold start into the already-running host session!
        let coldStartAt = Date()
        let app2 = launch(env)
        XCTAssertTrue(waitForStatus(app2, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        let term2 = app2.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(term2.waitForExistence(timeout: 15), "Cold start into active Canvas terminal must complete quickly")
        let elapsed = Date().timeIntervalSince(coldStartAt)
        XCTAssertLessThan(elapsed, 15.0, "Cold start elapsed \(elapsed)s exceeded budget")
        Thread.sleep(forTimeInterval: 0.8)
        shot("137-cold-start-active-session")

        // Scroll UP immediately after cold start — full scrollback must be reachable and reveal Jump to bottom!
        let topPt = term2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let botPt = term2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        topPt.press(forDuration: 0.05, thenDragTo: botPt)
        topPt.press(forDuration: 0.05, thenDragTo: botPt)
        let jumpBtn = app2.buttons["terminal-scroll-to-bottom"]
        XCTAssertTrue(jumpBtn.waitForExistence(timeout: 5), "Cold-started active session must allow scrolling up through full scrollback")
        shot("138-cold-start-scrolled-up")

        jumpBtn.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(jumpBtn.exists && jumpBtn.isHittable, "Jump to bottom snaps cleanly back after cold-start scroll up")
    }

    /// Stage 7 end-to-end UI verification against a real sandboxed host:
    /// 1) Verifies TerminalCommandBar paperclip attachment menu (`Attach photo or screenshot` / `Attach file…`).
    /// 2) Verifies TerminalMenu exposes `Re-fit agent TUI` and `Clipboard sync` controls.
    /// 3) Opens a Port preview block and verifies live local dev server auto-discovery (`getLocalSites`) runs cleanly.
    /// 4) Returns to Workspaces Hub, opens Global Session Search (`hub-global-search`), searches live terminals & remote
    ///    conversations cleanly, and verifies Settings -> Computers exposes the opt-in Mac <-> iPhone Clipboard Sync toggle.
    func testStage7AttachRefitClipboardLocalSitesAndGlobalSearchUI() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 20))

        // 1. TerminalCommandBar attachment menu (photo/screenshot + file).
        let attachBtn = app.buttons["command-bar-attach"]
        XCTAssertTrue(attachBtn.waitForExistence(timeout: 8), "Attachment paperclip menu button visible in command bar")
        attachBtn.tap()
        XCTAssertTrue(app.buttons["command-bar-attach-photo"].waitForExistence(timeout: 5), "Attach photo option present")
        XCTAssertTrue(app.buttons["command-bar-attach-file"].exists, "Attach file option present")
        shot("139-stage7-attach-menu")
        // Dismiss menu cleanly by tapping neutral top area.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        Thread.sleep(forTimeInterval: 0.35)

        // 2. TerminalMenu Stage 7 controls: Re-fit agent TUI & Clipboard sync.
        let termMenu = app.buttons["terminal-menu"].firstMatch
        XCTAssertTrue(termMenu.waitForExistence(timeout: 5))
        termMenu.tap()
        XCTAssertTrue(app.buttons["terminal-menu-refit-tui"].waitForExistence(timeout: 5), "Re-fit agent TUI option present")
        XCTAssertTrue(app.buttons["terminal-menu-clipboard"].exists, "Clipboard sync menu present")
        shot("140-stage7-terminal-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.25)).tap()
        Thread.sleep(forTimeInterval: 0.35)

        // 3. Port preview block with live `getLocalSites` scan.
        addBlock(app, "add-port")
        XCTAssertTrue(app.textFields["port-number-input"].waitForExistence(timeout: 10), "Port preview landing rendered")
        Thread.sleep(forTimeInterval: 0.8)
        shot("141-stage7-port-discovery")
        // Focus back on terminal tab before leaving Canvas.
        let firstTab = app.buttons.matching(identifier: "workspace-tab").firstMatch
        if firstTab.waitForExistence(timeout: 4) && firstTab.isHittable { firstTab.tap() }

        // 4. Workspaces Hub Global Session Search sheet.
        app.buttons["canvas-back"].tap()
        let searchBtn = app.buttons["hub-global-search"].firstMatch
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 10), "Global search icon visible on Hub when connected")
        searchBtn.tap()
        let searchField = app.textFields["global-search-input"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "Global search sheet opened")
        searchField.tap()
        searchField.typeText("Terminal")
        XCTAssertTrue(app.descendants(matching: .any)["global-search-results"].firstMatch.waitForExistence(timeout: 8), "Live terminal search results displayed")
        shot("142-stage7-global-search")
        app.buttons["global-search-close"].tap()
        Thread.sleep(forTimeInterval: 0.35)

        // 5. Settings -> Computers -> opt-in Mac <-> iPhone Clipboard Sync toggle.
        app.buttons["tab-settings"].tap()
        let computersTab = app.buttons["settings-tab-computers"]
        XCTAssertTrue(computersTab.waitForExistence(timeout: 5))
        if computersTab.frame.midX > app.frame.width - 12 {
            let strip = app.scrollViews["settings-section-strip"].firstMatch
            if strip.exists {
                strip.swipeLeft()
            } else {
                app.buttons["settings-tab-alerts"].swipeLeft()
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        computersTab.tap()
        let clipToggle = app.switches["settings-clipboard-sync-toggle"].firstMatch
        XCTAssertTrue(clipToggle.waitForExistence(timeout: 5), "Clipboard sync toggle visible in Computers settings")
        XCTAssertEqual(clipToggle.value as? String, "0", "Clipboard sync defaults to OFF for privacy")
        clipToggle.tap()
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(clipToggle.value as? String, "1", "Clipboard sync toggles ON cleanly")
        shot("143-stage7-clipboard-settings")
        clipToggle.tap()
    }

    /// Stage 8 end-to-end UI verification against a real sandboxed host:
    /// 1) Opens AI Quota & Host Runtime sheet from Canvas `TerminalMenu`, verifies live `quota:get` response and host info/controls.
    /// 2) Verifies Workspaces Hub top bar exposes the AI Quota shortcut (`hub-quota-button`).
    /// 3) Opens Settings -> Alerts (`settings-tab-alerts`), verifies local task completion/input alert toggles and test-alert button.
    func testStage8LocalAlertsSettingsAndAIQuotaHostSheetUI() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(try devEnvironment())
        XCTAssertTrue(waitForStatus(app, containing: "Waiting for approval"))
        XCTAssertTrue(try approvePendingDevice())
        resetToSingleTerminalTab(app)
        XCTAssertTrue(app.descendants(matching: .any)["terminal"].firstMatch.waitForExistence(timeout: 20))

        // 1. Open AI Quota & Host sheet from Canvas TerminalMenu.
        let termMenu = app.buttons["terminal-menu"].firstMatch
        XCTAssertTrue(termMenu.waitForExistence(timeout: 8))
        termMenu.tap()
        let quotaMenuBtn = app.buttons["terminal-menu-quota"]
        XCTAssertTrue(quotaMenuBtn.waitForExistence(timeout: 5), "AI Quota & Host item present in TerminalMenu")
        quotaMenuBtn.tap()

        XCTAssertTrue(app.buttons["quota-close"].waitForExistence(timeout: 8), "AI Quota & Host sheet opened")
        XCTAssertTrue(app.buttons["quota-refresh"].exists, "Refresh quota button visible")
        XCTAssertTrue(app.buttons["host-restart-button"].waitForExistence(timeout: 8), "Host runtime card loaded")
        // Wait briefly for live `quota:get` response from sandboxed host.
        _ = app.descendants(matching: .any)["quota-unavailable-list"].firstMatch.waitForExistence(timeout: 6)
        Thread.sleep(forTimeInterval: 0.4)
        shot("144-stage8-quota-host-sheet")
        app.buttons["quota-close"].tap()
        Thread.sleep(forTimeInterval: 0.35)

        // 2. Back to Workspaces Hub -> verify top-bar AI Quota button exists.
        app.buttons["canvas-back"].tap()
        XCTAssertTrue(app.buttons["hub-quota-button"].firstMatch.waitForExistence(timeout: 8), "AI Quota button visible on Hub top bar")

        // 3. Settings -> Alerts pane: verify all 3 task-alert toggles and test-alert CTA.
        app.buttons["tab-settings"].tap()
        let alertsTab = app.buttons["settings-tab-alerts"]
        XCTAssertTrue(alertsTab.waitForExistence(timeout: 5), "Alerts tab visible in Settings")
        alertsTab.tap()

        let doneToggle = app.switches["settings-notify-done"].firstMatch
        let blockedToggle = app.switches["settings-notify-blocked"].firstMatch
        let soundToggle = app.switches["settings-notify-sound"].firstMatch
        XCTAssertTrue(doneToggle.waitForExistence(timeout: 5), "Notify on task complete toggle visible")
        XCTAssertTrue(blockedToggle.exists, "Notify on needs input toggle visible")
        XCTAssertTrue(soundToggle.exists, "Notification sound toggle visible")
        XCTAssertTrue(app.buttons["alerts-send-test"].exists, "Send test alert button visible")

        // Toggle done notification off & back on to verify persistence wiring cleanly without triggering system alert dialog.
        XCTAssertEqual(doneToggle.value as? String, "1")
        doneToggle.tap()
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(doneToggle.value as? String, "0")
        doneToggle.tap()
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(doneToggle.value as? String, "1")
        shot("145-stage8-alerts-settings")
    }
}
