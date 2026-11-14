import XCTest
@testable import VibeApp

@MainActor
final class StoreTests: XCTestCase {
    var dir: URL!
    var file: URL { dir.appendingPathComponent("hosts.json") }
    let key = "sk-abcd1234-qrstuvwx-mnpqrstu"

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibe-store-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func model(_ secrets: SecretStore = InMemorySecretStore()) -> AppModel {
        AppModel(store: ProfileStore(url: file), secrets: secrets)
    }
    func draft(_ address: String = "192.168.1.5:2308", key: String? = nil, name: String = "Mac") -> HostDraft {
        HostDraft(name: name, address: address, key: key ?? self.key)
    }

    // MARK: ProfileStore

    func testAFreshInstallGetsADeviceIdThatSurvivesRestarts() {
        let a = model()
        XCTAssertTrue(a.deviceId.hasPrefix("ios-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "written immediately, so it cannot change later")
        XCTAssertEqual(model().deviceId, a.deviceId)
    }

    func testProfilesPersistAndTheTailDoesNot() throws {
        let secrets = InMemorySecretStore()
        let a = model(secrets)
        let profile = try a.add(draft())
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("mnpqrstu"), "no secret on disk")
        XCTAssertEqual(secrets.items[profile.secretAccount], "mnpqrstu", "the tail is in the secret store")
        let b = model(secrets)
        XCTAssertEqual(b.profiles, [profile])
    }

    func testACorruptFileIsKeptAsideNotDeletedAndNotSilentlyReused() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: file)
        let m = model()
        XCTAssertTrue(m.profiles.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.contains("corrupt") }, "the unreadable file is preserved for recovery: \(names)")
    }

    func testTheProfileFileIsAtomicAndLeavesNoTempFiles() throws {
        _ = model()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["hosts.json"], "no temp files left behind")
    }

    // The data-protection class is requested in `ProfileStore.save`, but the simulator keeps files on the Mac's file
    // system and never reports `protectionKey`, so this cannot be asserted here. Check it on a real device.
    func testProtectionClassIsOnlyCheckableOnADevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("the simulator does not report file protection classes; verify on a device")
        #else
        _ = model()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey] as? FileProtectionType,
                       .completeUntilFirstUserAuthentication)
        #endif
    }

    // MARK: AppModel

    func testAddingTheSameComputerTwiceUpdatesInsteadOfDuplicating() throws {
        let m = model()
        let first = try m.add(draft(name: "Old name"))
        let second = try m.add(draft(name: "New name"))
        XCTAssertEqual(m.profiles.count, 1)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(m.profiles.first?.name, "New name")
        XCTAssertEqual(second.addedAt, first.addedAt, "the original date is kept")
    }

    func testSameKeyOnAnotherAddressIsAnotherComputer() throws {
        let m = model()
        try m.add(draft("192.168.1.5:2308"))
        try m.add(draft("relay.9vibe.cc"))
        XCTAssertEqual(m.profiles.count, 2)
    }

    func testAKeychainFailureLeavesNoHalfAddedComputer() throws {
        let secrets = InMemorySecretStore()
        secrets.failWrites = true
        let m = model(secrets)
        XCTAssertThrowsError(try m.add(draft()))
        XCTAssertTrue(m.profiles.isEmpty)
        XCTAssertEqual(model(secrets).profiles, [], "nothing was saved to disk either")
    }

    func testABadDraftChangesNothing() throws {
        let m = model()
        XCTAssertThrowsError(try m.add(HostDraft(address: "10.0.0.2", key: "nope")))
        XCTAssertTrue(m.profiles.isEmpty)
    }

    func testDeleteRemovesTheProfileAndItsSecretAndClosesItsSession() throws {
        let secrets = InMemorySecretStore()
        let m = model(secrets)
        let p = try m.add(draft())
        m.open(p)
        XCTAssertNotNil(m.session)
        m.delete(p)
        XCTAssertTrue(m.profiles.isEmpty)
        XCTAssertNil(secrets.items[p.secretAccount], "the secret goes with the computer")
        XCTAssertNil(m.session)
        XCTAssertTrue(model(secrets).profiles.isEmpty)
    }

    func testDeletingAnotherComputerKeepsTheOpenSession() throws {
        let m = model()
        let a = try m.add(draft("10.0.0.1")), b = try m.add(draft("10.0.0.2"))
        m.open(a)
        m.delete(b)
        XCTAssertEqual(m.session?.profile.id, a.id)
    }

    func testOpeningAnotherComputerReplacesTheSession() throws {
        let m = model()
        let a = try m.add(draft("10.0.0.1")), b = try m.add(draft("10.0.0.2"))
        m.open(a); m.open(b)
        XCTAssertEqual(m.session?.profile.id, b.id)
    }

    func testTheSessionUsesTheInstallsDeviceId() throws {
        let m = model()
        let p = try m.add(draft())
        m.open(p)
        XCTAssertNotNil(m.session)       // HostSession received m.deviceId (checked end to end in HostSessionTests)
        XCTAssertEqual(m.profiles.first?.id, p.id)
    }
}
