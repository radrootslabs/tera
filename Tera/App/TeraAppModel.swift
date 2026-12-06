import Foundation
import RadrootsKit

@MainActor
final class TeraAppModel: ObservableObject {
  typealias Phase = TeraSessionPhase
  private typealias SettingsRestart = (author: String, receipt: TeraSettingsSaveReceipt)

  @Published private(set) var phase: Phase = .starting
  @Published private(set) var isSavingSettings = false
  let productStores: TeraProductStores?
  let diagnosticsStore: TeraDiagnosticsStore

  private let sessionStore: TeraSessionStore?
  private let bootstrapFailure: TeraRuntimeFailure?
  private let lifecycleCoordinator: TeraLifecycleCoordinator
  private var generation = TeraSessionGeneration.initial
  private var lifecycleRegistered = false
  private var sessionOperationsInFlight = 0
  private var resumePending = false
  private var isSuspended = false
  private var settingsRestart: SettingsRestart?
  private var settingsRestartGeneration: TeraSessionGeneration?
  private var settingsSaveTask: Task<Void, Never>? {
    didSet { isSavingSettings = settingsSaveTask != nil }
  }

  private let isShellUITest: Bool

  init(
    sessionStore: TeraSessionStore? = nil,
    runtimeClient: TeraRuntimeClient? = nil,
    lifecycleCoordinator requestedLifecycleCoordinator: TeraLifecycleCoordinator? = nil
  ) {
    let productionServices = Bundle.main.bundleIdentifier.flatMap {
      try? TeraLifecycleCoordinator.productionServices(bundleIdentifier: $0)
    }
    let lifecycleCoordinator =
      requestedLifecycleCoordinator
      ?? productionServices?.coordinator
      ?? TeraLifecycleCoordinator.disabled()
    let backgroundTransfer =
      requestedLifecycleCoordinator == nil
      ? productionServices?.backgroundTransfer : nil
    self.lifecycleCoordinator = lifecycleCoordinator
    diagnosticsStore = TeraDiagnosticsStore(coordinator: lifecycleCoordinator)
    #if DEBUG
      if ProcessInfo.processInfo.environment["TERA_IOS_UI_TEST_SHELL"] == "1" {
        self.sessionStore = nil
        productStores = nil
        bootstrapFailure = nil
        isShellUITest = true
        phase = .running(.shellUITest)
        return
      }
    #endif
    isShellUITest = false
    if let sessionStore {
      self.sessionStore = sessionStore
      productStores = runtimeClient.map { TeraProductStores(runtimeClient: $0) }
      bootstrapFailure = nil
    } else {
      do {
        let runtimeClient = runtimeClient ?? .production()
        let sessionStore = try TeraSessionStore.production(
          runtimeClient: runtimeClient
        )
        let mediaCoordinator = try Self.productionMediaCoordinator(
          transfer: backgroundTransfer
        )
        self.sessionStore = sessionStore
        productStores = TeraProductStores(
          runtimeClient: runtimeClient,
          addMedia: mediaCoordinator
        )
        bootstrapFailure = nil
      } catch {
        self.sessionStore = nil
        productStores = nil
        bootstrapFailure = .local(
          operation: "app.bootstrap",
          code: "ios.app.configuration_invalid",
          safeMessage: TeraUserMessages.text(for: error, fallback: .configurationInvalid)
        )
      }
    }
  }

  deinit {
    settingsSaveTask?.cancel()
  }

  func start() async {
    await ensureLifecycleRegistration()
    await lifecycleCoordinator.record("ios.lifecycle.start_requested")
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
    await run(name: "stop") { store in await store.stop() }
  }

  func updateProtectedDataAvailability(_ available: Bool) async {
    await sessionStore?.updateProtectedDataAvailability(available)
    await lifecycleCoordinator.record(
      available
        ? "ios.lifecycle.protected_data_available"
        : "ios.lifecycle.protected_data_unavailable"
    )
    if available {
      await start()
    } else {
      await stop()
      await start()
    }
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
        bootstrapFailure
          ?? .local(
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
      fields: ["operation": name, "phase": Self.phaseCode(result)]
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
    guard sessionOperationsInFlight == 0, resumePending else { return }
    resumePending = false
    await resume()
  }

  private static func isFailure(_ phase: Phase) -> Bool {
    if case .failed = phase {
      return true
    }
    return false
  }

  private static func phaseCode(_ phase: Phase) -> String {
    switch phase {
    case .starting: "starting"
    case .identityRequired: "identity_required"
    case .identityLocked: "identity_locked"
    case .protectedDataUnavailable: "protected_data_unavailable"
    case .recoveryRequired: "recovery_required"
    case .corruptIdentity: "corrupt_identity"
    case .configurationReconfigurationRequired: "configuration_reconfiguration_required"
    case .running: "running"
    case .stopped: "stopped"
    case .failed: "failed"
    }
  }

  private static func productionMediaCoordinator(
    bundle: Bundle = .main,
    transfer: (any RadrootsBackgroundTransfer)?
  ) throws -> TeraAddMediaCoordinator {
    guard let bundleIdentifier = bundle.bundleIdentifier else {
      throw TeraConfigurationError.missing("bundle_identifier")
    }
    guard let transfer else {
      throw TeraConfigurationError.missing("background_transfer")
    }
    return try TeraAddMediaCoordinator.production(
      bundleIdentifier: bundleIdentifier,
      transfer: transfer
    )
  }
}

#if DEBUG
  extension TeraRuntimeSnapshot {
    fileprivate static let shellUITest = TeraRuntimeSnapshot(
      identity: TeraRuntimeIdentity(
        publicKeyHex: String(repeating: "ab", count: 32),
        hostSignerConfigured: true
      ),
      relay: TeraRelayStatus(
        profile: "simulator",
        state: "configured",
        readAvailability: "unobserved",
        writeAvailability: "unobserved",
        relays: []
      ),
      blossomConfiguration: nil,
      blossomEvidence: nil,
      crateName: "tera_ffi",
      crateVersion: "0.1.0-alpha",
      isClosed: false
    )
  }
#endif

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
    isSuspended = false
    await ensureLifecycleRegistration()
    guard !isSuspended else { return }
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
    await lifecycleCoordinator.record("ios.lifecycle.shutdown_requested", level: .notice)
    await stop()
    await TeraBackgroundEventRouter.shared.detachAndCompletePending()
    if case .stopped = phase {
      return true
    }
    return isShellUITest
  }

  private func ensureLifecycleRegistration() async {
    guard !lifecycleRegistered else { return }
    guard await lifecycleCoordinator.attachBackgroundEvents() else { return }
    guard !lifecycleRegistered else { return }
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
