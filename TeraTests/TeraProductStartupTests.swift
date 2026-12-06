import Dispatch
import Foundation
@testable import TeraApp
import XCTest

@MainActor
final class TeraProductStartupTests: XCTestCase {
  func testInjectedAndShellStartupNeverReadProductionFileRoots() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let probe = ProductionFileRootProbe()
    let unavailable: TeraProductionFileRoots = { _, _ in
      probe.record()
      throw TeraConfigurationError.persistenceFailed
    }

    let injected = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: .disabled(),
      productionFileRoots: unavailable, environment: [:]
    )
    await injected.start()
    guard case .running = injected.phase else { return XCTFail("Expected the injected session to start") }
    XCTAssertNotNil(injected.productStores)
    await injected.stop()

    let shell = TeraAppModel(productionFileRoots: unavailable, environment: ["TERA_IOS_UI_TEST_SHELL": "1"])
    await shell.resume()
    guard case .running = shell.phase else { return XCTFail("Expected the synthetic shell to run") }
    XCTAssertNil(shell.productStores)
    XCTAssertEqual(probe.mainThreadObservations, [])
  }

  func testDelayedProductionRootsLeaveMainActorResponsiveAndShutdownRejectsLateStartup() async throws {
    let state = try StateFixture()
    defer { state.remove() }
    let hold = DispatchSemaphore(value: 0)
    defer { hold.signal() }
    let entered = expectation(description: "Production roots provider entered")
    let probe = ProductionFileRootProbe()
    let roots = state.roots
    let model = TeraAppModel(productionFileRoots: { _, _ in
      probe.record()
      entered.fulfill()
      guard hold.wait(timeout: .now() + 5) == .success else { throw TeraConfigurationError.persistenceFailed }
      return roots
    }, environment: [:])
    let diagnostics = model.diagnosticsStore
    let startup = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    XCTAssertEqual(probe.mainThreadObservations, [false])
    XCTAssertEqual(model.phase, .starting)
    XCTAssertNil(model.productStores)
    let stopped = await model.shutdown()
    XCTAssertTrue(stopped)
    hold.signal()
    await startup.value

    XCTAssertEqual(model.phase, .stopped)
    XCTAssertNil(model.productStores)
    XCTAssertTrue(model.diagnosticsStore === diagnostics)
    XCTAssertEqual(probe.mainThreadObservations, [false])
  }

  func testCancelledStartupWaiterCannotInstallPreparedProductionServices() async throws {
    let state = try StateFixture()
    defer { state.remove() }
    let hold = DispatchSemaphore(value: 0)
    defer { hold.signal() }
    let entered = expectation(description: "Cancellable roots provider entered")
    let roots = state.roots
    let model = TeraAppModel(productionFileRoots: { _, _ in
      entered.fulfill()
      guard hold.wait(timeout: .now() + 5) == .success else { throw TeraConfigurationError.persistenceFailed }
      return roots
    }, environment: [:])
    let diagnostics = model.diagnosticsStore
    let startup = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    startup.cancel()
    hold.signal()
    await startup.value

    XCTAssertEqual(model.phase, .starting)
    XCTAssertNil(model.productStores)
    XCTAssertTrue(model.diagnosticsStore === diagnostics)
    await model.stop()
  }

  func testLocalAddIsEditableWhileTodayRefreshHasNotReturned() async throws {
    let fixture = try await StartupFixture()
    let refresh = await fixture.backend.pause(.refresh)
    fixture.stores.start()
    await refresh.entered.wait()
    await TeraScopeFixtures.eventually { fixture.stores.add.isProductReady }
    XCTAssertEqual(Set(fixture.stores.add.schemas.map(\.commandType)), Set(TeraAddCommandType.allCases))
    await TeraScopeFixtures.eventually { fixture.stores.add.drafts.first?.form?.content == "old" }
    XCTAssertEqual(fixture.stores.add.drafts.first?.form?.content, "old")
    XCTAssertEqual(fixture.stores.today.presentation.refresh, .refreshing)
    fixture.stores.add.updateForm(\.content, "Compose while refresh is held")
    XCTAssertTrue(fixture.stores.add.canSave)
    XCTAssertEqual(fixture.stores.add.form.content, "Compose while refresh is held")
    fixture.stores.suspend()
    await refresh.resume.open()
    try await fixture.close()
  }

  func testSuspendCancelsBothStartupReadsBeforeTheirBackendsReturn() async throws {
    let fixture = try await StartupFixture()
    let page = await fixture.backend.pause(.page)
    let drafts = await fixture.backend.pause(.drafts)
    let task = Task { await fixture.stores.resume() }
    await page.entered.wait()
    await drafts.entered.wait()
    let validated = fixture.stores.add.schemas
    XCTAssertEqual(validated.count, 5)
    fixture.stores.suspend()
    await task.value
    XCTAssertTrue(fixture.stores.today.cards.isEmpty)
    XCTAssertEqual(fixture.stores.add.schemas, validated)
    XCTAssertTrue(fixture.stores.add.drafts.isEmpty)
    XCTAssertTrue(fixture.stores.add.isProductReady)
    XCTAssertEqual(fixture.stores.today.observationState, .stopped)
    XCTAssertEqual(fixture.stores.add.observationState, .stopped)
    await page.resume.open()
    await drafts.resume.open()
    try await fixture.close()
    XCTAssertEqual(fixture.stores.add.schemas, validated)
    XCTAssertTrue(fixture.stores.add.drafts.isEmpty)
    XCTAssertTrue(fixture.stores.today.cards.isEmpty)
  }

  func testCanceledResumeStopsBothObserversAndCanStartAgain() async throws {
    let fixture = try await StartupFixture()
    let refresh = await fixture.backend.pause(.refresh)
    let drafts = await fixture.backend.pause(.drafts)
    let task = Task { await fixture.stores.resume() }
    await refresh.entered.wait()
    await drafts.entered.wait()
    task.cancel()
    await task.value
    XCTAssertEqual(fixture.stores.today.observationState, .stopped)
    XCTAssertEqual(fixture.stores.add.observationState, .stopped)
    XCTAssertTrue(fixture.stores.add.isProductReady, "Validated local editing remains available while optional reads are cancelled")
    await refresh.resume.open()
    await drafts.resume.open()
    await fixture.releaseObservers()
    await fixture.stores.resume()
    XCTAssertTrue(fixture.stores.add.isProductReady)
    XCTAssertEqual(fixture.stores.add.schemas.count, 5)
    try await fixture.close()
  }

  func testConcurrentStartsAndResumesKeepOneObserverPerStore() async throws {
    let fixture = try await StartupFixture()
    let refresh = await fixture.backend.pause(.refresh)
    let drafts = await fixture.backend.pause(.drafts)
    fixture.stores.start()
    fixture.stores.start()
    let first = Task { await fixture.stores.resume() }
    let second = Task { await fixture.stores.resume() }
    await refresh.entered.wait()
    await TeraScopeFixtures.eventually { fixture.stores.add.isProductReady }
    for observer in fixture.observers {
      await observer.entered.wait()
    }
    await drafts.entered.wait()
    let counts = await fixture.backend.counts
    XCTAssertEqual(counts[.subscribe], 2)
    XCTAssertEqual(counts[.refresh], 1)
    XCTAssertEqual(counts[.drafts], 1)
    await fixture.releaseObservers()
    await drafts.resume.open()
    await refresh.resume.open()
    await first.value
    await second.value
    let final = await fixture.backend.counts
    XCTAssertEqual(final[.subscribe], 2)
    XCTAssertEqual(final[.refresh], 1)
    try await fixture.close()
  }

  func testReconfigurationRejectsOldStartupAndKeepsTheReplacementOwned() async throws {
    for changed in [false, true] {
      try await assertReplacement(changed: changed)
    }
  }

  func testSuspendAndResumePreserveTheUnsentEditingForm() async throws {
    let fixture = try await StartupFixture()
    await fixture.releaseObservers()
    await fixture.stores.resume()
    fixture.stores.add.updateForm(\.content, "Unsent local editing")
    fixture.stores.suspend()
    await fixture.stores.resume()
    XCTAssertTrue(fixture.stores.add.isProductReady)
    XCTAssertEqual(fixture.stores.add.form.content, "Unsent local editing")
    try await fixture.close()
  }

  private func assertReplacement(changed: Bool) async throws {
    let fixture = try await StartupFixture()
    let oldRefresh = await fixture.backend.pause(.refresh)
    let oldDrafts = await fixture.backend.pause(.drafts)
    let old = Task { await fixture.stores.resume() }
    await oldRefresh.entered.wait()
    await oldDrafts.entered.wait()
    let snapshot = TeraScopeFixtures.snapshot(relay: changed ? "second" : "first")
    await fixture.backend.configure(snapshot)
    await fixture.backend.setDrafts([TeraScopeFixtures.draft("replacement", revision: 2)])
    fixture.stores.configure(snapshot: snapshot)
    let newRefresh = await fixture.backend.pause(.refresh)
    let current = Task { await fixture.stores.resume() }
    await newRefresh.entered.wait()
    await old.value
    await TeraScopeFixtures.eventually { fixture.stores.add.isProductReady }
    await TeraScopeFixtures.eventually { fixture.stores.add.drafts.first?.form?.content == "replacement" }
    XCTAssertEqual(fixture.stores.add.drafts.first?.form?.content, "replacement")
    XCTAssertEqual(fixture.stores.today.selectedContext?.relayURLs, snapshot.relay?.relays.map(\.url))
    fixture.stores.suspend()
    await current.value
    XCTAssertEqual(fixture.stores.today.observationState, .stopped)
    await oldRefresh.resume.open()
    await oldDrafts.resume.open()
    await newRefresh.resume.open()
    try await fixture.close()
    XCTAssertEqual(fixture.stores.add.drafts.first?.form?.content, "replacement")
  }
}

private final class ProductionFileRootProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var observations: [Bool] = []
  private var firstReturned = false

  var mainThreadObservations: [Bool] {
    lock.withLock { observations }
  }

  var firstHasReturned: Bool {
    lock.withLock { firstReturned }
  }

  @discardableResult
  func record() -> Int {
    lock.withLock {
      observations.append(Thread.isMainThread)
      return observations.count
    }
  }

  func markFirstReturned() {
    lock.withLock { firstReturned = true }
  }
}

extension TeraProductStartupTests {
  func testSupersedingStartupWaitsForCanceledWorkerAndInstallsOnlyItsOwnServices() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let roots = fixture.state.roots
    let hold = DispatchSemaphore(value: 0)
    defer { hold.signal() }
    let entered = expectation(description: "First file-root worker entered")
    let submitted = expectation(description: "Replacement startup requested")
    submitted.expectedFulfillmentCount = 2
    let overlap = expectation(description: "Replacement entered before the first provider returned")
    overlap.isInverted = true
    let probe = ProductionFileRootProbe()
    let model = TeraAppModel(runtimeClient: fixture.client, productionFileRoots: { _, _ in
      if probe.record() == 1 {
        entered.fulfill()
        guard hold.wait(timeout: .now() + 5) == .success else { throw TeraConfigurationError.persistenceFailed }
        probe.markFirstReturned()
      } else if !probe.firstHasReturned {
        overlap.fulfill()
      }
      return roots
    }, environment: [:])
    let initialDiagnostics = model.diagnosticsStore
    let first = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    await model.stop()
    let replacements = (0 ..< 2).map { _ in
      Task {
        submitted.fulfill()
        await model.start()
      }
    }
    await fulfillment(of: [submitted], timeout: 3)
    await fulfillment(of: [overlap], timeout: 0.15)
    XCTAssertEqual(probe.mainThreadObservations, [false])
    XCTAssertNil(model.productStores)
    XCTAssertTrue(model.diagnosticsStore === initialDiagnostics)
    hold.signal()
    await first.value
    for replacement in replacements {
      await replacement.value
    }

    XCTAssertEqual(probe.mainThreadObservations, [false, false])
    XCTAssertNotNil(model.productStores)
    XCTAssertFalse(model.diagnosticsStore === initialDiagnostics)
    await model.shutdown()
  }

  func testDelayedSessionInstallationUsesDeliveredProtectionState() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let roots = fixture.state.roots
    let hold = DispatchSemaphore(value: 0)
    defer { hold.signal() }
    let entered = expectation(description: "File-root preparation entered")
    let notificationEntered = expectation(description: "Protection notification reached telemetry")
    let releaseNotification = ResourceTestGate()
    let telemetry = DiagnosticSink { name in
      guard name == "ios.lifecycle.protected_data_unavailable" else { return }
      notificationEntered.fulfill()
      await releaseNotification.wait()
    }
    let coordinator = TeraLifecycleCoordinator(telemetry: telemetry, buffer: TeraDiagnosticsBuffer(), fileAccess: nil)
    let model = TeraAppModel(runtimeClient: fixture.client, lifecycleCoordinator: coordinator, productionFileRoots: { _, _ in
      entered.fulfill()
      guard hold.wait(timeout: .now() + 5) == .success else { throw TeraConfigurationError.persistenceFailed }
      return roots
    }, environment: [:])
    let startup = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    let notification = Task { await model.updateProtectedDataAvailability(false) }
    await fulfillment(of: [notificationEntered], timeout: 3)
    XCTAssertNil(model.preparedProtectedDataAvailability)
    hold.signal()
    await startup.value

    XCTAssertNotNil(model.productStores)
    XCTAssertEqual(model.preparedProtectedDataAvailability, false)
    await releaseNotification.open()
    await notification.value
    await model.shutdown()
  }
}

@MainActor
private struct StartupFixture {
  let backend: TeraScopeBackend
  let client: TeraRuntimeClient
  let stores: TeraProductStores
  let observers: [ResourceTestPause]

  init() async throws {
    backend = try TeraScopeBackend()
    client = try await TeraScopeFixtures.client(backend)
    stores = TeraProductStores(runtimeClient: client)
    stores.configure(snapshot: TeraScopeFixtures.snapshot())
    observers = await [backend.pause(.subscribe), backend.pause(.subscribe)]
  }

  func releaseObservers() async {
    for observer in observers {
      await observer.resume.open()
    }
  }

  func close() async throws {
    stores.stop()
    await releaseObservers()
    _ = try await client.stop()
  }
}
