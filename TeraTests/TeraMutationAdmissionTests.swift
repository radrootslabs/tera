import RadrootsKit
@testable import TeraApp
import XCTest

@MainActor
final class TeraMutationAdmissionTests: XCTestCase {
  func testUploadReservesBeforeDiscoveryAndKeepsOtherDraftsIndependent() async throws {
    let fixture = try BackgroundUploadFixture()
    let other = try BackgroundUploadFixture(draftID: String(repeating: "2", count: 32))
    defer { fixture.remove(); other.remove() }
    let transfer = BackgroundTransferHarness()
    let coordinator = fixture.coordinator(transfer: transfer)
    let pause = ResourceTestPause()
    await transfer.pauseDiscovery(pause)
    let job = fixture.job(revision: 2, operation: String(repeating: "a", count: 32))
    let owner = Task { try await coordinator.uploadInBackground(job: job, media: fixture.media) }
    await entered(pause)
    await assertBusy(coordinator, job: job, media: fixture.media)
    await assertBusy(
      coordinator,
      job: fixture.job(revision: 3, operation: String(repeating: "b", count: 32)),
      media: fixture.media
    )
    let independent = try await coordinator.uploadInBackground(
      job: other.job(revision: 2, operation: String(repeating: "c", count: 32)),
      media: other.media
    )
    XCTAssertEqual(independent.draftID, other.draftID)
    let discoveries = await transfer.discoveryCount
    XCTAssertEqual(discoveries, 2)
    await pause.resume.open()
    let receipt = try await owner.value
    XCTAssertEqual(receipt.draftID, fixture.draftID)
    let counts = await transfer.counts
    XCTAssertEqual(counts.enqueue, 2)
    XCTAssertEqual(counts.retry, 0)
  }

  func testRetryRetainsAdmissionAcrossTheNativeCallback() async throws {
    let fixture = try BackgroundUploadFixture()
    defer { fixture.remove() }
    let transfer = BackgroundTransferHarness()
    let coordinator = fixture.coordinator(transfer: transfer)
    let job = fixture.job(revision: 2, operation: String(repeating: "a", count: 32))
    try await transfer.seed(request: fixture.request(job: job), state: .interrupted)
    let pause = ResourceTestPause()
    await transfer.pauseRetry(pause)
    let owner = Task { try await coordinator.uploadInBackground(job: job, media: fixture.media) }
    await entered(pause)
    await assertBusy(coordinator, job: job, media: fixture.media)
    await pause.resume.open()
    _ = try await owner.value
    let counts = await transfer.counts
    XCTAssertEqual(counts.retry, 1)
    XCTAssertEqual(counts.enqueue, 0)
  }

  func testCancellationBeforeAdmissionDoesNotEnterNativeWorkOrRetainTheScope() async throws {
    let fixture = try BackgroundUploadFixture()
    defer { fixture.remove() }
    let transfer = BackgroundTransferHarness()
    let coordinator = fixture.coordinator(transfer: transfer)
    let job = fixture.job(revision: 2, operation: String(repeating: "a", count: 32))
    let queued = ResourceTestPause()
    let waiter = Task {
      await queued.wait()
      return try await coordinator.uploadInBackground(job: job, media: fixture.media)
    }
    await entered(queued)
    waiter.cancel()
    await queued.resume.open()
    do {
      _ = try await waiter.value
      XCTFail("A cancelled queued caller must not enter native work")
    } catch is CancellationError {}
    let discoveries = await transfer.discoveryCount
    XCTAssertEqual(discoveries, 0)
    _ = try await coordinator.uploadInBackground(job: job, media: fixture.media)
    let counts = await transfer.counts
    XCTAssertEqual(counts.enqueue, 1)
  }

  func testCancelledOwnerKeepsAdmissionUntilItsNativeWaitReturns() async throws {
    let fixture = try BackgroundUploadFixture()
    defer { fixture.remove() }
    let transfer = BackgroundTransferHarness()
    let coordinator = fixture.coordinator(transfer: transfer)
    let job = fixture.job(revision: 2, operation: String(repeating: "a", count: 32))
    let pause = ResourceTestPause()
    await transfer.pauseDiscovery(pause)
    let owner = Task { try await coordinator.uploadInBackground(job: job, media: fixture.media) }
    await entered(pause)
    owner.cancel()
    await assertBusy(coordinator, job: job, media: fixture.media)
    await pause.resume.open()
    do {
      _ = try await owner.value
      XCTFail("Expected cancellation before enqueue")
    } catch is CancellationError {}
    var counts = await transfer.counts
    XCTAssertEqual(counts.enqueue, 0)
    _ = try await coordinator.uploadInBackground(job: job, media: fixture.media)
    counts = await transfer.counts
    XCTAssertEqual(counts.enqueue, 1)
  }

  func testReentrantNativeCallbackCannotReadmitTheSameDraft() async throws {
    let fixture = try BackgroundUploadFixture()
    defer { fixture.remove() }
    let transfer = BackgroundTransferHarness()
    let coordinator = fixture.coordinator(transfer: transfer)
    let job = fixture.job(revision: 2, operation: String(repeating: "a", count: 32))
    let callback = expectation(description: "Reentrant callback returned")
    await transfer.onDiscovery {
      do {
        _ = try await coordinator.uploadInBackground(job: job, media: fixture.media)
        XCTFail("A callback must not acquire its caller's scope")
      } catch let failure as TeraRuntimeFailure {
        XCTAssertEqual(failure.code, "operation_in_progress")
      } catch {
        XCTFail("Unexpected reentrant failure")
      }
      callback.fulfill()
    }
    _ = try await coordinator.uploadInBackground(job: job, media: fixture.media)
    await fulfillment(of: [callback], timeout: 2)
    let counts = await transfer.counts
    XCTAssertEqual(counts.enqueue, 1)
    let discoveries = await transfer.discoveryCount
    XCTAssertEqual(discoveries, 1)
  }

  private func assertBusy(
    _ coordinator: TeraAddMediaCoordinator,
    job: TeraNativeUploadJob,
    media: TeraPreparedMedia
  ) async {
    do {
      _ = try await coordinator.uploadInBackground(job: job, media: media)
      XCTFail("Overlapping calls must preserve the admitted operation")
    } catch let failure as TeraRuntimeFailure {
      XCTAssertEqual(failure.code, "operation_in_progress")
      XCTAssertEqual(failure.category, "operation")
      XCTAssertTrue(failure.retryable)
      XCTAssertEqual(failure.recoveryActions, ["retry_operation_with_same_idempotency_key"])
    } catch {
      XCTFail("Unexpected admission failure")
    }
  }

  private func entered(_ pause: ResourceTestPause) async {
    let arrived = expectation(description: "Entered the explicit native pause")
    let observer = Task { await pause.entered.wait(); arrived.fulfill() }
    await fulfillment(of: [arrived], timeout: 2)
    await pause.entered.open()
    await observer.value
  }
}

extension TeraMutationAdmissionTests {
  @MainActor
  func testSettingsReloadPreservesAdmittedSaveAndRestartReceipt() async throws {
    let backend = SupportingBackend()
    let client = try await TeraSupportingStoreTests.startedClient(backend)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.load()
    store.mediaCacheMegabytes = 512
    let pause = ResourceTestPause()
    await backend.pauseSettingsReplacement(pause)

    let save = Task { await store.saveSettings() }
    await entered(pause)
    await store.load()
    XCTAssertTrue(store.isWorking)
    await pause.resume.open()

    let restartRequired = await save.value
    XCTAssertTrue(restartRequired)
    XCTAssertEqual(store.settings?.revision, 2)
    XCTAssertEqual(store.mediaCacheMegabytes, 512)
    let receipt = "Settings saved; required changes: runtime restart, outbox requeue, media cache refresh."
    XCTAssertEqual(store.message, receipt)
    await store.load()
    XCTAssertEqual(store.message, receipt)
    _ = try await client.stop()
  }

  @MainActor
  func testPassiveSettingsReadAndLateSaveStayFenced() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let writes = ResourceSettingsWrites()
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex, settingsWrites: writes)
    let client = TeraRuntimeClient { _ in await backend.start() }
    let initial = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    store.configure(snapshot: initial)
    await store.load()

    let staleRead = ResourceTestPause()
    await backend.pauseSettings(staleRead)
    let read = Task { await store.load() }
    await entered(staleRead)
    store.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7448", access: .readWrite)]
    let needsRestart = await store.saveSettings()
    XCTAssertTrue(needsRestart)
    await staleRead.resume.open()
    await read.value
    XCTAssertEqual(store.settings?.revision, 2)
    XCTAssertEqual(store.relays.first?.url, "ws://127.0.0.1:7448")
    XCTAssertEqual(store.settingsReceipt?.revision, 2)

    let replacement = ResourceTestPause()
    await writes.pauseNextReplacement(replacement)
    store.relays = [TeraRelayPreference(url: "ws://127.0.0.1:7449", access: .readWrite)]
    let save = Task { await store.saveSettings() }
    await entered(replacement)
    let other = ResourceTestBackend(publicKeyHex: String(repeating: "d", count: 64))
    await store.configure(snapshot: other.start().snapshot)
    await replacement.resume.open()
    let staleRestart = await save.value
    XCTAssertFalse(staleRestart)
    XCTAssertNil(store.settingsReceipt)
    XCTAssertNil(store.settings)
    let replacements = await writes.replacements
    XCTAssertEqual(replacements, 2)
    _ = try await client.stop()
  }

  @MainActor
  func testProfileCompletionSurvivesPassiveSettingsReload() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient { _ in await backend.start() }
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.load()
    store.profileName = "Farm profile"
    let pause = ResourceTestPause()
    await backend.pauseProfile(pause)
    let save = Task { await store.saveProfile() }
    await entered(pause)
    await store.load()
    await pause.resume.open()
    await save.value
    let status = try XCTUnwrap(store.profileStatus)
    await store.load()
    XCTAssertEqual(store.profileStatus, status)
    XCTAssertEqual(store.profileName, "Farm profile")
    XCTAssertEqual(store.message, "Profile update saved to the durable outbox.")
    _ = try await client.stop()
  }

  @MainActor
  func testFailedPassiveSettingsReadRestoresProfileReceiptAfterRetry() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient { _ in await backend.start() }
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.load()
    let baseline = try XCTUnwrap(store.profileEditor?.baseline)
    store.profileName = "Farm profile"
    await store.saveProfile()
    let status = try XCTUnwrap(store.profileStatus)
    let receipt = try XCTUnwrap(store.message)
    XCTAssertEqual(receipt, "Profile update saved to the durable outbox.")

    for _ in 0 ..< 2 {
      await backend.failNextSettingsRead()
      await store.load()
      XCTAssertEqual(store.failureCode, "fixture.settings_read_failed")
      XCTAssertNotEqual(store.message, receipt)
      XCTAssertEqual(store.profileEditor?.baseline, baseline)
    }
    await store.load()
    XCTAssertNil(store.failureCode)
    XCTAssertEqual(store.message, receipt)
    XCTAssertEqual(store.profileStatus, status)
    XCTAssertEqual(store.profileEditor?.baseline, baseline)
    XCTAssertEqual(store.profileName, "Farm profile")
    _ = try await client.stop()
  }

  @MainActor
  func testSupersededPassiveProfileReadPreservesAdmittedEditor() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient { _ in await backend.start() }
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.load()
    let editor = try XCTUnwrap(store.profileEditor)

    let pause = ResourceTestPause()
    await backend.pauseProfileRead(pause)
    let staleLoad = Task { await store.load() }
    await entered(pause)
    XCTAssertEqual(store.profileEditor, editor)
    await backend.failNextSettingsRead()
    await store.load()
    staleLoad.cancel()
    await pause.resume.open()
    await staleLoad.value

    XCTAssertEqual(store.failureCode, "fixture.settings_read_failed")
    XCTAssertEqual(store.profileEditor, editor)
    store.profileName = "Still based on the admitted editor"
    XCTAssertTrue(store.canSaveProfile)
    _ = try await client.stop()
  }

  @MainActor
  func testProfileAdmissionSurvivesStopUntilTheAdmittedCallReturns() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient(factory: { _ in await backend.start() })
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.reloadProfile()
    store.profileName = "Farm profile"
    let pause = ResourceTestPause()
    await backend.pauseProfile(pause)
    let owner = Task { await store.saveProfile() }
    await entered(pause)
    store.profileName = "A conflicting profile update"
    await store.saveProfile()
    store.stop()
    await store.saveProfile()
    var count = await backend.profileMutations
    XCTAssertEqual(count, 1)
    await pause.resume.open()
    await owner.value
    XCTAssertNil(store.profileStatus)
    await store.saveProfile()
    count = await backend.profileMutations
    XCTAssertEqual(count, 2)
    XCTAssertNotNil(store.profileStatus)
    _ = try await client.stop()
  }

  @MainActor
  func testProfileAdvanceRejectsConflictsAndCancelledQueuedCallers() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient(factory: { _ in await backend.start() })
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    await store.reloadProfile()
    store.profileName = "Farm profile"
    await store.saveProfile()
    let pause = ResourceTestPause()
    await backend.pauseProfile(pause)
    let owner = Task { await store.advanceProfile() }
    await entered(pause)
    await store.cancelProfile()
    await store.saveProfile()
    await pause.resume.open()
    await owner.value
    let queued = ResourceTestPause()
    let waiter = Task { await queued.wait(); await store.saveProfile() }
    await entered(queued)
    waiter.cancel()
    await queued.resume.open()
    await waiter.value
    let count = await backend.profileMutations
    XCTAssertEqual(count, 2)
    XCTAssertFalse(store.isWorking)
    _ = try await client.stop()
  }

  @MainActor
  func testStoppedProfileEditorLoadCannotInstallItsOldBaseline() async throws {
    let configuration = TeraRuntimeClientTests().makeConfiguration(generation: "41")
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex)
    let client = TeraRuntimeClient(factory: { _ in await backend.start() })
    _ = try await client.start(configuration: configuration)
    let store = TeraSettingsStore(runtimeClient: client)
    let pause = ResourceTestPause()
    await backend.pauseProfileRead(pause)
    let load = Task { await store.reloadProfile() }
    await entered(pause)
    store.stop()
    await pause.resume.open()
    await load.value
    XCTAssertNil(store.profileEditor)
    XCTAssertFalse(store.canSaveProfile)
    _ = try await client.stop()
  }
}
