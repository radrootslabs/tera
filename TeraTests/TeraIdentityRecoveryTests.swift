import Foundation
import RadrootsKit
@testable import TeraApp
import UIKit
import XCTest

final class TeraIdentityRecoveryTests: XCTestCase {
    func testMetadataMismatchRetainsLegacyAndDoesNotInstallReplacement() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        try fixture.legacy(publicKey: String(repeating: "ab", count: 32))
        let store = try fixture.store()
        do {
            _ = try await store.recover()
            XCTFail("Mismatched identity must not migrate")
        } catch {
            XCTAssertEqual(error as? TeraIdentityStoreError, .custody("identity.inconsistent_state"))
        }
        let state = await store.snapshot()
        XCTAssertEqual(state.state, .absent)
        XCTAssertTrue(try fixture.secure.contains(fixture.legacyKey))
        XCTAssertNotNil(fixture.defaults.data(forKey: fixture.metadataKey))
    }

    func testInterruptedLegacyCleanupRetainsOriginalIdentityAcrossRestart() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        let store = try fixture.store()
        try fixture.legacy()
        fixture.secure.failLegacyDeletion = true
        do {
            _ = try await store.recover()
            XCTFail("Interrupted cleanup must require recovery")
        } catch {
            XCTAssertEqual(error as? TeraIdentityStoreError, .custody("identity.recovery_required"))
        }
        let installed = await store.snapshot()
        let original = try XCTUnwrap(installed.publicKeyHex)
        XCTAssertEqual(installed.state, .unlocked)
        fixture.secure.failLegacyDeletion = false
        fixture.metadata(publicKey: original)
        let restarted = try fixture.store()
        let pending = try await restarted.loadAndMigrate()
        XCTAssertEqual(pending.state, .recoveryRequired)
        XCTAssertEqual(pending.publicKeyHex, original)
        XCTAssertNil(pending.signerGeneration)
        let recovered = try await restarted.recover()
        XCTAssertEqual(recovered.publicKeyHex, original)
        XCTAssertEqual(recovered.state, .locked)
        XCTAssertFalse(try fixture.secure.contains(fixture.legacyKey))
        XCTAssertNil(fixture.defaults.data(forKey: fixture.metadataKey))
        let unlocked = try await restarted.unlock()
        XCTAssertEqual(unlocked.publicKeyHex, original)
    }

    func testLegacyMigrationAndStartupRetainCompleteCustodyIdentity() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        let publicKey = "1b84c5567b126440995d3ed5aaba0565d71e1834604819ff9c17f5e9d5dd078f"
        let label = "Legacy garden key"
        try fixture.legacy()
        fixture.metadata(publicKey: publicKey.uppercased(), label: label)
        let store = try fixture.store()

        let pending = try await store.loadAndMigrate()
        let expectedPending = TeraAppIdentity(
          state: .recoveryRequired, identityHandle: nil, publicKeyHex: publicKey,
          label: label, signerGeneration: nil, recoveryCode: "identity.legacy_migration_required"
        )
        XCTAssertEqual(pending, expectedPending)

        let migrated = try await store.recover()
        let identityHandle = try XCTUnwrap(migrated.identityHandle)
        let signer = try XCTUnwrap(migrated.signerGeneration)
        let expectedMigrated = TeraAppIdentity(
          state: .unlocked, identityHandle: identityHandle, publicKeyHex: publicKey,
          label: label, signerGeneration: signer, recoveryCode: nil
        )
        XCTAssertEqual(migrated, expectedMigrated)
        let loaded = try await store.loadAndMigrate()
        let snapshot = await store.snapshot()
        XCTAssertEqual(loaded, migrated)
        XCTAssertEqual(snapshot, migrated)
        XCTAssertFalse(try fixture.secure.contains(fixture.legacyKey))
        XCTAssertNil(fixture.defaults.data(forKey: fixture.metadataKey))

        let restarted = try fixture.store()
        let recovered = try await restarted.recover()
        let restartedIdentity = try await restarted.loadAndMigrate()
        let expectedRecovered = TeraAppIdentity(
          state: .locked, identityHandle: identityHandle, publicKeyHex: publicKey,
          label: label, signerGeneration: nil, recoveryCode: nil
        )
        XCTAssertEqual(recovered, expectedRecovered)
        XCTAssertEqual(restartedIdentity, recovered)
    }

    func testMetadataOnlyReplayValidatesInstalledKeyBeforeCleanup() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        let store = try fixture.store()
        let installed = try await store.importIdentity(fixture.material())
        let original = try XCTUnwrap(installed.publicKeyHex)
        fixture.metadata(publicKey: String(repeating: "ab", count: 32))
        do {
            _ = try await store.recover()
            XCTFail("Mismatched metadata cannot be discarded")
        } catch {
            XCTAssertEqual(error as? TeraIdentityStoreError, .custody("identity.inconsistent_state"))
        }
        XCTAssertNotNil(fixture.defaults.data(forKey: fixture.metadataKey))
        fixture.metadata(publicKey: original)
        let restarted = try fixture.store()
        let recovered = try await restarted.recover()
        XCTAssertEqual(recovered.publicKeyHex, original)
        XCTAssertNil(fixture.defaults.data(forKey: fixture.metadataKey))
    }

    func testPendingLegacyRecoveryRefusesStaleCreateAndImport() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        try fixture.legacy()
        let store = try fixture.store()
        for create in [true, false] {
            do {
                if create {
                  _ = try await store.create()
                } else {
                  _ = try await store.importIdentity(fixture.material())
                }
                XCTFail("Pending legacy identity must not be replaced")
            } catch {
                XCTAssertEqual(error as? TeraIdentityStoreError, .custody("identity.recovery_required"))
            }
        }
        let state = await store.snapshot()
        XCTAssertEqual(state.state, .absent)
        XCTAssertTrue(try fixture.secure.contains(fixture.legacyKey))
    }

    func testLostOrCorruptInstalledKeyNeverCreatesReplacement() async throws {
        for missing in [true, false] {
            let fixture = try IdentityRecoveryFixture()
            defer { fixture.remove() }
            let store = try fixture.store()
            let original = try await store.importIdentity(fixture.material())
            await store.lock()
            let key = RadrootsSecureStoreKey(namespace: "radroots_identity_v1", name: "active_secret_v1")
            if missing {
              try fixture.secure.delete(key)
            } else {
              try fixture.secure.put(Data(repeating: 0, count: 32), for: key, policy: .secureLocalSecret)
            }
            let restarted = try fixture.store()
            do {
                _ = try await restarted.unlock()
                XCTFail("Unavailable original key must not unlock")
            } catch {
                XCTAssertTrue(error is RadrootsIdentityCustodyError)
            }
            do {
                _ = try await restarted.create()
                XCTFail("Existing identity must not be silently replaced")
            } catch {
                XCTAssertTrue(error is RadrootsIdentityCustodyError)
            }
            let after = await restarted.snapshot()
            XCTAssertEqual(after.publicKeyHex, original.publicKeyHex)
            XCTAssertNil(after.signerGeneration)
            XCTAssertEqual(try fixture.secure.get(key), missing ? nil : Data(repeating: 0, count: 32))
        }
    }

    func testProtectedDataAndDeniedPresenceRetainInstalledKey() async throws {
        let fixture = try IdentityRecoveryFixture()
        defer { fixture.remove() }
        let label = "Protected garden key"
        let original = try await fixture.store().importIdentity(fixture.material(), label: label)
        let identityHandle = try XCTUnwrap(original.identityHandle)
        let publicKey = try XCTUnwrap(original.publicKeyHex)
        let protected = try fixture.store(protected: true)
        let state = try await protected.loadAndMigrate()
        let expectedProtected = TeraAppIdentity(
          state: .protectedDataUnavailable, identityHandle: identityHandle, publicKeyHex: publicKey,
          label: label, signerGeneration: nil, recoveryCode: "identity.protected_data_unavailable"
        )
        XCTAssertEqual(state, expectedProtected)
        let denied = try fixture.store(presence: RefusingIdentityPresence())
        do {
            _ = try await denied.unlock()
            XCTFail("Presence denial must not unlock")
        } catch {
            XCTAssertTrue(error is RadrootsIdentityCustodyError)
        }
        let after = await denied.snapshot()
        XCTAssertEqual(after.state, .locked)
        XCTAssertEqual(after.publicKeyHex, original.publicKeyHex)
    }

    @MainActor
    func testImportValidationAnnouncesOnlySafeGuidanceAndClearsInput() {
        var announcements: [String] = []
        var errorChanges: [String?] = []
        var submissions = 0
        let coordinator = TeraSecureIdentityImportField.Coordinator(
          announce: { announcements.append($0) }, errorChanged: { errorChanges.append($0) },
          submit: { _ in submissions += 1 }
        )
        let field = UITextField()
        let error = UILabel()
        coordinator.field = field
        coordinator.errorLabel = error
        field.text = "invalid-private-input-canary"
        coordinator.submitIdentity()
        XCTAssertEqual(field.text ?? "", "")
        XCTAssertEqual(announcements, ["Enter a valid Nostr secret key."])
        XCTAssertEqual(error.text, announcements.first)
        XCTAssertEqual(errorChanges, ["Enter a valid Nostr secret key."])
        XCTAssertEqual(submissions, 0)

        field.text = String(repeating: "01", count: 32)
        coordinator.submitIdentity()
        XCTAssertEqual(field.text ?? "", "")
        XCTAssertNil(error.text)
        XCTAssertEqual(errorChanges, ["Enter a valid Nostr secret key.", nil])
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(announcements.count, 1)
    }

    @MainActor
    func testImportTeardownClearsSecretAndRejectsLateSubmit() {
        var submissions = 0
        let coordinator = TeraSecureIdentityImportField.Coordinator { _ in submissions += 1 }
        let field = UITextField()
        field.text = String(repeating: "01", count: 32)
        field.delegate = coordinator
        let error = UILabel()
        error.text = "Validation failed"
        coordinator.field = field
        coordinator.errorLabel = error
        TeraSecureIdentityImportField.dismantleUIView(UIView(), coordinator: coordinator)
        coordinator.submitIdentity()
        XCTAssertEqual(field.text ?? "", "")
        XCTAssertNil(field.delegate)
        XCTAssertNil(error.text)
        XCTAssertNil(coordinator.field)
        XCTAssertEqual(submissions, 0)
    }
}

private struct IdentityRecoveryFixture {
    let secure = LegacyDeletionFaultStore()
    let metadataStore = InMemoryIdentityMetadataStore()
    let prefix = "tera.identity.recovery.\(UUID().uuidString.lowercased())"
    let defaults: UserDefaults
    let legacyKey = RadrootsSecureStoreKey(namespace: "nostr_identity", name: "selected_secret_hex")
    var metadataKey: String {
      "field_ios.identity.public_metadata.\(prefix)"
    }

    init() throws {
      defaults = try XCTUnwrap(UserDefaults(suiteName: prefix))
    }

    func remove() {
      defaults.removePersistentDomain(forName: prefix)
    }

    func material() throws -> RadrootsIdentitySecretMaterial {
        try RadrootsIdentitySecretMaterial(rawRepresentation: Data(repeating: 1, count: 32))
    }

    func legacy(publicKey: String? = nil) throws {
        try secure.put(Data(String(repeating: "01", count: 32).utf8), for: legacyKey, policy: .secureLocalSecret)
        if let publicKey {
          metadata(publicKey: publicKey)
        }
    }

    func metadata(publicKey: String, label: String? = nil) {
        var fields: [String: Any] = [
          "selectedIdentityId": "legacy", "publicKeyHex": publicKey,
          "publicKeyNpub": "legacy", "updatedAtUnix": 1,
        ]
        if let label {
            fields["label"] = label
        }
        defaults.set(try? JSONSerialization.data(withJSONObject: fields), forKey: metadataKey)
    }

    func store(
      presence: any RadrootsUserPresence = AllowingUserPresence(),
      protected: Bool = false
    ) throws -> TeraIdentityStore {
        let custody = try RadrootsIdentityCustody(
          configuration: RadrootsIdentityCustodyConfiguration(namespace: "radroots_identity_v1", secretPolicy: .secureLocalSecret),
          secureStore: secure, metadataStore: metadataStore, userPresence: presence,
          protectedData: RadrootsProtectedDataProvider { protected ? .unavailable : .available }
        )
        let suiteName = prefix
        let custodyDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return TeraIdentityStore(custody: custody, secureStore: secure, servicePrefix: suiteName, userDefaults: custodyDefaults)
    }
}

private final class LegacyDeletionFaultStore: RadrootsSecureStore, @unchecked Sendable {
    private let backing = InMemorySecureStore()
    private let lock = NSLock()
    private var fails = false
    var failLegacyDeletion: Bool {
        get { lock.withLock { fails } }
        set { lock.withLock { fails = newValue } }
    }

    func put(_ value: Data, for key: RadrootsSecureStoreKey, policy: RadrootsSecretAccessPolicy) throws {
        try backing.put(value, for: key, policy: policy)
    }

    func get(_ key: RadrootsSecureStoreKey) throws -> Data? {
      try backing.get(key)
    }

    func contains(_ key: RadrootsSecureStoreKey) throws -> Bool {
      try backing.contains(key)
    }

    func delete(_ key: RadrootsSecureStoreKey) throws {
        if key.namespace == "nostr_identity", failLegacyDeletion {
          throw TeraIdentityStoreError.unavailable
        }
        try backing.delete(key)
    }

    func deleteNamespace(_ namespace: String) throws {
      try backing.deleteNamespace(namespace)
    }
}

private struct RefusingIdentityPresence: RadrootsUserPresence {
    func currentStatus() async throws -> RadrootsUserPresenceStatus {
      .unavailable
    }

    func verify(_ request: RadrootsUserPresenceRequest) async throws -> RadrootsUserPresenceResult {
        RadrootsUserPresenceResult(policy: request.policy, verified: false)
    }
}
