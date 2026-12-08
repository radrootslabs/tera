import Foundation

enum TeraSettingsIdentityLockState: Sendable, Equatable {
  case locked
  case unlocked
}

struct TeraSettingsIdentity: Sendable, Equatable, Identifiable {
  let id: String
  let publicKeyHex: String
}

struct TeraSettingsIdentityState: Sendable, Equatable {
  let identities: [TeraSettingsIdentity]
  let activeIdentityID: String?
  let lockState: TeraSettingsIdentityLockState
  let pendingImportOperationID: String?
}

enum TeraSettingsNetworkEnvironment: String, Sendable, Equatable, CaseIterable, Identifiable {
  case publicNetwork
  case simulator
  case physicalDevice

  var id: String {
    rawValue
  }
}

enum TeraRelayAccessPreference: String, Sendable, Equatable, CaseIterable, Identifiable {
  case readOnly
  case readWrite

  var id: String {
    rawValue
  }

  var label: String {
    self == .readWrite ? "Read and write" : "Read only"
  }
}

struct TeraRelayPreference: Sendable, Equatable, Identifiable {
  let id: UUID
  var url: String
  var access: TeraRelayAccessPreference

  init(id: UUID = UUID(), url: String, access: TeraRelayAccessPreference) {
    self.id = id
    self.url = url
    self.access = access
  }
}

enum TeraBlossomAuthorityPreference: String, Sendable, Equatable, CaseIterable, Identifiable {
  case publicWebPKI
  case loopbackDevelopment
  case privateNetworkDevelopment

  var id: String {
    rawValue
  }
}

struct TeraMobileSettings: Sendable, Equatable {
  let revision: UInt64
  let identity: TeraSettingsIdentityState
  var networkEnvironment: TeraSettingsNetworkEnvironment
  var relays: [TeraRelayPreference]
  var blossomAuthority: TeraBlossomAuthorityPreference
  var blossomPrimaryOrigin: String
  var blossomFallbackOrigins: [String]
  var allowCellularDownloads: Bool
  var allowCellularUploads: Bool
  var allowBackgroundTransfers: Bool
  var mediaCacheBytes: UInt64
  var mediaCacheArtifacts: UInt32
}

struct TeraReplaceSettings: Sendable, Equatable {
  let expectedRevision: UInt64
  let networkEnvironment: TeraSettingsNetworkEnvironment
  let relays: [TeraRelayPreference]
  let blossomAuthority: TeraBlossomAuthorityPreference
  let blossomPrimaryOrigin: String
  let blossomFallbackOrigins: [String]
  let allowCellularDownloads: Bool
  let allowCellularUploads: Bool
  let allowBackgroundTransfers: Bool
  let mediaCacheBytes: UInt64
  let mediaCacheArtifacts: UInt32
}

struct TeraSettingsTransition: Sendable, Equatable {
  let settings: TeraMobileSettings
  let runtimeRestartRequired: Bool
  let outboxRequeueRequired: Bool
  let mediaCacheInvalidationRequired: Bool
}
