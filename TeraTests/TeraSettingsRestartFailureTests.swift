import Foundation
@testable import TeraApp
import XCTest

extension TeraSessionResourceTests {
  @MainActor
  func testRetryReplacesUnappliedBackendAndRestoresSavedSettingsReceipt() async throws {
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

    let sourceGeneration = fixture.state.roots.dataRoot.appendingPathComponent("state/source_generation_v1.json")
    let source = try Data(contentsOf: sourceGeneration)
    try Data("invalid synthetic source generation".utf8).write(to: sourceGeneration, options: .atomic)
    model.saveSettings()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }

    assertSettingsRestartFailed(model)
    let beforeRetry = await writes.launches
    XCTAssertEqual(beforeRetry.count, 1)
    try source.write(to: sourceGeneration, options: .atomic)
    await model.retry()
    await assertSettingsRecovered(model, settings: settings, writes: writes)
  }

  @MainActor
  func testRetryReusesReplacedBackendAfterReconciliationFailureAndRestoresReceipt() async throws {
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

    await writes.failNextLaunchedBackendSettingsRead()
    model.saveSettings()
    await TeraScopeFixtures.eventually { !model.isSavingSettings }
    assertSettingsRestartFailed(model)
    let beforeRetry = await writes.launches
    XCTAssertEqual(beforeRetry.count, 2)
    await model.retry()
    await assertSettingsRecovered(model, settings: settings, writes: writes)
  }

  @MainActor
  private func assertSettingsRestartFailed(_ model: TeraAppModel) {
    guard case let .failed(failure) = model.phase else {
      return XCTFail("Expected the controlled restart failure before Retry")
    }
    XCTAssertEqual(failure.code, "ios.session.settings_reconfiguration_failed")
  }

  @MainActor
  private func assertSettingsRecovered(
    _ model: TeraAppModel, settings: TeraSettingsStore, writes: ResourceSettingsWrites
  ) async {
    guard case .running = model.phase else { return XCTFail("Expected a running reconciled backend after Retry") }
    await settings.load()
    XCTAssertEqual(settings.settings?.revision, 2)
    XCTAssertEqual(settings.settingsReceipt?.revision, 2)
    let launches = await writes.launches
    let replacements = await writes.replacements
    let shutdowns = await writes.shutdowns
    XCTAssertEqual(launches.count, 2)
    XCTAssertEqual(launches.first, launches.last)
    XCTAssertEqual(replacements, 1)
    XCTAssertEqual(shutdowns, 1)
    await model.stop()
  }
}
