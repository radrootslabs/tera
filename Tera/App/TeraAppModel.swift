import Foundation
import RadrootsKit

@MainActor
final class TeraAppModel: ObservableObject {
  typealias Phase = TeraSessionPhase
  private typealias SettingsRestart = (author: String, receipt: TeraSettingsSaveReceipt)

  @Published private(set) var phase: Phase = .starting
  @Published private(set) var isSavingSettings = false
  @Published private(set) var productStores: TeraProductStores?
  @Published private(set) var diagnosticsStore: TeraDiagnosticsStore

  private var sessionStore: TeraSessionStore?
  private var lifecycleCoordinator: TeraLifecycleCoordinator
  private let startupPreparation: TeraStartupPreparation?
  private let startupRuntimeClient: TeraRuntimeClient?
  private var generation = TeraSessionGeneration.initial
  private var lifecycleRegistered = false
  private var sessionOperationsInFlight = 0
  private var resumePending = false
  private var isSuspended = false
  private var isShuttingDown = false
  private let protectionNotifications = TeraProtectedDataNotifications()
  private var settingsRestart: SettingsRestart?
  private var settingsRestartGeneration: TeraSessionGeneration?
  private var settingsSaveTask: Task<Void, Never>? {
    didSet { isSavingSettings = settingsSaveTask != nil }
  }

  private let isShellUITest: Bool

  init(
    sessionStore: TeraSessionStore? = nil,
    runtimeClient: TeraRuntimeClient? = nil,
    lifecycleCoordinator: TeraLifecycleCoordinator? = nil,
    productionFileRoots: @escaping TeraProductionFileRoots = TeraRemoteQualificationEnvironment.applicationFileRoots,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    let lifecycleCoordinator = lifecycleCoordinator ?? .disabled()
    self.lifecycleCoordinator = lifecycleCoordinator
    diagnosticsStore = TeraDiagnosticsStore(coordinator: lifecycleCoordinator)
    startupRuntimeClient = runtimeClient
    #if DEBUG
      if environment["TERA_IOS_UI_TEST_SHELL"] == "1" {
        startupPreparation = nil
        isShellUITest = true
        phase = .running(.shellUITest)
        return
      }
    #endif
    isShellUITest = false
    if let sessionStore {
      self.sessionStore = sessionStore
      productStores = runtimeClient.map { TeraProductStores(runtimeClient: $0) }
      startupPreparation = nil
    } else {
      startupPreparation = TeraStartupPreparation(bundle: .main, fileRoots: productionFileRoots)
    }
  }

  deinit {
    settingsSaveTask?.cancel()
  }

  func start() async {
    let requested = generation
    guard await prepareStartup(), generation == requested else { return }
    await ensureLifecycleRegistration()
    await lifecycleCoordinator.record("ios.lifecycle.start_requested")
    guard generation == requested, !isSuspended, !Task.isCancelled else { return }
    if case .running = phase, settingsRestart != nil || settingsSaveTask != nil {
      return
    }
    guard settingsRestart == nil || (!isSuspended && sessionOperationsInFlight == 0) else { return }
    await run(name: "start", showsStarting: true, preservingSettings: settingsRestart) { store in await store.start() }
  }

  func retry() async {
    await start()
  }

  func createIdentity() async {
    await run(name: "identity_create", showsStarting: true) { store in
      await store.createIdentity()
    }
  }

  func importIdentity(_ material: RadrootsIdentitySecretMaterial) async {
    await run(name: "identity_import", showsStarting: true) { store in
      await store.importIdentity(material)
    }
  }

  func lockIdentity() async {
    await run(name: "identity_lock") { store in await store.lockIdentity() }
  }

  func unlockIdentity() async {
    await run(name: "identity_unlock", showsStarting: true) { store in
      await store.unlockIdentity()
    }
  }

  func recoverIdentity() async {
    await run(name: "identity_recover", showsStarting: true) { store in
      await store.recoverIdentity()
    }
  }

  func stop() async {
    resumePending = false
    startupPreparation?.cancel()
    guard sessionStore != nil || isShellUITest else {
      generation = generation.invalidated()
      phase = .stopped
      return
    }
    await run(name: "stop") { store in await store.stop() }
  }

  func updateProtectedDataAvailability(_ available: Bool) async {
    let requested = generation
    let notification = protectionNotifications.record(available)
    sessionStore?.protectedData.update(available: available)
    if !available {
      lifecycleRegistered = false
      await protectionNotifications.waitForRetirement()
    }
    guard protectionNotifications.notification == notification else { return }
    await lifecycleCoordinator.record(
      available
        ? "ios.lifecycle.protected_data_available"
        : "ios.lifecycle.protected_data_unavailable"
    )
    guard ownsProtectedDataNotification(notification, generation: requested) else { return }
    if !available {
      let custodyObservation = diagnosticsStore.observeCustodyProtectionLoss { [weak self] in
        guard let self else { return false }
        return isSuspended && !isShuttingDown && protectionNotifications.notification == notification
      }
      await stop()
      await custodyObservation?.value
      guard ownsProtectedDataNotification(notification, generation: requested.invalidated()) else { return }
    }
    await start()
  }

  private func ownsProtectedDataNotification(_ notification: UUID, generation requested: TeraSessionGeneration) -> Bool {
    protectionNotifications.notification == notification && generation == requested && !isShuttingDown && !Task.isCancelled
  }

  private func run(
    name: String,
    showsStarting: Bool = false,
    retainsCompletedEffect: Bool = false,
    preservingSettings: SettingsRestart? = nil,
    _ operation: @escaping @Sendable (TeraSessionStore) async -> Phase
  ) async {
    guard !isShellUITest else { return }
    if preservingSettings == nil {
      settingsRestart = nil
      settingsSaveTask?.cancel()
    }
    productStores?.stop()
    sessionOperationsInFlight += 1
    generation = generation.invalidated()
    let requestedGeneration = generation
    settingsRestartGeneration = preservingSettings == nil ? nil : requestedGeneration
    if showsStarting {
      phase = .starting
    }
    guard let sessionStore else {
      phase = .failed(
        .local(
          operation: "app.bootstrap",
          code: "ios.app.bootstrap_failed",
          safeMessage: "Tera could not start."
        )
      )
      await lifecycleCoordinator.record(
        "ios.lifecycle.operation_failed",
        level: .error,
        fields: ["operation": name, "code": "bootstrap_failed"]
      )
      await finishSessionOperation()
      return
    }
    let result = await operation(sessionStore)
    if generation == requestedGeneration {
      settingsRestartGeneration = nil
    }
    guard generation == requestedGeneration, generation.isActive,
          retainsCompletedEffect || !Task.isCancelled
    else {
      await finishSessionOperation()
      return
    }
    await presentSession(result, store: sessionStore, preservingSettings: preservingSettings)
    await lifecycleCoordinator.record(
      "ios.lifecycle.operation_completed",
      level: Self.isFailure(result) ? .warning : .info,
      fields: ["operation": name, "phase": result.telemetryCode]
    )
    await finishSessionOperation()
  }

  private func presentSession(
    _ result: Phase, store: TeraSessionStore, preservingSettings: SettingsRestart?
  ) async {
    if case let .running(snapshot) = result {
      productStores?.configure(snapshot: snapshot, preservingSettings: preservingSettings)
    }
    phase = result
    settingsRestart = Self.isFailure(result) ? settingsRestart : nil
    if isSuspended {
      await store.suspend()
    } else if case .running = result {
      productStores?.start()
    }
  }

  private func finishSessionOperation() async {
    sessionOperationsInFlight -= 1
    guard sessionOperationsInFlight == 0, resumePending, !isShuttingDown else { return }
    resumePending = false
    await resume()
  }

  private static func isFailure(_ phase: Phase) -> Bool {
    if case .failed = phase {
      return true
    }
    return false
  }
}

extension TeraAppModel {
  #if DEBUG
    var preparedProtectedDataAvailability: Bool? {
      sessionStore?.protectedData.isAvailable()
    }
  #endif

  private func prepareStartup() async -> Bool {
    guard !isSuspended, !isShuttingDown, !Task.isCancelled else { return false }
    guard sessionStore == nil, let startupPreparation else { return true }
    let requested = generation
    await startupPreparation.resolve { result in
      guard sessionStore == nil, generation == requested, !isSuspended else { return false }
      do {
        let prepared = try result.get()
        let runtimeClient = startupRuntimeClient ?? .production()
        sessionStore = try .production(
          prepared, runtimeClient: runtimeClient, lastProtectedDataAvailability: protectionNotifications.available
        )
        lifecycleCoordinator = prepared.lifecycle
        diagnosticsStore = TeraDiagnosticsStore(coordinator: prepared.lifecycle)
        productStores = TeraProductStores(runtimeClient: runtimeClient, addMedia: prepared.media)
        return true
      } catch {
        phase = .failed(.local(
          operation: "app.bootstrap", code: "ios.app.configuration_invalid",
          safeMessage: TeraUserMessages.text(for: error, fallback: .configurationInvalid)
        ))
        return false
      }
    }
    return sessionStore != nil && generation == requested && !Task.isCancelled
  }
}

extension TeraAppModel {
  func applyConfigurationReconfiguration() async {
    await run(name: "configuration_reconfigure", showsStarting: true) { store in
      await store.applyConfigurationReconfiguration()
    }
  }

  func saveSettings() {
    guard !isSuspended, sessionOperationsInFlight == 0, settingsRestart == nil,
          let settings = productStores?.settings,
          case let .running(snapshot) = phase, generation.isActive else { return }
    let author = snapshot.identity.publicKeyHex
    runSettingsWork { model in
      guard !model.isSuspended, await settings.saveSettings(), !Task.isCancelled,
            let receipt = settings.settingsReceipt else { return }
      model.settingsRestart = (author, receipt)
      await model.applyPendingSettingsRestart()
    }
  }

  private func runSettingsWork(_ operation: @escaping @MainActor (TeraAppModel) async -> Void) {
    guard settingsSaveTask == nil else { return }
    settingsSaveTask = Task { [weak self] in
      defer { self?.settingsSaveTask = nil }
      guard let self, !Task.isCancelled else { return }
      await operation(self)
    }
  }

  private func applyPendingSettingsRestart() async {
    guard !isSuspended, let restart = settingsRestart, case .running = phase else { return }
    await run(name: "settings_reconfigure", showsStarting: true, preservingSettings: restart) { store in
      await store.applySettingsReconfiguration(author: restart.author)
    }
  }
}

extension TeraAppModel {
  func resume() async {
    guard !isShuttingDown else { return }
    let wasSuspended = isSuspended
    isSuspended = false
    let requested = generation
    await diagnosticsStore.recordCustodyForeground(onReturn: wasSuspended)
    await ensureLifecycleRegistration()
    guard generation == requested, !isSuspended, !isShuttingDown, !Task.isCancelled else { return }
    guard sessionOperationsInFlight == 0 else {
      resumePending = true
      await lifecycleCoordinator.record("ios.lifecycle.resume_coalesced")
      return
    }
    resumePending = false
    if case .running = phase {
      if settingsRestart != nil {
        await settingsSaveTask?.value
        runSettingsWork { await $0.applyPendingSettingsRestart() }
      } else {
        await productStores?.resume()
      }
      await lifecycleCoordinator.record("ios.lifecycle.active")
    } else {
      await start()
    }
  }

  func suspend() async {
    isSuspended = true
    startupPreparation?.cancel()
    resumePending = false
    productStores?.suspend()
    if settingsRestartGeneration != generation {
      generation = generation.invalidated()
      await sessionStore?.suspend()
    }
    await lifecycleCoordinator.record("ios.lifecycle.background")
  }

  @discardableResult
  func shutdown() async -> Bool {
    guard !isShuttingDown else { return false }
    isShuttingDown = true
    defer { isShuttingDown = false }
    resumePending = false
    generation = generation.invalidated()
    startupPreparation?.cancel()
    lifecycleRegistered = false
    await TeraBackgroundEventRouter.shared.invalidatePendingAttachments()
    await lifecycleCoordinator.record("ios.lifecycle.shutdown_requested", level: .notice)
    await stop()
    await TeraBackgroundEventRouter.shared.detachAndCompletePending()
    if case .stopped = phase {
      return true
    }
    return isShellUITest
  }

  private func ensureLifecycleRegistration() async {
    guard sessionStore != nil, !lifecycleRegistered, !isSuspended, !isShuttingDown,
          protectionNotifications.available != false else { return }
    let coordinator = lifecycleCoordinator
    let requested = generation
    let protection = protectionNotifications.notification
    await protectionNotifications.waitForRetirement()
    let ticket = await TeraBackgroundEventRouter.shared.attachmentTicket()
    guard generation == requested, protectionNotifications.notification == protection, !Task.isCancelled else { return }
    guard await coordinator.attachBackgroundEvents(admission: ticket), coordinator === lifecycleCoordinator,
          generation == requested, protectionNotifications.notification == protection,
          !lifecycleRegistered, !isSuspended, !Task.isCancelled else { return }
    lifecycleRegistered = true
    await TeraLifecycleBridge.shared.register { @Sendable [weak self] in
      await self?.shutdown() ?? true
    }
  }
}

extension TeraAppModel {
  func removeSigningKey(author: String, requests: [TeraKeyRemovalRequest]) async {
    await run(name: "identity_key_removal", retainsCompletedEffect: true) { store in
      await store.removeSigningKey(author: author, requests: requests)
    }
  }

  func keyRemovalPage(author: String, cursor: String?) async throws -> TeraLegacyDraftPage {
    guard let sessionStore else { throw TeraIdentityStoreError.unavailable }
    return try await sessionStore.keyRemovalPage(author: author, cursor: cursor)
  }
}
