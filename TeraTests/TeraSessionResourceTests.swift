import Foundation
import RadrootsKit
@testable import TeraApp
import XCTest

extension TeraSessionResourceTests {
  @MainActor
  func testSettingsOwnerRestartsEqualLaunchOnceAndRetainsReceipt() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled()
    )
    await model.start()
    let settings = try XCTUnwrap(model.productStores?.settings)
    await settings.load()

    for (revision, port) in [(UInt64(2), 7448), (3, 7449)] {
      let replacement = ResourceTestPause()
      let restart = ResourceTestPause()
      await writes.pauseNextReplacement(replacement)
      await writes.pauseNextLaunch(restart)
      settings.relays = [TeraRelayPreference(url: "ws://127.0.0.1:\(port)", access: .readWrite)]
      await saveFromCancelledView(model, waitingFor: replacement)
      await settings.load()
      model.saveSettings()
      await replacement.resume.open()
      await waitForSettingsPause(restart)
      XCTAssertEqual(model.phase, .starting)
      await restart.resume.open()
      await TeraScopeFixtures.eventually { !model.isSavingSettings }
      if case .running = model.phase {} else {
        XCTFail("Expected the restarted Settings runtime")
      }
      await settings.load()
      XCTAssertEqual(settings.settings?.revision, revision)
      XCTAssertEqual(settings.settingsReceipt?.revision, revision)
      XCTAssertTrue(settings.settingsReceipt?.message.contains("runtime restart") == true)
    }

    settings.mediaCacheMegabytes = 512
    model.saveSettings()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }
    await settings.load()
    XCTAssertEqual(settings.settingsReceipt?.revision, 4)
    XCTAssertEqual(settings.settingsReceipt?.message, "Settings saved; required changes: media cache refresh.")
    let launches = await writes.launches
    let replacements = await writes.replacements
    let shutdowns = await writes.shutdowns
    XCTAssertEqual(launches.count, 3)
    XCTAssertEqual(launches.first, launches.last)
    XCTAssertEqual(launches.dropFirst().first, launches.last)
    XCTAssertEqual(replacements, 3)
    XCTAssertEqual(shutdowns, 2)
    await model.stop()
  }

  @MainActor
  private func saveFromCancelledView(_ model: TeraAppModel, waitingFor replacement: ResourceTestPause) async {
    let viewLifetime = ResourceTestGate()
    let initiatingView = Task {
      model.saveSettings()
      await viewLifetime.wait()
    }
    await waitForSettingsPause(replacement)
    initiatingView.cancel()
    await viewLifetime.open()
    await initiatingView.value
    XCTAssertTrue(initiatingView.isCancelled)
  }

  @MainActor
  func testSettingsOwnerRetainsAcknowledgementAndRestartAcrossBackground() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled()
    )
    await model.start()
    let settings = try XCTUnwrap(model.productStores?.settings)
    await settings.load()
    settings.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7448", access: .readWrite)]
    let acknowledgement = ResourceTestPause()
    await writes.pauseNextReplacement(acknowledgement)
    model.saveSettings()
    await waitForSettingsPause(acknowledgement)
    await model.suspend()
    await acknowledgement.resume.open()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }

    let receipt = try XCTUnwrap(settings.settingsReceipt)
    XCTAssertEqual(receipt.revision, 2)
    let beforeResume = await writes.launches
    XCTAssertEqual(beforeResume.count, 1)

    let restart = ResourceTestPause()
    await writes.pauseNextLaunch(restart)
    await model.resume()
    await waitForSettingsPause(restart)
    XCTAssertEqual(model.phase, .starting)
    await model.suspend()
    await restart.resume.open()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }
    await model.resume()

    guard case .running = model.phase else { return XCTFail("Expected the acknowledged settings to be applied") }
    XCTAssertEqual(settings.settingsReceipt, receipt)
    let launches = await writes.launches
    let replacements = await writes.replacements
    let shutdowns = await writes.shutdowns
    XCTAssertEqual(launches.count, 2)
    XCTAssertEqual(launches.first, launches.last)
    XCTAssertEqual(replacements, 1)
    XCTAssertEqual(shutdowns, 1)
    await model.stop()
  }

  @MainActor
  func testSettingsOwnerFencesAReplacementAccountBeforeRestart() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled()
    )
    await model.start()
    let oldIdentity = await fixture.identity.snapshot()
    let settings = try XCTUnwrap(model.productStores?.settings)
    await settings.load()
    settings.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7448", access: .readWrite)]
    let acknowledgement = ResourceTestPause()
    await writes.pauseNextReplacement(acknowledgement)
    model.saveSettings()
    await waitForSettingsPause(acknowledgement)

    _ = try await fixture.identity.removeSigningKey(expected: oldIdentity)
    let newIdentity = try await fixture.identity.create()
    XCTAssertNotEqual(oldIdentity.publicKeyHex, newIdentity.publicKeyHex)
    await acknowledgement.resume.open()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }

    XCTAssertEqual(model.phase, .stopped)
    XCTAssertNil(settings.settingsReceipt)
    let launches = await writes.launches
    let shutdowns = await writes.shutdowns
    XCTAssertEqual(launches.count, 1)
    XCTAssertEqual(shutdowns, 1)
    let retained = await fixture.identity.snapshot()
    XCTAssertEqual(retained, newIdentity)
    await model.stop()
  }

  @MainActor
  func testSettingsOwnerFencesLateSaveAcrossStop() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled()
    )
    await model.start()
    let settings = try XCTUnwrap(model.productStores?.settings)
    await settings.load()
    settings.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7448", access: .readWrite)]
    let replacement = ResourceTestPause()
    await writes.pauseNextReplacement(replacement)
    model.saveSettings()
    await waitForSettingsPause(replacement)
    let stop = Task { await model.stop() }
    await TeraScopeFixtures.eventually { !settings.isWorking }
    await replacement.resume.open()
    await stop.value
    await TeraScopeFixtures.eventually { !model.isSavingSettings }
    XCTAssertNil(settings.settingsReceipt)
    XCTAssertEqual(model.phase, .stopped)
    let launches = await writes.launches
    let replacements = await writes.replacements
    XCTAssertEqual(launches.count, 1)
    XCTAssertEqual(replacements, 1)
  }

  @MainActor
  func testSettingsOwnerRefusesNewSaveWhileIdentityLockOwnsSession() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled()
    )
    await model.start()
    let settings = try XCTUnwrap(model.productStores?.settings)
    await settings.load()
    settings.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7448", access: .readWrite)]
    let lockRead = ResourceTestPause()
    await writes.pauseNextRead(lockRead)
    let lock = Task { await model.lockIdentity() }
    await waitForSettingsPause(lockRead)

    let replacement = ResourceTestPause()
    await writes.pauseNextReplacement(replacement)
    model.saveSettings()
    if model.isSavingSettings {
      await waitForSettingsPause(replacement)
    }
    XCTAssertFalse(model.isSavingSettings)
    await replacement.resume.open()
    await lockRead.resume.open()
    await lock.value

    let replacements = await writes.replacements
    XCTAssertEqual(replacements, 0)
    XCTAssertNil(settings.settingsReceipt)
    guard case .identityLocked = model.phase else { return XCTFail("Expected the identity lock to finish") }
    await model.stop()
  }

  @MainActor
  private func waitForSettingsPause(_ pause: ResourceTestPause) async {
    let reached = expectation(description: "Entered the Settings operation")
    let observer = Task { await pause.entered.wait(); reached.fulfill() }
    await fulfillment(of: [reached], timeout: 5)
    await pause.entered.open()
    await observer.value
  }
}

final class TeraSessionResourceTests: XCTestCase {
  @MainActor
  func testAppModelStartsBothProductStoresAfterSessionAuthorization() async throws {
    let fixture = try await Fixture()
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client,
      lifecycleCoordinator: .disabled()
    )
    let stores = try XCTUnwrap(model.productStores)
    XCTAssertEqual(stores.add.state, .idle)
    XCTAssertNil(stores.today.presentation.readFailure)
    await model.start()
    if case .running = model.phase {} else {
      XCTFail("The authorized session must run")
    }
    // This session fixture deliberately rejects product queries. Observing both
    // typed failures proves launch dispatched them without another resume event.
    await TeraScopeFixtures.eventually {
      if case .failed = stores.add.state {
        return stores.today.presentation.readFailure != nil
      }
      return false
    }
    await model.stop()
    XCTAssertEqual(stores.today.observationState, .stopped)
    XCTAssertEqual(stores.add.observationState, .stopped)
  }

  @MainActor
  func testAppModelDoesNotStartProductStoresBeforeIdentityAuthorization() async throws {
    let fixture = try await Fixture(createIdentity: false)
    defer { fixture.state.remove() }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client,
      lifecycleCoordinator: .disabled()
    )
    let stores = try XCTUnwrap(model.productStores)
    await model.start()
    XCTAssertEqual(model.phase, .identityRequired)
    XCTAssertEqual(stores.add.state, .idle)
    XCTAssertTrue(stores.add.schemas.isEmpty)
    XCTAssertTrue(stores.today.cards.isEmpty)
    XCTAssertNil(stores.today.presentation.readFailure)
    XCTAssertEqual(stores.today.observationState, .stopped)
    XCTAssertEqual(stores.add.observationState, .stopped)
    await model.stop()
  }

  func testStaleStartupSnapshotDoesNotStopNewSharedSession() async throws {
    let fixture = try await Fixture()
    defer { fixture.state.remove() }
    let initial = await fixture.session.start()
    guard case .running = initial else { return XCTFail("Initial session must run") }
    let pause = ResourceTestPause()
    await fixture.backend.pauseSnapshot(pause)
    let old = Task { await fixture.session.start() }
    await pause.entered.wait()
    let current = await fixture.session.start()
    guard case .running = current else { return XCTFail("New session must adopt the shared runtime") }
    let commands = await fixture.backend.identityCommands
    await pause.resume.open()
    _ = await old.value
    try await assertRunning(fixture, phase: current)
    let after = await fixture.backend.identityCommands
    XCTAssertEqual(after, commands, "Superseded reconciliation cannot issue identity commands in the live session")
    _ = await fixture.session.stop()
  }

  func testStaleIdentityReconciliationDoesNotStopNewSharedSession() async throws {
    let fixture = try await Fixture()
    defer { fixture.state.remove() }
    let pause = ResourceTestPause()
    await fixture.backend.pauseSettings(pause)
    let old = Task { await fixture.session.start() }
    await pause.entered.wait()
    let current = await fixture.session.start()
    guard case .running = current else { return XCTFail("New session must adopt the shared runtime") }
    let commands = await fixture.backend.identityCommands
    await pause.resume.open()
    _ = await old.value
    try await assertRunning(fixture, phase: current)
    let after = await fixture.backend.identityCommands
    XCTAssertEqual(after, commands, "Superseded reconciliation cannot issue identity commands in the live session")
    _ = await fixture.session.stop()
  }

  private func assertRunning(_ fixture: Fixture, phase: TeraSessionPhase) async throws {
    let observed = await fixture.session.currentPhase()
    let closes = await fixture.backend.shutdownCount
    let snapshot = try await fixture.client.snapshot()
    XCTAssertEqual(observed, phase)
    XCTAssertFalse(snapshot.isClosed)
    XCTAssertEqual(closes, 0)
  }

  struct Fixture {
    let state: StateFixture
    let identity: TeraIdentityStore
    let backend: ResourceTestBackend
    let client: TeraRuntimeClient
    let session: TeraSessionStore

    init(createIdentity: Bool = true, settingsWrites: ResourceSettingsWrites? = nil) async throws {
      state = try StateFixture()
      let secure = InMemorySecureStore()
      let custody = try RadrootsIdentityCustody(
        configuration: RadrootsIdentityCustodyConfiguration(
          namespace: "radroots_identity_v1", secretPolicy: .secureLocalSecret
        ),
        secureStore: secure, metadataStore: InMemoryIdentityMetadataStore(),
        userPresence: AllowingUserPresence()
      )
      identity = TeraIdentityStore(
        custody: custody, secureStore: secure,
        servicePrefix: "org.tera.tests.session.\(UUID().uuidString.lowercased())"
      )
      let publicKey: String
      if createIdentity {
        let created = try await identity.create()
        publicKey = try XCTUnwrap(created.publicKeyHex)
      } else {
        publicKey = String(repeating: "ab", count: 32)
      }
      let backend = ResourceTestBackend(publicKeyHex: publicKey)
      self.backend = backend
      let client = TeraRuntimeClient { configuration in
        if let settingsWrites {
          return await settingsWrites.start(configuration)
        }
        return await backend.start()
      }
      self.client = client
      session = TeraSessionStore(
        configurationStore: TeraConfigurationStore(bootstrap: state.bootstrap, roots: state.roots),
        identityStore: identity, runtimeClient: client, roots: state.roots,
        protectedData: TeraProtectedDataMonitor(available: true)
      )
    }
  }
}
