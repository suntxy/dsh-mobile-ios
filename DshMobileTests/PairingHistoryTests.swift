import XCTest
@testable import DshMobile

final class PairingHistoryTests: XCTestCase {
    private func makeStore() -> (KeychainStore, UserDefaults, String) {
        let suite = "PairingHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = KeychainStore(defaults: defaults,
                                  service: "com.adriansunny.dshmobile.tests.\(UUID().uuidString)")
        return (store, defaults, suite)
    }

    private func cleanup(_ store: KeychainStore, _ defaults: UserDefaults, _ suite: String) {
        store.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    func testRememberedPairingSurvivesSignOutAndCanBeReactivated() {
        let (store, defaults, suite) = makeStore()
        defer { cleanup(store, defaults, suite) }

        store.savePairing(
            host: "http://192.168.1.20:30800",
            token: "token-1",
            endpoints: ["http://192.168.1.20:30800", "https://mac.tail.ts.net/dsh-mobile"],
            hostId: "host-adrian", hostName: "Adrian’s MacBook Pro",
            deviceId: "dev_phone", deviceName: "My iPhone", pairedAt: 100
        )
        XCTAssertTrue(store.hasCredentials)
        XCTAssertEqual(store.pairingHistory.count, 1)
        let record = store.pairingHistory[0]
        XCTAssertEqual(record.id, "host-adrian")
        XCTAssertEqual(record.displayName, "Adrian’s MacBook Pro")
        XCTAssertEqual(record.endpoints.count, 2)
        XCTAssertEqual(record.token, "token-1")

        // AppState.signOut archives the active credential, then clears only the active fields.
        // The remembered Mac (and its token) must still be there.
        store.rememberActivePairing(hostId: "host-adrian", hostName: "Adrian’s MacBook Pro",
                                    deviceId: "dev_phone", deviceName: "My iPhone")
        store.clearActivePairing()
        XCTAssertFalse(store.hasCredentials)
        XCTAssertEqual(store.pairingHistory.count, 1, "history must survive automatic sign-out")
        XCTAssertEqual(store.pairingHistory[0].token, "token-1")

        // One-tap reconnect reactivates the saved host/token/endpoints without a new pairing code.
        store.activatePairingRecord(store.pairingHistory[0])
        XCTAssertTrue(store.hasCredentials)
        XCTAssertEqual(store.host, "http://192.168.1.20:30800")
        XCTAssertEqual(store.token, "token-1")
        XCTAssertEqual(store.endpoints.count, 2)
        XCTAssertEqual(store.deviceName, "My iPhone")
    }

    func testRePairingSameMacUpdatesRecordAndKeepsOtherMacs() {
        let (store, defaults, suite) = makeStore()
        defer { cleanup(store, defaults, suite) }

        store.savePairing(host: "http://192.168.1.20:30800", token: "token-a1",
                          hostId: "host-a", hostName: "Mac A", deviceId: "dev-1", deviceName: "iPhone")
        store.savePairing(host: "http://10.0.0.5:30800", token: "token-b1",
                          hostId: "host-b", hostName: "Mac B", deviceId: "dev-1", deviceName: "iPhone")
        XCTAssertEqual(store.pairingHistory.map(\.id), ["host-b", "host-a"])

        // Re-pair the same Mac (new deviceId / token from the host) → one updated record.
        store.savePairing(host: "http://192.168.1.20:30800", token: "token-a2",
                          hostId: "host-a", hostName: "Mac A", deviceId: "dev-2", deviceName: "iPhone")
        XCTAssertEqual(store.pairingHistory.count, 2)
        XCTAssertEqual(store.pairingHistory.map(\.id), ["host-a", "host-b"])
        XCTAssertEqual(store.pairingHistory[0].token, "token-a2")
        XCTAssertEqual(store.pairingHistory[0].deviceId, "dev-2")
        XCTAssertEqual(store.pairingHistory[1].token, "token-b1")

        // Explicit unpair forgets only the active record; other saved Macs remain.
        store.removeActivePairingRecord()
        XCTAssertFalse(store.hasCredentials)
        XCTAssertEqual(store.pairingHistory.map(\.id), ["host-b"])
    }

    func testLegacyActivePairingIsBackfilledIntoHistory() {
        let (store, defaults, suite) = makeStore()
        defer { cleanup(store, defaults, suite) }

        // An install from before history existed: active host/token only.
        store.host = "http://192.168.1.30:30800"
        store.token = "legacy-token"
        store.endpoints = ["http://192.168.1.30:30800"]
        XCTAssertTrue(store.pairingHistory.isEmpty)

        store.rememberActivePairing(hostId: "legacy-host", hostName: "Old Mac",
                                    deviceId: "dev-old", deviceName: "iPhone")
        XCTAssertEqual(store.pairingHistory.count, 1)
        XCTAssertEqual(store.pairingHistory[0].token, "legacy-token")
        XCTAssertEqual(store.pairingHistory[0].displayName, "Old Mac")

        // clear() is the destructive reset used by -uitest-reset and must wipe everything.
        store.clear()
        XCTAssertFalse(store.hasCredentials)
        XCTAssertTrue(store.pairingHistory.isEmpty)
    }
}
