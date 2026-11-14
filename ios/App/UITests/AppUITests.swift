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
        XCTAssertTrue(app.buttons["Terminal 1"].waitForExistence(timeout: 5), "the first terminal is listed")
        XCTAssertTrue(app.buttons["Terminal 2"].exists, "and the new one")
        shot("21-terminal-menu-two")
        app.buttons["Terminal 1"].tap()
        Thread.sleep(forTimeInterval: 1.0)
        shot("22-switched-back")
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
}
