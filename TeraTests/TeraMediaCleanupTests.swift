import Darwin
import Foundation
import RadrootsKit
@testable import TeraApp
import XCTest

final class TeraMediaCleanupTests: XCTestCase {
  func testInvalidRootCannotCreateAnAdmissionMarker() {
    for path in ["", "relative", "/tmp/../unknown", "/tmp/./unknown", "/"] {
      XCTAssertThrowsError(try TeraMediaProcessUse.admit(applicationSupportDirectory: path))
    }
  }

  func testProtectedDataLossDuringInventoryRetainsEveryFile() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    let availability = MediaCleanupAvailability()
    let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now, protectedData: { await availability.firstOnly() })
    XCTAssertEqual(result, .retained)
    XCTAssertTrue(fixture.exists(old))
  }

  func testFailedRuntimeCreationLeavesItsProcessProtectionInPlace() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    let configuration = TeraRuntimeLaunchConfiguration(
      applicationSupportDirectory: fixture.roots.dataRoot.path, publicKeyHex: "invalid",
      sourceGenerationHex: String(repeating: "04", count: 32), sourceGenerationCreatedAtUnixMilliseconds: 1_800_000_000_000,
      protectedData: .available, networkProfile: .publicNetwork, writableRelays: [], blossom: nil,
      app: TeraRuntimeAppMetadata(bundleIdentifier: "test.cleanup", version: "1", buildNumber: "1", buildSHA: nil),
      signerGeneration: "cleanup", signer: ComposerForbiddenSigner(), adoptBootstrapSettings: false
    )
    do {
      _ = try await TeraGeneratedRuntimeBackend.start(configuration: configuration)
      XCTFail("Invalid identity must fail runtime creation")
    } catch {}
    let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(result, .retained)
    XCTAssertTrue(fixture.exists(old))
  }

  func testLifecycleStartupFinishesCleanupBeforeRecordingNativeSessionUse() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: old.path)
    let buffer = TeraDiagnosticsBuffer()
    let coordinator = TeraLifecycleCoordinator(
      telemetry: buffer, buffer: buffer, fileAccess: RadrootsAppleFileAccess(roots: fixture.roots),
      background: (BackgroundTransferHarness(), "test.tera.cleanup.transfer")
    )
    async let first = coordinator.attachBackgroundEvents()
    async let second = coordinator.attachBackgroundEvents()
    let results = await (first, second)
    XCTAssertTrue(results.0)
    XCTAssertTrue(results.1)
    XCTAssertFalse(fixture.exists(old))
    XCTAssertTrue(fixture.exists(fixture.roots.dataRoot.appendingPathComponent("\(TeraMediaProcessUse.directory)/\(getpid())")))
    await TeraBackgroundEventRouter.shared.detachAndCompletePending()
  }
}

extension TeraMediaCleanupTests {
  @MainActor
  func testRestoredRegistrationWaitsForRetirementBeforeAcquiringTicket() async {
    let router = TeraBackgroundEventRouter()
    let retired = await router.attachmentTicket()
    let retirementEntered = expectation(description: "Protection loss is waiting before the router call")
    let release = ResourceTestGate()
    let notifications = TeraProtectedDataNotifications {
      retirementEntered.fulfill()
      await release.wait()
      await router.invalidatePendingAttachments()
    }
    let loss = notifications.record(false)
    await fulfillment(of: [retirementEntered], timeout: 3)
    let restoration = notifications.record(true)
    XCTAssertNotEqual(loss, restoration)
    XCTAssertEqual(notifications.notification, restoration)
    XCTAssertEqual(notifications.available, true)

    let submitted = expectation(description: "Restored registration requested")
    let stale = expectation(description: "Restored registration acquired the old ticket")
    stale.isInverted = true
    let registration = Task {
      submitted.fulfill()
      await notifications.waitForRetirement()
      let ticket = await router.attachmentTicket()
      if ticket == retired {
        stale.fulfill()
      }
      return ticket
    }
    await fulfillment(of: [submitted], timeout: 3)
    await fulfillment(of: [stale], timeout: 0.15)
    await release.open()
    let current = await registration.value
    XCTAssertNotEqual(current, retired)
    let attached = await router.attach(identifier: Self.registrationIdentifier, admission: current) { _, completion in completion() }
    XCTAssertTrue(attached)
    let completed = await expectRegistrationCallback("Restored registration still owns its callback", on: router)
    await fulfillment(of: [completed], timeout: 3)
    await router.detachAndCompletePending()
  }

  @MainActor
  func testRetiredRegistrationCannotDisplaceCurrentInFlightAttachment() async throws {
    let fixture = try StateFixture()
    defer { fixture.remove() }
    let router = TeraBackgroundEventRouter.shared
    await router.detachAndCompletePending()
    let retired = await router.attachmentTicket()
    await router.invalidatePendingAttachments()
    let current = await router.attachmentTicket()
    let transfer = BackgroundTransferHarness()
    let coordinator = backgroundCoordinator(for: fixture, identifier: Self.registrationIdentifier, transfer: transfer)
    let (entered, release) = await pauseRegistrationCallback("Current attachment entered its queued callback", on: transfer)
    let completed = await expectRegistrationCallback("Queued callback completed exactly once", on: router)
    let first = Task { await coordinator.attachBackgroundEvents(admission: current) }
    await fulfillment(of: [entered], timeout: 3)
    let refused = await coordinator.attachBackgroundEvents(admission: retired)
    XCTAssertFalse(refused)

    let joined = expectation(description: "Second waiter returned before the shared result")
    joined.isInverted = true
    let second = Task {
      let result = await coordinator.attachBackgroundEvents(admission: current)
      if result {
        joined.fulfill()
      }
      return result
    }
    await fulfillment(of: [joined], timeout: 0.15)
    await router.invalidatePendingAttachments()
    await release.open()
    let results = await (first.value, second.value)

    XCTAssertFalse(results.0)
    XCTAssertFalse(results.1)
    await fulfillment(of: [completed], timeout: 3)
    let retried = await coordinator.attachBackgroundEvents()
    XCTAssertTrue(retried)
    await router.detachAndCompletePending()
  }

  @MainActor
  func testProtectionRestorationInstallsCurrentAttachmentBeforeRetiredCallbackReturns() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let router = TeraBackgroundEventRouter.shared
    await router.detachAndCompletePending()
    let retired = await router.attachmentTicket()
    let transfer = BackgroundTransferHarness()
    let (entered, release) = await pauseRegistrationCallback("Original attachment entered its queued callback", on: transfer)
    let lossEntered = expectation(description: "Protection loss retired the original ticket")
    let releaseLoss = ResourceTestGate()
    let telemetry = DiagnosticSink { name in
      guard name == "ios.lifecycle.protected_data_unavailable" else { return }
      lossEntered.fulfill()
      await releaseLoss.wait()
    }
    let coordinator = backgroundCoordinator(
      for: fixture.state, identifier: Self.registrationIdentifier, transfer: transfer, telemetry: telemetry
    )
    let model = TeraAppModel(
      sessionStore: fixture.session, runtimeClient: fixture.client, lifecycleCoordinator: coordinator, environment: [:]
    )
    let oldCallback = await expectRegistrationCallback("Retired callback completed exactly once", on: router)
    let startup = Task { await model.start() }
    await fulfillment(of: [entered], timeout: 3)
    let loss = Task { await model.updateProtectedDataAvailability(false) }
    await fulfillment(of: [lossEntered], timeout: 3)
    let current = await router.attachmentTicket()
    XCTAssertNotEqual(retired, current)
    XCTAssertEqual(model.preparedProtectedDataAvailability, false)

    let restored = expectation(description: "Restoration completed while old registration waited")
    let restoration = Task {
      await model.updateProtectedDataAvailability(true)
      restored.fulfill()
    }
    await fulfillment(of: [restored], timeout: 3)
    XCTAssertEqual(model.preparedProtectedDataAvailability, true)
    let freshCallback = await expectRegistrationCallback("Current attachment completed a fresh callback", on: router)
    await fulfillment(of: [freshCallback], timeout: 3)
    await release.open()
    await releaseLoss.open()
    await startup.value
    await loss.value
    await restoration.value
    await fulfillment(of: [oldCallback], timeout: 3)
    guard case .running = model.phase else {
      await model.shutdown()
      return XCTFail("Expected the restored session to remain running")
    }
    await model.shutdown()
  }

  private static let registrationIdentifier = "dev.local.tera.test.registration"

  @MainActor
  private func pauseRegistrationCallback(
    _ description: String, on transfer: BackgroundTransferHarness
  ) async -> (XCTestExpectation, ResourceTestGate) {
    let entered = expectation(description: description)
    let release = ResourceTestGate()
    await transfer.onNextBackgroundEvent {
      entered.fulfill()
      await release.wait()
    }
    return (entered, release)
  }

  @MainActor
  private func expectRegistrationCallback(_ description: String, on router: TeraBackgroundEventRouter) async -> XCTestExpectation {
    let completed = expectation(description: description)
    completed.assertForOverFulfill = true
    await router.handle(identifier: Self.registrationIdentifier, completion: TeraCompletionOnce { completed.fulfill() })
    return completed
  }
}

extension TeraMediaCleanupTests {
  func testColdPassCollectsOldOrphansAndScratchButPreservesFreshOpaqueAndLeaseFiles() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    let fresh = try fixture.stage(String(repeating: "b", count: 64), old: false)
    let opaque = try fixture.stage("unknown")
    let scratch = try fixture.stage(".radroots_pending_12345678-1234-1234-1234-123456789abc")
    let lease = fixture.roots.dataRoot.appendingPathComponent("staged_blob_leases/lease")
    try FileManager.default.createDirectory(at: lease.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: lease)
    let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(result, .completed(removed: 2, exhaustedBudget: false))
    XCTAssertFalse(fixture.exists(old))
    XCTAssertFalse(fixture.exists(scratch))
    XCTAssertTrue(fixture.exists(fresh))
    XCTAssertTrue(fixture.exists(opaque))
    XCTAssertTrue(fixture.exists(lease))
  }

  func testProcessMarkerOutlivesDroppedAdmissionAndRetainsDetachedWork() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    do {
      let use = try TeraMediaProcessUse.admit(root: fixture.roots.dataRoot)
      XCTAssertNil(try RadrootsAppleFileMaintenance(root: fixture.roots.dataRoot).reserveMaintenance())
      withExtendedLifetime(use) {}
    }
    // The descriptor has gone, as in a failed factory or cancelled caller;
    // the live process marker still prevents destructive absence inference.
    let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(result, .retained)
    XCTAssertTrue(fixture.exists(old))
  }

  func testExclusivePassRejectsNewAdmissionBeforeAnyProcessMarkerIsWritten() throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let reservation = try XCTUnwrap(RadrootsAppleFileMaintenance(root: fixture.roots.dataRoot).reserveMaintenance())
    defer { withExtendedLifetime(reservation) {} }
    XCTAssertThrowsError(try TeraMediaProcessUse.admit(root: fixture.roots.dataRoot))
    XCTAssertFalse(fixture.exists(fixture.roots.dataRoot.appendingPathComponent(TeraMediaProcessUse.directory)))
  }

  func testOnlyDefinitelyAbsentWellFormedProcessMarkersCanBeRetired() throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let access = RadrootsAppleFileAccess(roots: fixture.roots)
    let file = RadrootsFileReference(scope: .data, relativePath: "\(TeraMediaProcessUse.directory)/123")
    try access.write(.inline(Data("tera.media.use.v1 123\n".utf8)), to: file)
    let reservation = try XCTUnwrap(RadrootsAppleFileMaintenance(root: fixture.roots.dataRoot).reserveMaintenance())
    defer { withExtendedLifetime(reservation) {} }
    var remaining = 64
    XCTAssertFalse(try TeraMediaProcessUse.hasNoLiveUsers(roots: fixture.roots, scan: reservation.openDirectory(relativePath: TeraMediaProcessUse.directory), remaining: &remaining, isAbsent: { _ in false }))
    remaining = 64
    XCTAssertTrue(try TeraMediaProcessUse.hasNoLiveUsers(roots: fixture.roots, scan: reservation.openDirectory(relativePath: TeraMediaProcessUse.directory), remaining: &remaining, isAbsent: { $0 == 123 }))
    try access.write(.inline(Data("unknown version".utf8)), to: file)
    remaining = 64
    XCTAssertFalse(try TeraMediaProcessUse.hasNoLiveUsers(roots: fixture.roots, scan: reservation.openDirectory(relativePath: TeraMediaProcessUse.directory), remaining: &remaining, isAbsent: { _ in true }))
  }

  func testActiveUploadAndUnverifiedOrCancelledNativeReceiptKeepTheirSharedSource() async throws {
    for state in [RadrootsBackgroundTransferState.running, .awaitingVerification, .cancelled, .completed] {
      let fixture = try MediaCleanupFixture()
      let upload = try BackgroundUploadFixture()
      defer { fixture.remove(); upload.remove() }
      let source = try fixture.stage(upload.media.sha256)
      let orphan = try fixture.stage(String(repeating: "e", count: 64))
      let request = try upload.request(job: upload.job(revision: 1, operation: String(repeating: "2", count: 32)))
      let snapshot = try RadrootsBackgroundTransferSnapshot(request: request, state: state)
      try await RadrootsAppleBackgroundTransferStore(roots: fixture.roots).saveSnapshot(snapshot)
      let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
      XCTAssertEqual(result, .completed(removed: 1, exhaustedBudget: false))
      XCTAssertTrue(fixture.exists(source))
      XCTAssertFalse(fixture.exists(orphan))
    }
  }

  func testUnknownTransferEvidenceAndBackupRootPreventCollection() async throws {
    for transfer in [false, true] {
      let fixture = try MediaCleanupFixture()
      defer { fixture.remove() }
      let old = try fixture.stage(String(repeating: "a", count: 64))
      if transfer {
        try RadrootsAppleFileAccess(roots: fixture.roots).write(.inline(Data("unknown".utf8)), to: RadrootsFileReference(scope: .data, relativePath: "background_transfers/transfers.json"))
      } else {
        try FileManager.default.createDirectory(at: fixture.roots.dataRoot.appendingPathComponent("backups"), withIntermediateDirectories: true)
      }
      let result = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
      XCTAssertEqual(result, .retained)
      XCTAssertTrue(fixture.exists(old))
    }
  }

  func testCancelledPassRetainsFilesAndFreshPassRebuildsProof() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    let old = try fixture.stage(String(repeating: "a", count: 64))
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    }
    let cancelled = await task.value
    XCTAssertEqual(cancelled, .retained)
    XCTAssertTrue(fixture.exists(old))
    let fresh = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(fresh, .completed(removed: 1, exhaustedBudget: false))
  }

  func testRemovalQuotaStopsBoundedlyAndNextPassReconcilesTheRemainder() async throws {
    let fixture = try MediaCleanupFixture()
    defer { fixture.remove() }
    for value in 1 ... 70 {
      _ = try fixture.stage(String(format: "%064x", value))
    }
    let first = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(first, .completed(removed: 64, exhaustedBudget: true))
    let second = await TeraMediaCleanup.run(roots: fixture.roots, now: fixture.now)
    XCTAssertEqual(second, .completed(removed: 6, exhaustedBudget: false))
  }
}

struct MediaCleanupFixture: Sendable {
  let root: URL
  let roots: RadrootsAppleFileRoots
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("tera-media-cleanup-\(UUID().uuidString)", isDirectory: true)
    roots = try TeraDurableMediaRoots.selectingStaging(in: RadrootsAppleFileRoots(
      appIdentifier: "test.tera.cleanup", dataRoot: root.appendingPathComponent("data", isDirectory: true),
      cacheRoot: root.appendingPathComponent("cache", isDirectory: true), temporaryRoot: root.appendingPathComponent("temporary", isDirectory: true)
    ))
    try FileManager.default.createDirectory(at: roots.stagedBlobsRoot, withIntermediateDirectories: true)
  }

  func stage(_ name: String, old: Bool = true) throws -> URL {
    let url = roots.stagedBlobsRoot.appendingPathComponent(name)
    try Data([1, 2, 3]).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: old ? now.addingTimeInterval(-8 * 86400) : now], ofItemAtPath: url.path)
    return url
  }

  func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}

private actor MediaCleanupAvailability {
  private var calls = 0
  func firstOnly() -> Bool {
    calls += 1
    return calls == 1
  }
}
