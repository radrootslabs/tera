@testable import TeraApp
import XCTest

final class TeraSupportingStoreTests: XCTestCase {
    @MainActor
    func testSearchRejectsOversizedRawAndExpandedQueriesWithoutTruncationOrDispatch() async throws {
        for query in [
          String(repeating: "x", count: 257),
          String(repeating: "é", count: 128) + "a",
          String(repeating: " ", count: 1_048_576) + "carrots",
          String(repeating: "x", count: 1_048_576),
          "   ", "\ncarrots", "carrots\0", String(repeating: "İ", count: 86),
        ] {
            let backend = SupportingBackend()
            let client = try await Self.startedClient(backend)
            let store = TeraSearchStore(runtimeClient: client)
            store.configure(context: Self.context(id: "farm"))
            store.updateQuery(query)
            XCTAssertEqual(store.query, query)
            await store.search()
            XCTAssertEqual(store.state, .idle)
            XCTAssertTrue(store.results.isEmpty)
            let request = await backend.lastSearchRequest()
            XCTAssertNil(request)
            _ = try await client.stop()
        }
    }

    @MainActor
    func testSearchAcceptsExactRawAndNormalizedByteBoundaries() async throws {
        for query in [
          String(repeating: "x", count: 256), String(repeating: "é", count: 128),
          String(repeating: "İ", count: 85) + "a",
        ] {
            let backend = SupportingBackend()
            let client = try await Self.startedClient(backend)
            let store = TeraSearchStore(runtimeClient: client)
            store.configure(context: Self.context(id: "farm"))
            store.updateQuery(query)
            await store.search()
            let request = await backend.lastSearchRequest()
            XCTAssertEqual(request?.query, query)
            XCTAssertEqual(store.state, .loaded)
            _ = try await client.stop()
        }
    }

    @MainActor
    func testSearchUsesCurrentContextDeduplicatesAndClearsEmptyQueries() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraSearchStore(
          runtimeClient: client,
          clock: .fixed(unixSeconds: 1_800_000_000)
        )
        store.configure(context: Self.context(id: "farm"))
        store.updateQuery(" carrots ")

        await store.search()

        XCTAssertEqual(store.state, .loaded)
        XCTAssertEqual(store.results.map(\.id), ["card", "profile"])
        let request = await backend.lastSearchRequest()
        XCTAssertEqual(request?.contextID, "farm")
        XCTAssertEqual(request?.query, "carrots")
        store.updateQuery("   ")
        XCTAssertEqual(store.state, .idle)
        XCTAssertTrue(store.results.isEmpty)
        _ = try await client.stop()
    }

    @MainActor
    func testSearchContextChangeFencesLateResults() async throws {
        let backend = SupportingBackend(searchDelayNanoseconds: 40_000_000)
        let client = try await Self.startedClient(backend)
        let store = TeraSearchStore(
          runtimeClient: client,
          clock: .fixed(unixSeconds: 1_800_000_000)
        )
        store.configure(context: Self.context(id: "first"))
        store.updateQuery("carrots")

        let search = Task { await store.search() }
        try await Task.sleep(nanoseconds: 2_000_000)
        store.configure(context: Self.context(id: "second"))
        await search.value

        XCTAssertTrue(store.results.isEmpty)
        XCTAssertEqual(store.state, .idle)
        _ = try await client.stop()
    }

    @MainActor
    func testMePreservesAdoptedProfileFieldsAndCurrentCards() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraMeStore(
          runtimeClient: client,
          clock: .fixed(unixSeconds: 1_800_000_000)
        )
        store.configure(context: Self.context(id: "farm"))

        await store.start()

        let snapshot = try XCTUnwrap(store.snapshot)
        XCTAssertEqual(snapshot.profile?.displayName, "Moss Farm")
        XCTAssertEqual(snapshot.profile?.about, "Local roots")
        XCTAssertEqual(snapshot.profile?.nip05, "moss@example.com")
        XCTAssertEqual(snapshot.profile?.website, "https://moss.example")
        XCTAssertEqual(snapshot.profile?.lightningAddress, "moss@example.com")
        XCTAssertEqual(snapshot.cards.map(\.id), ["card"])
        store.stop()
        _ = try await client.stop()
    }

    func testVisualIdentityIsStableAndKeyBound() {
        let first = TeraStableVisualIdentity(publicKeyHex: String(repeating: "a", count: 64))
        let repeated = TeraStableVisualIdentity(publicKeyHex: String(repeating: "a", count: 64))
        let second = TeraStableVisualIdentity(publicKeyHex: String(repeating: "b", count: 64))

        XCTAssertEqual(first, repeated)
        XCTAssertNotEqual(first.digestHex, second.digestHex)
        XCTAssertTrue((0 ..< 12).contains(first.paletteIndex))
    }

    @MainActor
    func testSettingsRoundTripUsesTypedRuntimeAndReportsReconfigurationEffects() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraSettingsStore(runtimeClient: client)

        await store.load()
        XCTAssertEqual(store.settings?.identity.identities.count, 1)
        store.networkEnvironment = .physicalDevice
        store.relays = [
          TeraRelayPreference(url: "wss://radroots.org/", access: .readWrite),
          TeraRelayPreference(url: "wss://read.example/", access: .readOnly),
        ]
        store.blossomPrimaryOrigin = "https://blossom.radroots.org"
        store.allowCellularUploads = false
        store.mediaCacheMegabytes = 512
        store.mediaCacheArtifacts = 2000

        let restartRequired = await store.saveSettings()

        XCTAssertTrue(restartRequired)
        XCTAssertEqual(store.settings?.revision, 2)
        XCTAssertEqual(store.settings?.relays.map(\.access), [.readWrite, .readOnly])
        XCTAssertEqual(store.settings?.mediaCacheBytes, 512 * 1_048_576)
        XCTAssertEqual(store.settings?.mediaCacheArtifacts, 2000)
        XCTAssertEqual(store.message, "Settings saved; required changes: runtime restart, outbox requeue, media cache refresh.")
        XCTAssertNil(store.failureCode)
        _ = try await client.stop()
    }

    @MainActor
    func testInvalidSettingsFailClosedWithoutReplacingLastAcceptedState() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraSettingsStore(runtimeClient: client)
        await store.load()
        store.relays = [TeraRelayPreference(url: "https://not-a-relay.example", access: .readWrite)]

        let restartRequired = await store.saveSettings()

        XCTAssertFalse(restartRequired)
        XCTAssertEqual(store.failureCode, "invalid_relay_endpoint")
        XCTAssertEqual(store.settings?.revision, 1)
        let revision = await backend.settingsRevision()
        XCTAssertEqual(revision, 1)
        _ = try await client.stop()
    }

    @MainActor
    func testProfileEditingUsesDurableTypedStatus() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraSettingsStore(runtimeClient: client)
        await store.load()
        XCTAssertTrue(store.profileBot)
        XCTAssertFalse(store.canSaveProfile)
        let baseline = store.profileEditor?.baseline
        store.profileDisplayName = "Moss Market"

        await store.saveProfile()
        XCTAssertEqual(store.profileStatus?.state, .queued)
        let edit = await backend.savedProfile
        XCTAssertEqual(edit?.baseline, baseline)
        XCTAssertEqual(edit?.displayName, .set("Moss Market"))
        XCTAssertEqual(edit?.name, .keep)
        XCTAssertEqual(edit?.about, .keep)
        XCTAssertEqual(edit?.nip05, .keep)
        XCTAssertEqual(edit?.bot, .keep)
        await store.advanceProfile()
        XCTAssertEqual(store.profileStatus?.state, .complete)
        XCTAssertEqual(store.profileStatus?.settlement?.deliverySatisfied, 1)
        _ = try await client.stop()
    }

    @MainActor
    func testErasingExistingProfileTextSendsAnExplicitClear() async throws {
        let backend = SupportingBackend()
        let client = try await Self.startedClient(backend)
        let store = TeraSettingsStore(runtimeClient: client)
        await store.load()
        XCTAssertEqual(store.profileAbout, "Local roots")
        store.profileAbout = ""
        await store.saveProfile()
        let edit = await backend.savedProfile
        XCTAssertEqual(edit?.about, .clear)
        XCTAssertEqual(edit?.displayName, .keep)
        _ = try await client.stop()
    }

    static func startedClient(_ backend: SupportingBackend) async throws -> TeraRuntimeClient {
        let client = TeraRuntimeClient { _ in
            await TeraRuntimeBackendStart(backend: backend, snapshot: backend.snapshotValue())
        }
        _ = try await client.start(configuration: configuration())
        return client
    }

    private static func configuration() -> TeraRuntimeLaunchConfiguration {
        TeraRuntimeLaunchConfiguration(
          applicationSupportDirectory: "/tmp/radroots-supporting-tests",
          publicKeyHex: String(repeating: "a", count: 64),
          sourceGenerationHex: String(repeating: "c", count: 64),
          sourceGenerationCreatedAtUnixMilliseconds: 1,
          protectedData: .available,
          networkProfile: .simulator,
          writableRelays: ["ws://127.0.0.1:7447"],
          blossom: TeraBlossomEndpointConfiguration(
            hostKind: .simulator,
            endpointAuthority: .loopbackDevelopment,
            primaryOrigin: "http://127.0.0.1:3000",
            fallbackOrigins: []
          ),
          app: TeraRuntimeAppMetadata(
            bundleIdentifier: "org.radroots.supporting-tests",
            version: "0.1.0-alpha",
            buildNumber: "1",
            buildSHA: nil
          ),
          signerGeneration: "supporting-tests",
          signer: SupportingSigner(),
          adoptBootstrapSettings: false
        )
    }

    private static func context(id: String) -> TeraLocalNetwork {
        TeraLocalNetwork(
          schemaVersion: 1,
          id: id,
          label: "Farm",
          relayURLs: ["ws://127.0.0.1:7447"],
          locality: "Metchosin",
          followedAuthors: [],
          generation: 1
        )
    }
}

extension TeraSupportingStoreTests {
    @MainActor
    func testStaleProfileAdvanceRefreshesRevisionBeforeCancellation() async throws {
        let backend = SupportingBackend(failProfileAdvanceAfterQueue: true)
        let client = try await Self.startedClient(backend)
        let store = TeraSettingsStore(runtimeClient: client)
        await store.load()
        store.profileDisplayName = "Before the new head"
        await store.saveProfile()
        XCTAssertEqual(store.profileStatus?.revision, 1)

        await store.advanceProfile()
        XCTAssertEqual(store.failureCode, "profile_baseline_changed")
        XCTAssertEqual(store.profileStatus?.state, .queued)
        XCTAssertEqual(store.profileStatus?.revision, 3)
        XCTAssertNil(store.profileEditor)

        await store.cancelProfile()
        let cancelledRevision = await backend.cancelledProfileRevision
        XCTAssertEqual(cancelledRevision, 3)
        XCTAssertEqual(store.profileStatus?.state, .cancelled)

        await store.reloadProfile()
        store.profileDisplayName = "After reloading"
        XCTAssertTrue(store.canSaveProfile)
        await store.saveProfile()
        let edit = await backend.savedProfile
        XCTAssertEqual(edit?.displayName, .set("After reloading"))
        _ = try await client.stop()
    }
}

private struct SupportingSigner: TeraRuntimeSigner {
    func availability() -> TeraRuntimeSignerAvailability {
        .ready
    }

    func sign(_: TeraRuntimeSigningRequest) -> TeraRuntimeSigningOutcome {
        .failed
    }
}
