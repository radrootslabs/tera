import Foundation
import TeraKitBindings

extension TeraGeneratedRuntimeBackend {
  func mobileSettings() async throws -> TeraMobileSettings {
    do {
      return try await runtime.phase1Settings().appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func replaceMobileSettings(
    input: TeraReplaceSettings
  ) async throws -> TeraSettingsTransition {
    do {
      return try await runtime.phase1ReplaceSettings(input: input.generatedValue).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func applyIdentityCommand(
    expectedRevision: UInt64,
    command: TeraIdentityCommand
  ) async throws -> TeraSettingsTransition {
    do {
      return try await runtime.phase1ApplyIdentityCommand(
        expectedRevision: expectedRevision,
        command: command.generatedValue
      ).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }
}

extension FfiIdentityLockState {
  fileprivate var appValue: TeraSettingsIdentityLockState {
    switch self {
    case .locked: .locked
    case .unlocked: .unlocked
    }
  }
}

extension FfiSettingsIdentityRecord {
  fileprivate var appValue: TeraSettingsIdentity {
    TeraSettingsIdentity(id: id, publicKeyHex: publicKey)
  }
}

extension FfiIdentityStateRecord {
  fileprivate var appValue: TeraSettingsIdentityState {
    TeraSettingsIdentityState(
      identities: identities.map(\.appValue),
      activeIdentityID: activeIdentityId,
      lockState: lockState.appValue,
      pendingImportOperationID: pendingImportOperationId
    )
  }
}

extension FfiMobileNetworkEnvironment {
  fileprivate var appValue: TeraSettingsNetworkEnvironment {
    switch self {
    case .public: .publicNetwork
    case .simulator: .simulator
    case .physicalDevice: .physicalDevice
    }
  }
}

extension TeraSettingsNetworkEnvironment {
  fileprivate var generatedValue: FfiMobileNetworkEnvironment {
    switch self {
    case .publicNetwork: .public
    case .simulator: .simulator
    case .physicalDevice: .physicalDevice
    }
  }
}

extension FfiRelayAccessPreference {
  fileprivate var appValue: TeraRelayAccessPreference {
    switch self {
    case .readOnly: .readOnly
    case .readWrite: .readWrite
    }
  }
}

extension TeraRelayAccessPreference {
  fileprivate var generatedValue: FfiRelayAccessPreference {
    switch self {
    case .readOnly: .readOnly
    case .readWrite: .readWrite
    }
  }
}

extension FfiBlossomAuthorityPreference {
  fileprivate var appValue: TeraBlossomAuthorityPreference {
    switch self {
    case .publicWebPki: .publicWebPKI
    case .loopbackDevelopment: .loopbackDevelopment
    case .privateNetworkDevelopment: .privateNetworkDevelopment
    }
  }
}

extension TeraBlossomAuthorityPreference {
  fileprivate var generatedValue: FfiBlossomAuthorityPreference {
    switch self {
    case .publicWebPKI: .publicWebPki
    case .loopbackDevelopment: .loopbackDevelopment
    case .privateNetworkDevelopment: .privateNetworkDevelopment
    }
  }
}

extension FfiMobileSettingsRecord {
  fileprivate var appValue: TeraMobileSettings {
    TeraMobileSettings(
      revision: revision,
      identity: identity.appValue,
      networkEnvironment: relays.environment.appValue,
      relays: relays.endpoints.map {
        TeraRelayPreference(url: $0.url, access: $0.access.appValue)
      },
      blossomAuthority: blossom.authority.appValue,
      blossomPrimaryOrigin: blossom.primaryOrigin,
      blossomFallbackOrigins: blossom.fallbackOrigins,
      allowCellularDownloads: mediaNetwork.allowCellularDownloads,
      allowCellularUploads: mediaNetwork.allowCellularUploads,
      allowBackgroundTransfers: mediaNetwork.allowBackgroundTransfers,
      mediaCacheBytes: localStorage.mediaCacheBytes,
      mediaCacheArtifacts: localStorage.mediaCacheArtifacts
    )
  }
}

extension TeraReplaceSettings {
  fileprivate var generatedValue: FfiReplaceSettingsRecord {
    let environment = networkEnvironment.generatedValue
    return FfiReplaceSettingsRecord(
      schemaVersion: 1,
      expectedRevision: expectedRevision,
      relays: FfiRelayPreferencesRecord(
        schemaVersion: 1,
        environment: environment,
        endpoints: relays.map {
          FfiRelayPreferenceRecord(
            schemaVersion: 1,
            url: $0.url,
            access: $0.access.generatedValue
          )
        }
      ),
      blossom: FfiBlossomPreferencesRecord(
        schemaVersion: 1,
        environment: environment,
        authority: blossomAuthority.generatedValue,
        primaryOrigin: blossomPrimaryOrigin,
        fallbackOrigins: blossomFallbackOrigins
      ),
      mediaNetwork: FfiMediaNetworkPolicyRecord(
        schemaVersion: 1,
        allowCellularDownloads: allowCellularDownloads,
        allowCellularUploads: allowCellularUploads,
        allowBackgroundTransfers: allowBackgroundTransfers
      ),
      localStorage: FfiLocalStoragePolicyRecord(
        schemaVersion: 1,
        mediaCacheBytes: mediaCacheBytes,
        mediaCacheArtifacts: mediaCacheArtifacts
      )
    )
  }
}

extension FfiSettingsTransitionRecord {
  fileprivate var appValue: TeraSettingsTransition {
    TeraSettingsTransition(
      settings: settings.appValue,
      runtimeRestartRequired: runtimeRestartRequired,
      outboxRequeueRequired: outboxRequeueRequired,
      mediaCacheInvalidationRequired: mediaCacheInvalidationRequired
    )
  }
}

extension TeraIdentityCommandKind {
  fileprivate var generatedValue: FfiIdentityCommandKind {
    switch self {
    case .beginImport: .beginImport
    case .completeImport: .completeImport
    case .cancelImport: .cancelImport
    case .select: .select
    case .lock: .lock
    case .unlock: .unlock
    case .recover: .recover
    }
  }
}

extension TeraIdentityCommand {
  fileprivate var generatedValue: FfiIdentityCommandRecord {
    FfiIdentityCommandRecord(
      schemaVersion: 1,
      kind: kind.generatedValue,
      operationId: operationID,
      identityId: identityID,
      publicKey: publicKeyHex
    )
  }
}
