import Foundation
import RadrootsKit
import UIKit

typealias TeraProductionFileRoots = @Sendable (
  String, TeraRemoteQualificationEnvironment?
) throws -> RadrootsAppleFileRoots

struct TeraPreparedAppStartup: Sendable {
  let roots: RadrootsAppleFileRoots
  let bootstrap: TeraConfigurationBootstrap
  let qualification: TeraRemoteQualificationEnvironment?
  let qualificationEvidence: TeraRemoteQualificationEvidenceStore?
  let lifecycle: TeraLifecycleCoordinator
  let media: TeraAddMediaCoordinator

  static func prepare(bundle: Bundle, fileRoots: TeraProductionFileRoots) throws -> Self {
    try Task.checkCancellation()
    guard let bundleIdentifier = bundle.bundleIdentifier else {
      throw TeraConfigurationError.missing("bundle_identifier")
    }
    let qualification = try TeraRemoteQualificationEnvironment.current()
    let roots = try fileRoots(bundleIdentifier, qualification)
    try Task.checkCancellation()
    #if DEBUG
      let qualificationEvidence = try TeraRemoteQualificationEvidence.prepare(qualification: qualification)
    #else
      let qualificationEvidence: TeraRemoteQualificationEvidenceStore? = nil
    #endif
    try Task.checkCancellation()
    let servicePrefix =
      try qualification?.keychainServicePrefix
      ?? requiredString(
        "TERA_IOS_KEYCHAIN_SERVICE_PREFIX", bundle: bundle
      )
    let bootstrap = try TeraConfigurationBootstrap(
      runtimeMode: qualification?.runtimeMode
        ?? requiredString("TERA_IOS_RUNTIME_MODE", bundle: bundle),
      relayURLs: qualification?.relayURLs
        ?? array("TERA_IOS_NOSTR_RELAY_URLS", bundle: bundle),
      blossomOrigins: qualification?.blossomOrigins
        ?? array("TERA_IOS_BLOSSOM_ORIGINS", bundle: bundle),
      keychainServicePrefix: servicePrefix,
      bundleIdentifier: bundleIdentifier,
      appMetadata: metadata(bundleIdentifier: bundleIdentifier, bundle: bundle)
    )
    let services = try TeraLifecycleCoordinator.productionServices(roots: roots, qualification: qualification)
    let media = TeraAddMediaCoordinator.production(
      roots: roots, transfer: services.backgroundTransfer, qualification: qualification
    )
    try Task.checkCancellation()
    return Self(
      roots: roots,
      bootstrap: bootstrap,
      qualification: qualification,
      qualificationEvidence: qualificationEvidence,
      lifecycle: services.coordinator,
      media: media
    )
  }

  private static func metadata(bundleIdentifier: String, bundle: Bundle) -> TeraRuntimeAppMetadata {
    TeraRuntimeAppMetadata(
      bundleIdentifier: bundleIdentifier,
      version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
          ?? "0",
      buildNumber: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
      buildSHA: normalizedOptional(
          bundle.object(forInfoDictionaryKey: "GIT_SHA") as? String
      )
    )
  }

  private static func requiredString(_ key: String, bundle: Bundle) throws -> String {
    guard let value = normalizedOptional(bundle.object(forInfoDictionaryKey: key) as? String) else {
      throw TeraConfigurationError.missing(key)
    }
    return value
  }

  private static func array(_ key: String, bundle: Bundle) -> [String] {
    if let values = bundle.object(forInfoDictionaryKey: key) as? [String] {
      return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }
    guard let raw = normalizedOptional(bundle.object(forInfoDictionaryKey: key) as? String) else {
      return []
    }
    return raw.components(separatedBy: CharacterSet(charactersIn: ",; \n\r\t"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  private static func normalizedOptional(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed == "unknown" ? nil : trimmed
  }
}

@MainActor
final class TeraStartupPreparation {
  private struct Attempt: Sendable {
    let id = UUID()
    let generation: TeraSessionGeneration
    let task: Task<TeraPreparedAppStartup, Error>
  }

  private let bundle: Bundle
  private let fileRoots: TeraProductionFileRoots
  private var generation = TeraSessionGeneration.initial
  private var pending: Attempt?
  private var didInstall = false

  init(bundle: Bundle, fileRoots: @escaping TeraProductionFileRoots) {
    self.bundle = bundle
    self.fileRoots = fileRoots
  }

  deinit { pending?.task.cancel() }

  func resolve(_ accept: (Result<TeraPreparedAppStartup, Error>) -> Bool) async {
    let requested = generation
    guard requested.isActive, !didInstall, !Task.isCancelled else { return }
    if let previous = pending, previous.generation != requested {
      _ = await previous.task.result
      guard generation == requested, !didInstall, !Task.isCancelled else { return }
      if pending?.id == previous.id {
        pending = nil
      }
    }
    let attempt = pending ?? begin(generation: requested)
    let result = await attempt.task.result
    guard pending?.id == attempt.id, generation == requested, !Task.isCancelled else { return }
    pending = nil
    didInstall = accept(result)
  }

  func cancel() {
    generation = generation.invalidated()
    pending?.task.cancel()
  }

  private func begin(generation: TeraSessionGeneration) -> Attempt {
    let task = Task.detached(priority: .userInitiated) { [bundle, fileRoots] in
      try TeraPreparedAppStartup.prepare(bundle: bundle, fileRoots: fileRoots)
    }
    let attempt = Attempt(generation: generation, task: task)
    pending = attempt
    return attempt
  }
}

@MainActor
final class TeraProtectedDataNotifications {
  private let retireAttachment: @Sendable () async -> Void
  private var retirement: (id: UUID, task: Task<Void, Never>)?
  private(set) var notification: UUID?
  private(set) var available: Bool?

  init(retireAttachment: @escaping @Sendable () async -> Void = {
    await TeraBackgroundEventRouter.shared.invalidatePendingAttachments()
  }) {
    self.retireAttachment = retireAttachment
  }

  func record(_ available: Bool) -> UUID {
    let notification = UUID()
    self.notification = notification
    self.available = available
    if !available {
      let previous = retirement?.task
      let task = Task { [retireAttachment] in
        await previous?.value
        await retireAttachment()
      }
      retirement = (notification, task)
    }
    return notification
  }

  func waitForRetirement() async {
    guard let retirement else { return }
    await retirement.task.value
    if self.retirement?.id == retirement.id {
      self.retirement = nil
    }
  }
}

extension TeraSessionStore {
  @MainActor
  static func production(
    _ prepared: TeraPreparedAppStartup,
    runtimeClient: TeraRuntimeClient,
    lastProtectedDataAvailability: Bool?
  ) throws -> TeraSessionStore {
    let protectedData = TeraProtectedDataMonitor(
      available: lastProtectedDataAvailability ?? UIApplication.shared.isProtectedDataAvailable
    )
    return try TeraSessionStore(
      configurationStore: TeraConfigurationStore(bootstrap: prepared.bootstrap, roots: prepared.roots),
      identityStore: .production(
        servicePrefix: prepared.bootstrap.keychainServicePrefix,
        protectedDataAvailable: { protectedData.isAvailable() },
        qualification: prepared.qualification
      ),
      runtimeClient: runtimeClient,
      roots: prepared.roots,
      protectedData: protectedData,
      automatesQualificationIdentity: prepared.qualification?.automatesIdentity == true,
      qualificationEvidenceStore: prepared.qualificationEvidence
    )
  }
}

extension TeraSessionPhase {
  var telemetryCode: String {
    switch self {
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
}

#if DEBUG
  extension TeraRuntimeSnapshot {
    static let shellUITest = TeraRuntimeSnapshot(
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
