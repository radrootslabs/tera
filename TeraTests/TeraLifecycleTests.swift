import Foundation
import RadrootsKit
@testable import TeraApp
import XCTest

final class TeraLifecycleTests: XCTestCase {
  func testDiagnosticsRejectPreEpochAndSignedOverflowTimestamps() async throws {
    let buffer = TeraDiagnosticsBuffer()
    let preEpoch = try RadrootsTelemetryEvent(
      name: "ios.lifecycle.invalid_clock",
      occurredAt: Date(timeIntervalSince1970: -1)
    )
    await buffer.record(preEpoch)

    let overflow = Date(timeIntervalSince1970: TimeInterval(Int64.max) / 1000 + 1)
    XCTAssertThrowsError(try TeraClock.signedUnixMilliseconds(from: overflow)) { error in
      XCTAssertEqual(error as? TeraClockError, .overflow)
    }
    XCTAssertThrowsError(
      try RadrootsTelemetryEvent(name: "ios.lifecycle.invalid_clock", occurredAt: overflow)
    ) { error in
      XCTAssertEqual(error as? RadrootsTelemetryError, .invalidRequest)
    }

    let rejected = await buffer.records()
    XCTAssertTrue(rejected.isEmpty)

    for timestamp in [TimeInterval(0), TimeInterval(1.25)] {
      let event = try RadrootsTelemetryEvent(
        name: "ios.lifecycle.active",
        occurredAt: Date(timeIntervalSince1970: timestamp)
      )
      await buffer.record(event)
    }

    let records = await buffer.records()
    XCTAssertEqual(records.map(\.occurredAtUnixMilliseconds), [0, 1250])
  }

  func testBackgroundEventsCompleteExactlyOnceBeforeAndAfterAttachment() async {
    let router = TeraBackgroundEventRouter()
    let first = CompletionProbe()

    await router.handle(
      identifier: "org.radroots.tests.background.transfer",
      completion: TeraCompletionOnce { first.increment() }
    )
    XCTAssertEqual(first.value(), 0)

    let ticket = await router.attachmentTicket()
    await router.attach(identifier: "org.radroots.tests.background.transfer", admission: ticket) { _, completion in
      completion()
      completion()
    }
    XCTAssertEqual(first.value(), 1)

    let mismatched = CompletionProbe()
    await router.handle(
      identifier: "org.radroots.tests.background.other",
      completion: TeraCompletionOnce { mismatched.increment() }
    )
    XCTAssertEqual(mismatched.value(), 1)
  }

  func testBackgroundEventQueueIsBoundedAndShutdownCompletesPendingEvents() async {
    let router = TeraBackgroundEventRouter()
    let probes = (0 ..< 12).map { _ in CompletionProbe() }

    for probe in probes {
      await router.handle(
        identifier: "org.radroots.tests.background.transfer",
        completion: TeraCompletionOnce { probe.increment() }
      )
    }

    XCTAssertEqual(probes.filter { $0.value() == 1 }.count, 4)
    await router.detachAndCompletePending()
    XCTAssertTrue(probes.allSatisfy { $0.value() == 1 })
  }

  func testRetiredCallbackTicketCannotInstallOrConsumePendingEvents() async {
    let router = TeraBackgroundEventRouter()
    let identifier = "dev.local.tera.test.callback"
    let retiredTicket = await router.attachmentTicket()
    await router.detachAndCompletePending()
    let retired = CompletionProbe()
    let admitted = await router.attach(identifier: identifier, admission: retiredTicket) { _, completion in
      retired.increment()
      completion()
    }
    XCTAssertFalse(admitted)

    let pending = CompletionProbe()
    await router.handle(identifier: identifier, completion: TeraCompletionOnce { pending.increment() })
    XCTAssertEqual(pending.value(), 0)
    let currentTicket = await router.attachmentTicket()
    let current = CompletionProbe()
    let attached = await router.attach(identifier: identifier, admission: currentTicket) { _, completion in
      current.increment()
      completion()
    }
    XCTAssertTrue(attached)
    XCTAssertEqual(retired.value(), 0)
    XCTAssertEqual(current.value(), 1)
    XCTAssertEqual(pending.value(), 1)
    await router.detachAndCompletePending()
  }

  @MainActor
  func testResumeWaitingForBackgroundMaintenanceCannotRestartAfterShutdown() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let entered = expectation(description: "Application resume entered background maintenance")
    let release = ResourceTestGate()
    let coordinator = backgroundCoordinator(for: fixture.state) {
      entered.fulfill()
      await release.wait()
    }
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: coordinator, environment: [:]
    )
    let resume = Task { await model.resume() }
    await fulfillment(of: [entered], timeout: 3)
    let closed = await model.shutdown()
    XCTAssertTrue(closed)
    let marker = fixture.state.roots.dataRoot.appendingPathComponent(TeraMediaProcessUse.directory)
      .appendingPathComponent(String(getpid()))
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    await release.open()
    await resume.value

    XCTAssertEqual(model.phase, .stopped)
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    let runtime = await fixture.client.lifecycle()
    XCTAssertEqual(runtime, .stopped)
  }

  func testLifecycleBridgeRunsRegisteredShutdownOnlyOnce() async {
    let bridge = TeraLifecycleBridge()
    let shutdowns = CompletionProbe()
    await bridge.register { shutdowns.increment(); return true }

    await bridge.requestShutdown()
    await bridge.requestShutdown()

    XCTAssertEqual(shutdowns.value(), 1)
  }

  func testProtectedDataMonitorReflectsTransitions() {
    let monitor = TeraProtectedDataMonitor(available: false)
    XCTAssertFalse(monitor.isAvailable())

    monitor.update(available: true)

    XCTAssertTrue(monitor.isAvailable())
  }

  func testDiagnosticsAreBoundedAndExcludeSensitiveRuntimeValues() async throws {
    let roots = try makeRoots()
    defer { try? FileManager.default.removeItem(at: roots.dataRoot.deletingLastPathComponent()) }
    let coordinator = TeraLifecycleCoordinator.testing(roots: roots, capacity: 16)
    let secret = "nsec1diagnosticcanary"
    let privateKey = String(repeating: "ab", count: 32)
    let privatePath = "/Users/private/radroots/private.json"

    for index in 0 ..< 40 {
      await coordinator.record(
        "ios.lifecycle.test_event",
        fields: [
          "attempt": "\(index)",
          "content": secret,
          "private_key": privateKey,
          "source": privatePath,
        ]
      )
    }
    let export = try await coordinator.prepareDiagnostics(
      snapshot: makeSnapshot(privateKey: privateKey),
      appVersion: "0.1.0-alpha",
      appBuild: "1",
      phase: "running"
    )
    let data = try Data(contentsOf: export.fileURL)
    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let records = try XCTUnwrap(object["records"] as? [[String: Any]])

    XCTAssertEqual(object["schema"] as? String, "radroots.ios.diagnostics.v1")
    XCTAssertEqual(records.count, 16)
    XCTAssertLessThanOrEqual(data.count, 256 * 1024)
    XCTAssertTrue(text.contains("ios.diagnostics.redacted"))
    XCTAssertTrue(records.allSatisfy { ($0["fields"] as? [String: String])?.isEmpty == true })
    XCTAssertFalse(text.contains(secret))
    XCTAssertFalse(text.contains(privateKey))
    XCTAssertFalse(text.contains(privatePath))
    XCTAssertFalse(text.contains("password@example.test"))

    await coordinator.releaseDiagnostics(export)
    XCTAssertFalse(FileManager.default.fileExists(atPath: export.fileURL.path))
  }

  func testActualExportExcludesUntrustedMetadataAndOrdinaryPrivateContent() async throws {
    let roots = try makeRoots()
    defer { try? FileManager.default.removeItem(at: roots.dataRoot.deletingLastPathComponent()) }
    let coordinator = TeraLifecycleCoordinator.testing(roots: roots)
    let canary = "plain post at 49.123456,-123.987654 Bearer CANARY /Users/private/file"
    await coordinator.record("private_event", fields: ["value": canary, "phase": canary])
    let export = try await coordinator.prepareDiagnostics(
      snapshot: makeSnapshot(privateKey: String(repeating: "ab", count: 32), metadata: canary),
      appVersion: canary, appBuild: canary, phase: canary
    )
    let data = try Data(contentsOf: export.fileURL)
    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
    XCTAssertFalse(text.contains(canary))
    let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in ["appVersion", "appBuild", "runtimeCrate", "runtimeVersion", "runtimePhase", "relayProfile", "relayState"] {
      XCTAssertEqual(document[key] as? String, "unavailable", key)
    }
    XCTAssertLessThanOrEqual(data.count, 256 * 1024)
    await coordinator.releaseDiagnostics(export)
    XCTAssertFalse(FileManager.default.fileExists(atPath: export.fileURL.path))
  }

  private func makeRoots() throws -> RadrootsAppleFileRoots {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "radroots-ios-lifecycle-tests-\(UUID().uuidString)", isDirectory: true
      )
    return try RadrootsAppleFileRoots(
      appIdentifier: "org.radroots.tests",
      dataRoot: base.appendingPathComponent("data", isDirectory: true),
      cacheRoot: base.appendingPathComponent("cache", isDirectory: true),
      temporaryRoot: base.appendingPathComponent("temporary", isDirectory: true)
    )
  }

  private func makeSnapshot(privateKey: String, metadata: String? = nil) -> TeraRuntimeSnapshot {
    TeraRuntimeSnapshot(
      identity: TeraRuntimeIdentity(
        publicKeyHex: privateKey,
        hostSignerConfigured: true
      ),
      relay: TeraRelayStatus(
        profile: metadata ?? "simulator",
        state: metadata ?? "configured",
        readAvailability: "available",
        writeAvailability: "available",
        relays: [
          TeraRelayEndpointStatus(
            url: "wss://user:password@example.test",
            access: .readWrite,
            readState: "available",
            writeState: "available",
            readLastAttemptUnixMilliseconds: nil,
            writeLastAttemptUnixMilliseconds: nil,
            readNextAttemptUnixMilliseconds: nil,
            writeNextAttemptUnixMilliseconds: nil
          ),
        ]
      ),
      blossomConfiguration: nil,
      blossomEvidence: nil,
      crateName: metadata ?? "tera_ffi",
      crateVersion: metadata ?? "0.1.0-alpha",
      isClosed: false
    )
  }
}

extension TeraLifecycleTests {
  @MainActor
  func testCoalescedResumeCannotStartAfterShutdownRetiresTheOldOperation() async throws {
    let writes = ResourceSettingsWrites()
    let fixture = try await TeraSessionResourceTests.Fixture(settingsWrites: writes)
    defer { fixture.state.remove() }
    let entered = expectation(description: "Successful startup reached telemetry")
    let release = ResourceTestGate()
    let completed = CompletionProbe()
    let telemetry = DiagnosticSink { name in
      guard name == "ios.lifecycle.operation_completed" else { return }
      completed.increment()
      if completed.value() == 1 {
        entered.fulfill()
        await release.wait()
      }
    }
    let coordinator = TeraLifecycleCoordinator(telemetry: telemetry, buffer: TeraDiagnosticsBuffer(), fileAccess: nil)
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: coordinator, environment: [:]
    )
    let first = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    await model.resume()
    let closed = await model.shutdown()
    XCTAssertTrue(closed)
    await release.open()
    await first.value

    XCTAssertEqual(model.phase, .stopped)
    let runtime = await fixture.client.lifecycle()
    XCTAssertEqual(runtime, .stopped)
    let launches = await writes.launches
    XCTAssertEqual(launches.count, 1)
  }

  func testConcurrentBackgroundRegistrationSharesRefusalAndCanRetry() async throws {
    let state = try StateFixture()
    defer { state.remove() }
    let manager = FileManager.default
    try manager.createDirectory(at: state.roots.dataRoot, withIntermediateDirectories: true)
    let location = state.roots.dataRoot.appendingPathComponent(TeraMediaProcessUse.directory)
    try Data("occupied fixture path".utf8).write(to: location)

    let coordinator = backgroundCoordinator(for: state) {}
    let router = TeraBackgroundEventRouter.shared
    let ticket = await router.attachmentTicket()
    async let first = coordinator.attachBackgroundEvents(admission: ticket)
    async let second = coordinator.attachBackgroundEvents(admission: ticket)
    let refused = await (first, second)
    XCTAssertFalse(refused.0)
    XCTAssertFalse(refused.1)

    try manager.removeItem(at: location)
    let retried = await coordinator.attachBackgroundEvents(admission: ticket)
    XCTAssertTrue(retried)
    XCTAssertTrue(manager.fileExists(atPath: location.appendingPathComponent(String(getpid())).path))
    await router.detachAndCompletePending()
  }

  @MainActor
  func testDelayedProtectedDataNotificationCannotRestartAfterShutdown() async throws {
    for available in [true, false] {
      try await assertDelayedNotificationCannotRestart(available)
    }
  }

  @MainActor
  private func assertDelayedNotificationCannotRestart(_ available: Bool) async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let entered = expectation(description: "Protection notification reached telemetry")
    let release = ResourceTestGate()
    let expected = available ? "ios.lifecycle.protected_data_available" : "ios.lifecycle.protected_data_unavailable"
    let telemetry = DiagnosticSink { name in
      guard name == expected else { return }
      entered.fulfill()
      await release.wait()
    }
    let coordinator = TeraLifecycleCoordinator(telemetry: telemetry, buffer: TeraDiagnosticsBuffer(), fileAccess: nil)
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: coordinator, environment: [:]
    )
    await model.start()
    guard case .running = model.phase else { return XCTFail("Expected the fixture session to run") }
    let notification = Task { await model.updateProtectedDataAvailability(available) }
    await fulfillment(of: [entered], timeout: 3)
    XCTAssertEqual(model.preparedProtectedDataAvailability, available)
    let closed = await model.shutdown()
    XCTAssertTrue(closed)
    await release.open()
    await notification.value

    XCTAssertEqual(model.phase, .stopped)
    let runtime = await fixture.client.lifecycle()
    XCTAssertEqual(runtime, .stopped)
  }
}

func backgroundCoordinator(
  for state: StateFixture,
  identifier: String = "dev.local.tera.test.lifecycle",
  transfer: BackgroundTransferHarness = BackgroundTransferHarness(),
  telemetry: DiagnosticSink? = nil,
  maintenance: @escaping @Sendable () async -> Void = {}
) -> TeraLifecycleCoordinator {
  let buffer = TeraDiagnosticsBuffer()
  return TeraLifecycleCoordinator(
    telemetry: {
      if let telemetry {
        return telemetry
      }
      return buffer
    }(),
    buffer: buffer, fileAccess: RadrootsAppleFileAccess(roots: state.roots),
    background: (transfer, identifier), startupMaintenance: { _ in await maintenance() }
  )
}

private final class CompletionProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func increment() {
    lock.withLock { count += 1 }
  }

  func value() -> Int {
    lock.withLock { count }
  }
}
