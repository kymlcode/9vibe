import Foundation
import XCTest
@testable import MacCore

final class PostLoginPairingPolicyTests: XCTestCase {
    func testSkipsPairingWhenPhoneAlreadyApprovedLive() {
        let own = "mac-11111111-1111-1111-1111-111111111111"
        let live = [
            ApprovedDevice(deviceId: own, label: "TAO Workbench (this Mac)"),
            ApprovedDevice(deviceId: "ios-aaaa-bbbb", label: "My iPhone"),
        ]
        XCTAssertFalse(PostLoginPairingPolicy.shouldPromptPairingAfterSignIn(
            liveDevices: live,
            hostPolled: true,
            diskDevices: [],
            ownDeviceId: own
        ))
    }

    func testPromptsPairingWhenOnlyOwnMacAndLocalUIExist() {
        let own = "mac-11111111-1111-1111-1111-111111111111"
        let live = [
            ApprovedDevice(deviceId: own, label: "TAO Workbench (this Mac)"),
            ApprovedDevice(deviceId: "local-ui", label: nil),
            ApprovedDevice(deviceId: "mac-22222222-old-self", label: "9Vibe 工作台（本机）"),
        ]
        XCTAssertTrue(PostLoginPairingPolicy.shouldPromptPairingAfterSignIn(
            liveDevices: live,
            hostPolled: true,
            diskDevices: [],
            ownDeviceId: own
        ))
    }

    func testPromptsPairingWhenEmpty() {
        XCTAssertTrue(PostLoginPairingPolicy.shouldPromptPairingAfterSignIn(
            liveDevices: [],
            hostPolled: true,
            diskDevices: [],
            ownDeviceId: "mac-own"
        ))
    }

    func testFallsBackToDiskDevicesBeforeFirstHostPoll() {
        let own = "mac-own"
        let disk = [
            ApprovedDevice(deviceId: own, label: "TAO Workbench (this Mac)"),
            ApprovedDevice(deviceId: "ios-paired-earlier", label: nil),
        ]
        XCTAssertFalse(PostLoginPairingPolicy.shouldPromptPairingAfterSignIn(
            liveDevices: [],
            hostPolled: false,
            diskDevices: disk,
            ownDeviceId: own
        ))
    }

    func testLiveHostPollOverridesStaleDiskDevicesWhenUserRemovedPhone() {
        let own = "mac-own"
        let live = [ApprovedDevice(deviceId: own, label: "TAO Workbench (this Mac)")]
        let staleDisk = [
            ApprovedDevice(deviceId: own, label: "TAO Workbench (this Mac)"),
            ApprovedDevice(deviceId: "ios-removed-phone", label: nil),
        ]
        XCTAssertTrue(PostLoginPairingPolicy.shouldPromptPairingAfterSignIn(
            liveDevices: live,
            hostPolled: true,
            diskDevices: staleDisk,
            ownDeviceId: own
        ))
    }

    func testLoadsDictionaryAndLegacyArrayApprovedDevicesFiles() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dictURL = tmp.appendingPathComponent("dict.json")
        let dictJSON = """
        {
          "ios-d64327b0": { "approvedAt": "2026-11-19T18:54:33.216Z", "provenKey": "sk-secret" },
          "mac-self": { "approvedAt": "2026-11-26T11:57:09.095Z", "label": "9Vibe 工作台（本机）" }
        }
        """
        try dictJSON.data(using: .utf8)!.write(to: dictURL)

        let loadedDict = PostLoginPairingPolicy.loadApprovedDevicesFromDisk(at: dictURL)
        let external = PostLoginPairingPolicy.externalPairedDevices(in: loadedDict, ownDeviceId: "mac-self")
        XCTAssertEqual(external.map(\.deviceId), ["ios-d64327b0"])

        let arrayURL = tmp.appendingPathComponent("array.json")
        try #"["ios-legacy-1", "local-ui", "mac-self"]"#.data(using: .utf8)!.write(to: arrayURL)
        let loadedArray = PostLoginPairingPolicy.loadApprovedDevicesFromDisk(at: arrayURL)
        let externalArray = PostLoginPairingPolicy.externalPairedDevices(in: loadedArray, ownDeviceId: "mac-self")
        XCTAssertEqual(externalArray.map(\.deviceId), ["ios-legacy-1"])
    }

    func testApprovedDevicesFileURLHonorsVibe9Home() {
        let custom = PostLoginPairingPolicy.approvedDevicesFileURL(
            home: "/Users/test",
            environment: ["VIBE9_HOME": "/tmp/custom-tao"]
        )
        XCTAssertEqual(custom.path, "/tmp/custom-tao/config/approvedDevices.json")

        let def = PostLoginPairingPolicy.approvedDevicesFileURL(
            home: "/Users/test",
            environment: [:]
        )
        XCTAssertEqual(def.path, "/Users/test/.9vibe/config/approvedDevices.json")
    }
}
