import Foundation
@testable import TeraApp

actor ResourceTestGate {
  private var opened = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !opened else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    guard !opened else { return }
    opened = true
    let pending = waiters
    waiters.removeAll()
    for waiter in pending {
      waiter.resume()
    }
  }
}

struct ResourceTestPause: Sendable {
  let entered = ResourceTestGate()
  let resume = ResourceTestGate()

  func wait() async {
    await entered.open()
    await resume.wait()
  }
}

actor ResourceSettingsWrites {
  private(set) var launches: [TeraRuntimeLaunchConfiguration] = []
  private(set) var replacements = 0
  private(set) var shutdowns = 0
  private var saved: TeraMobileSettings?
  private var replacementPause: ResourceTestPause?
  private var launchPause: ResourceTestPause?
  private var readPause: ResourceTestPause?
  private var failSettingsReadAfterLaunch = false

  func pauseNextReplacement(_ pause: ResourceTestPause) {
    replacementPause = pause
  }

  func pauseNextLaunch(_ pause: ResourceTestPause) {
    launchPause = pause
  }

  func pauseNextRead(_ pause: ResourceTestPause) {
    readPause = pause
  }

  func failNextLaunchedBackendSettingsRead() {
    failSettingsReadAfterLaunch = true
  }

  func start(_ configuration: TeraRuntimeLaunchConfiguration) async -> TeraRuntimeBackendStart {
    launches.append(configuration)
    let pause = launchPause
    launchPause = nil
    await pause?.wait()
    let backend = ResourceTestBackend(publicKeyHex: configuration.publicKeyHex, settingsWrites: self)
    if failSettingsReadAfterLaunch {
      failSettingsReadAfterLaunch = false
      await backend.failNextSettingsRead()
    }
    return await backend.start()
  }

  func current(default initial: TeraMobileSettings) async -> TeraMobileSettings {
    let settings = saved ?? initial
    let pause = readPause
    readPause = nil
    await pause?.wait()
    return settings
  }

  func recordShutdown() {
    shutdowns += 1
  }

  func replace(_ input: TeraReplaceSettings, initial: TeraMobileSettings) async throws -> TeraSettingsTransition {
    let previous = saved ?? initial
    guard previous.revision == input.expectedRevision else {
      throw TeraRuntimeFailure.local(
        operation: "test.settings", code: "settings_revision_conflict", safeMessage: "Save is stale."
      )
    }
    let settings = previous.replacingFixtureFields(with: input)
    let restart = previous.relays != settings.relays
    saved = settings
    replacements += 1
    let pause = replacementPause
    replacementPause = nil
    await pause?.wait()
    return TeraSettingsTransition(
      settings: settings, runtimeRestartRequired: restart, outboxRequeueRequired: restart,
      mediaCacheInvalidationRequired: settings.mediaCacheBytes != previous.mediaCacheBytes
    )
  }
}

actor ResourceTestToken: TeraRuntimeSubscriptionToken {
  let cancelled = ResourceTestGate()
  private(set) var cancelCount = 0

  func cancel() async {
    cancelCount += 1
    await cancelled.open()
  }
}

actor ResourceTestBackend: TeraRuntimeBackend {
  let token = ResourceTestToken()
  let closed = ResourceTestGate()
  private(set) var shutdownCount = 0
  private let value: TeraRuntimeSnapshot
  private let settingsWrites: ResourceSettingsWrites?
  private var subscriptionPause: ResourceTestPause?
  private var snapshotPause: ResourceTestPause?
  private var settingsPause: ResourceTestPause?
  private var settingsReadFailure: TeraRuntimeFailure?
  private var profileReadPause: ResourceTestPause?
  private var profilePause: ResourceTestPause?
  private var shutdownPause: ResourceTestPause?
  private var shutdownFailure: TeraRuntimeFailure?
  private var shutdownCompleted = false
  private var removalPause: ResourceTestPause?
  private var removalFailureID: String?
  private(set) var preparedRemovals: [String] = []
  private(set) var profileMutations = 0
  private(set) var identityCommands = 0
  private var receive: (@Sendable (TeraRuntimeChange) async -> Void)?

  init(publicKeyHex: String, settingsWrites: ResourceSettingsWrites? = nil) {
    self.settingsWrites = settingsWrites
    value = TeraRuntimeSnapshot(
      identity: TeraRuntimeIdentity(publicKeyHex: publicKeyHex, hostSignerConfigured: true),
      relay: nil, blossomConfiguration: nil, blossomEvidence: nil,
      crateName: "tera_ffi", crateVersion: "0.1.0-alpha", isClosed: false
    )
  }

  func start() -> TeraRuntimeBackendStart {
    TeraRuntimeBackendStart(backend: self, snapshot: value)
  }

  func pauseSubscription(_ pause: ResourceTestPause) {
    subscriptionPause = pause
  }

  func pauseSnapshot(_ pause: ResourceTestPause) {
    snapshotPause = pause
  }

  func pauseSettings(_ pause: ResourceTestPause) {
    settingsPause = pause
  }

  func failNextSettingsRead() {
    settingsReadFailure = .local(
      operation: "test.settings.read", code: "fixture.settings_read_failed", safeMessage: "Synthetic read failure."
    )
  }

  func pauseShutdown(_ pause: ResourceTestPause) {
    shutdownPause = pause
  }

  func configureRemoval(pause: ResourceTestPause? = nil, failureID: String? = nil) {
    removalPause = pause
    removalFailureID = failureID
  }

  func prepareRetractionForKeyRemoval(_ request: TeraKeyRemovalRequest) async throws {
    let pause = removalPause
    removalPause = nil
    await pause?.wait()
    try Task.checkCancellation()
    if request.id == removalFailureID {
      throw unsupported()
    }
    preparedRemovals.append(request.id)
  }

  func failShutdownOnce(_ failure: TeraRuntimeFailure) {
    shutdownFailure = failure
  }

  func pauseProfile(_ pause: ResourceTestPause) {
    profilePause = pause
  }

  func pauseProfileRead(_ pause: ResourceTestPause) {
    profileReadPause = pause
  }

  func profileEditor() async -> TeraProfileEditor {
    let pause = profileReadPause
    profileReadPause = nil
    await pause?.wait()
    return TeraProfileEditor(
      baseline: TeraProfileBaseline(
        authorPublicKey: value.identity.publicKeyHex,
        sourceGeneration: String(repeating: "c", count: 64),
        sourceEpoch: 0,
        eventID: nil
      ),
      name: nil, displayName: nil, about: nil, nip05: nil, bot: nil
    )
  }

  func saveProfileEdit(input _: TeraProfileEditInput) async -> TeraProfileStatus {
    await profileMutation()
  }

  func advanceProfile(operationID _: String) async -> TeraProfileStatus {
    await profileMutation()
  }

  func cancelProfile(operationID _: String, expectedRevision _: UInt64) async -> TeraProfileStatus {
    await profileMutation()
  }

  private func profileMutation() async -> TeraProfileStatus {
    profileMutations += 1
    let pause = profilePause
    profilePause = nil
    await pause?.wait()
    return TeraProfileStatus(
      id: String(repeating: "a", count: 32), revision: UInt64(profileMutations),
      authorPublicKey: value.identity.publicKeyHex, state: .draft, deliveryID: nil,
      createdAtUnixMilliseconds: 1_800_000_000_000, updatedAtUnixMilliseconds: 1_800_000_000_000,
      settlement: nil
    )
  }

  func snapshot() async throws -> TeraRuntimeSnapshot {
    let pause = snapshotPause
    snapshotPause = nil
    await pause?.wait()
    guard shutdownCount == 0 else { throw unsupported() }
    return value
  }

  func todayPage(request _: TeraTodayPageRequest) throws -> TeraTodayPage {
    throw unsupported()
  }

  func refreshToday(
    context _: TeraLocalNetwork, nowUnixSeconds _: UInt64, update _: TeraTodayProjectionUpdate,
    backfillCursor _: String?
  ) throws -> TeraTodaySyncReceipt {
    throw unsupported()
  }

  func subscribe(
    bufferCapacity _: Int, receive: @escaping @Sendable (TeraRuntimeChange) async -> Void
  ) async -> any TeraRuntimeSubscriptionToken {
    self.receive = receive
    let pause = subscriptionPause
    subscriptionPause = nil
    await pause?.wait()
    return token
  }

  func emit(_ revision: UInt64) async {
    await receive?(TeraRuntimeChange(
      schemaVersion: 3,
      scope: TeraRuntimeChangeScope(publicKey: value.identity.publicKeyHex, sourceGeneration: value.identity.publicKeyHex, context: nil),
      epoch: String(repeating: "1", count: 32),
      revision: TeraProjectionRevision(rawValue: revision), delivery: .change, kind: .today, entityID: nil
    ))
  }

  func shutdown() async throws -> TeraRuntimeShutdownReceipt {
    shutdownCount += 1
    let pause = shutdownPause
    shutdownPause = nil
    await pause?.wait()
    if let failure = shutdownFailure {
      shutdownFailure = nil
      throw failure
    }
    let alreadyClosed = shutdownCompleted
    shutdownCompleted = true
    if !alreadyClosed {
      await settingsWrites?.recordShutdown()
    }
    await closed.open()
    return TeraRuntimeShutdownReceipt(state: "closed", alreadyClosed: alreadyClosed)
  }

  func mobileSettings() async throws -> TeraMobileSettings {
    if let failure = settingsReadFailure {
      settingsReadFailure = nil
      throw failure
    }
    let pause = settingsPause
    settingsPause = nil
    let settings = await currentSettings()
    await pause?.wait()
    return settings
  }

  func replaceMobileSettings(input: TeraReplaceSettings) async throws -> TeraSettingsTransition {
    guard let settingsWrites else { throw unsupported() }
    return try await settingsWrites.replace(input, initial: initialSettings())
  }

  func applyIdentityCommand(
    expectedRevision _: UInt64, command _: TeraIdentityCommand
  ) async -> TeraSettingsTransition {
    identityCommands += 1
    return await TeraSettingsTransition(
      settings: currentSettings(), runtimeRestartRequired: false,
      outboxRequeueRequired: false, mediaCacheInvalidationRequired: false
    )
  }

  private func currentSettings() async -> TeraMobileSettings {
    let initial = initialSettings()
    return await settingsWrites?.current(default: initial) ?? initial
  }

  private func initialSettings() -> TeraMobileSettings {
    TeraMobileSettings(
      revision: 1,
      identity: TeraSettingsIdentityState(
        identities: [TeraSettingsIdentity(id: "identity", publicKeyHex: value.identity.publicKeyHex)],
        activeIdentityID: "identity", lockState: .unlocked, pendingImportOperationID: nil
      ),
      networkEnvironment: .simulator,
      relays: [TeraRelayPreference(url: "ws://127.0.0.1:7447", access: .readWrite)],
      blossomAuthority: .loopbackDevelopment, blossomPrimaryOrigin: "http://127.0.0.1:3000",
      blossomFallbackOrigins: [], allowCellularDownloads: true,
      allowCellularUploads: true, allowBackgroundTransfers: true,
      mediaCacheBytes: 256 * 1_048_576, mediaCacheArtifacts: 1024
    )
  }

  private func unsupported() -> TeraRuntimeFailure {
    .local(operation: "test.resource", code: "test.unavailable", safeMessage: "Test operation unavailable")
  }
}
