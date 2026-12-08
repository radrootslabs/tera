import Foundation

enum TeraProtectedDataState: Sendable, Equatable {
  case available
  case unavailable
}

enum TeraRuntimeNetworkProfile: Sendable, Equatable {
  case publicNetwork
  case simulator
  case device
}

enum TeraBlossomHostKind: String, Codable, Sendable, Equatable {
  case native
  case simulator
  case physicalDevice = "physical_device"
}

enum TeraBlossomEndpointAuthority: String, Codable, Sendable, Equatable {
  case publicWebPKI = "public_web_pki"
  case loopbackDevelopment = "loopback_development"
  case privateNetworkDevelopment = "private_network_development"

  init?(runtimeValue: String) {
    switch runtimeValue {
    case "public_webpki": self = .publicWebPKI
    case "loopback_development": self = .loopbackDevelopment
    case "private_network_development": self = .privateNetworkDevelopment
    default: return nil
    }
  }
}

struct TeraBlossomEndpointConfiguration: Codable, Sendable, Equatable {
  let hostKind: TeraBlossomHostKind
  let endpointAuthority: TeraBlossomEndpointAuthority
  let primaryOrigin: String
  let fallbackOrigins: [String]
}

struct TeraBlossomConfigurationStatus: Sendable, Equatable {
  let schemaVersion: UInt16
  let hostKind: String
  let endpointAuthority: String
  let primaryOrigin: String
  let fallbackOrigins: [String]
  let configFingerprint: String
}

struct TeraBlossomEvidence: Sendable, Equatable {
  let schemaVersion: UInt16
  let origin: String
  let configFingerprint: String
  let state: String
  let lastSuccessfulState: String
  let transportSecurity: String
  let observedAtUnixMilliseconds: UInt64?
  let httpStatus: UInt16?
  let errorCode: String?
  let serverErrorCode: String?
  let errorPhase: String?
  let retryable: Bool
  let possibleOrphan: Bool
  let attempts: UInt8
}

struct TeraRuntimeAppMetadata: Sendable, Equatable {
  let bundleIdentifier: String
  let version: String
  let buildNumber: String
  let buildSHA: String?
}

enum TeraRuntimeSignerAvailability: Sendable, Equatable {
  case ready
  case busy
  case locked
  case unavailable
}

enum TeraRuntimeSigningPurpose: Sendable, Equatable {
  case nostrEvent
  case blossomUpload
}

struct TeraRuntimeSigningRequest: Sendable, Equatable {
  let operationID: String
  let signerRequestID: String
  let publicKeyHex: String
  let purpose: TeraRuntimeSigningPurpose
  let deadlineUnixMilliseconds: UInt64
  let digest: Data
}

enum TeraRuntimeSigningOutcome: Sendable, Equatable {
  case signed(signatureHex: String)
  case locked
  case cancelled
  case rejected
  case timedOut
  case unavailable
  case invalidated
  case failed
}

protocol TeraRuntimeSigner: Sendable {
  func availability() async -> TeraRuntimeSignerAvailability
  func sign(_ request: TeraRuntimeSigningRequest) async -> TeraRuntimeSigningOutcome
}

struct TeraRuntimeLaunchConfiguration: Sendable {
  let applicationSupportDirectory: String
  let publicKeyHex: String
  let sourceGenerationHex: String
  let sourceGenerationCreatedAtUnixMilliseconds: UInt64
  let protectedData: TeraProtectedDataState
  let networkProfile: TeraRuntimeNetworkProfile
  let writableRelays: [String]
  let blossom: TeraBlossomEndpointConfiguration?
  let app: TeraRuntimeAppMetadata
  let signerGeneration: String
  let signer: any TeraRuntimeSigner
  let adoptBootstrapSettings: Bool
}

extension TeraRuntimeLaunchConfiguration: Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.applicationSupportDirectory == rhs.applicationSupportDirectory
      && lhs.publicKeyHex == rhs.publicKeyHex
      && lhs.sourceGenerationHex == rhs.sourceGenerationHex
      && lhs.sourceGenerationCreatedAtUnixMilliseconds
        == rhs.sourceGenerationCreatedAtUnixMilliseconds
      && lhs.protectedData == rhs.protectedData
      && lhs.networkProfile == rhs.networkProfile
      && lhs.writableRelays == rhs.writableRelays
      && lhs.blossom == rhs.blossom
      && lhs.app == rhs.app
      && lhs.signerGeneration == rhs.signerGeneration
      && lhs.adoptBootstrapSettings == rhs.adoptBootstrapSettings
  }
}

struct TeraRuntimeIdentity: Sendable, Equatable {
  let publicKeyHex: String
  let hostSignerConfigured: Bool
}

enum TeraRelayAccess: Sendable, Equatable {
  case readOnly
  case readWrite

  var label: String {
    self == .readWrite ? "read write" : "read only"
  }
}

struct TeraRelayEndpointStatus: Sendable, Equatable {
  let url: String
  let access: TeraRelayAccess
  let readState: String
  let writeState: String
  let readLastAttemptUnixMilliseconds: UInt64?
  let writeLastAttemptUnixMilliseconds: UInt64?
  let readNextAttemptUnixMilliseconds: UInt64?
  let writeNextAttemptUnixMilliseconds: UInt64?
}

struct TeraRelayStatus: Sendable, Equatable {
  let profile: String
  let state: String
  let readAvailability: String
  let writeAvailability: String
  let relays: [TeraRelayEndpointStatus]
}

enum TeraIdentityCommandKind: Sendable, Equatable {
  case beginImport
  case completeImport
  case cancelImport
  case select
  case lock
  case unlock
  case recover
}

struct TeraIdentityCommand: Sendable, Equatable {
  let kind: TeraIdentityCommandKind
  let operationID: String?
  let identityID: String?
  let publicKeyHex: String?
}

struct TeraRuntimeSnapshot: Sendable, Equatable {
  let identity: TeraRuntimeIdentity
  let relay: TeraRelayStatus?
  let blossomConfiguration: TeraBlossomConfigurationStatus?
  let blossomEvidence: TeraBlossomEvidence?
  let crateName: String
  let crateVersion: String
  let isClosed: Bool
}

struct TeraRuntimeShutdownReceipt: Sendable, Equatable {
  let state: String
  let alreadyClosed: Bool

  static let alreadyStopped = Self(state: "closed", alreadyClosed: true)
}

enum TeraRuntimeOperationKind: String, Sendable, Equatable, Hashable {
  case startup
  case operation
  case reconfiguration
  case subscription
  case shutdown
}

struct TeraRuntimeDeadlinePolicy: Sendable, Equatable {
  let startupNanoseconds: UInt64
  let operationNanoseconds: UInt64
  let subscriptionNanoseconds: UInt64
  let shutdownNanoseconds: UInt64

  init(
    startupNanoseconds: UInt64 = 30_000_000_000,
    operationNanoseconds: UInt64 = 30_000_000_000,
    subscriptionNanoseconds: UInt64 = 10_000_000_000,
    shutdownNanoseconds: UInt64 = 10_000_000_000
  ) {
    precondition(startupNanoseconds > 0 && startupNanoseconds <= 120_000_000_000)
    precondition(operationNanoseconds > 0 && operationNanoseconds <= 120_000_000_000)
    precondition(subscriptionNanoseconds > 0 && subscriptionNanoseconds <= 60_000_000_000)
    precondition(shutdownNanoseconds > 0 && shutdownNanoseconds <= 60_000_000_000)
    self.startupNanoseconds = startupNanoseconds
    self.operationNanoseconds = operationNanoseconds
    self.subscriptionNanoseconds = subscriptionNanoseconds
    self.shutdownNanoseconds = shutdownNanoseconds
  }

  static let production = Self()
}

enum TeraRuntimeObservationState: Sendable, Equatable {
  case inactive
  case subscribing(attempt: UInt32)
  case active
  case retrying(attempt: UInt32, message: String)
  case stopped
}

enum TeraRuntimeObservationBackoff {
  static func sleep(attempt: UInt32) async throws {
    let exponent = min(attempt.saturatingSubtractingOne, 7)
    let delay = min(UInt64(250_000_000) << exponent, 30_000_000_000)
    try await Task.sleep(nanoseconds: delay)
  }
}

extension UInt32 {
  fileprivate var saturatingSubtractingOne: UInt32 {
    self == 0 ? 0 : self - 1
  }
}

struct TeraRuntimeFailure: Error, Sendable, Equatable {
  let schemaVersion: UInt16
  let code: String
  let category: String
  let retryable: Bool
  let recoveryActions: [String]
  let operationID: String?
  let capabilityID: String?
  let safeMessage: String

  static func local(operation: String, code: String, safeMessage: String) -> Self {
    Self(
      schemaVersion: 1,
      code: code,
      category: "runtime",
      retryable: false,
      recoveryActions: [],
      operationID: operation,
      capabilityID: nil,
      safeMessage: safeMessage
    )
  }
}

extension TeraRuntimeFailure: LocalizedError {
  var errorDescription: String? {
    TeraUserMessages.text(.runtimeOperationFailed)
  }
}

enum TeraRuntimeClientError: Error, Sendable, Equatable {
  case invalidBufferCapacity
  case notRunning
  case superseded
  case startup(TeraRuntimeFailure)
  case subscription(TeraRuntimeFailure)
  case status(TeraRuntimeFailure)
  case today(TeraRuntimeFailure)
  case add(TeraRuntimeFailure)
  case support(TeraRuntimeFailure)
  case shutdown(TeraRuntimeFailure)
}

extension TeraRuntimeClientError: LocalizedError {
  var errorDescription: String? {
    TeraUserMessages.text(for: self, fallback: .runtimeOperationFailed)
  }
}

struct TeraLocalNetwork: Sendable, Equatable, Hashable, Identifiable {
  let schemaVersion: UInt16
  let id: String
  let label: String
  let relayURLs: [String]
  let locality: String?
  let followedAuthors: [String]
  let generation: UInt64

  static func defaultContext(snapshot: TeraRuntimeSnapshot) -> Self {
    Self(
      schemaVersion: 1,
      id: "default",
      label: "Local network",
      relayURLs: snapshot.relay?.relays.map(\.url) ?? [],
      locality: nil,
      followedAuthors: [],
      generation: 1
    )
  }
}

enum TeraTodayCardType: String, CaseIterable, Sendable, Equatable, Hashable {
  case update
  case photoUpdate
  case ask
  case event
  case foodAvailability

  var label: String {
    switch self {
    case .update: "Update"
    case .photoUpdate: "Photo update"
    case .ask: "Ask"
    case .event: "Event"
    case .foodAvailability: "Food availability"
    }
  }

  var addCommandType: TeraAddCommandType {
    switch self {
    case .update: .createUpdate
    case .photoUpdate: .createPhotoUpdate
    case .ask: .createAsk
    case .event: .createEvent
    case .foodAvailability: .createFoodAvailability
    }
  }
}

enum TeraMediaVerificationState: String, Sendable, Equatable, Hashable {
  case pending
  case verified
  case failed
  case unavailable
}

struct TeraMediaReference: Sendable, Equatable, Hashable, Identifiable {
  let referenceFingerprint: String
  let url: String
  let sha256: String?
  let mediaType: String?
  let width: UInt32?
  let height: UInt32?
  let byteSize: UInt64?
  let alt: String?
  let verification: TeraMediaVerificationState

  var id: String {
    referenceFingerprint
  }

  var verifiedArtifactID: String? {
    guard verification == .verified,
      let sha256,
      sha256.count == 64,
      sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
    else { return nil }
    return sha256
  }
}

struct TeraVerifiedMediaArtifact: Sendable, Equatable {
  let artifactID: String
  let bytes: Data
  let byteSize: UInt64
  let mediaType: String
  let width: UInt32
  let height: UInt32

  init?(
    artifactID: String,
    bytes: Data,
    byteSize: UInt64,
    mediaType: String,
    width: UInt32,
    height: UInt32
  ) {
    guard artifactID.count == 64,
      artifactID.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
      !bytes.isEmpty,
      UInt64(bytes.count) == byteSize,
      ["image/gif", "image/jpeg", "image/png", "image/webp"].contains(mediaType),
      width > 0,
      height > 0
    else { return nil }
    self.artifactID = artifactID
    self.bytes = bytes
    self.byteSize = byteSize
    self.mediaType = mediaType
    self.width = width
    self.height = height
  }
}

struct TeraProfileSummary: Sendable, Equatable, Hashable {
  let authorPublicKey: String
  let name: String?
  let displayName: String?
  let about: String?
  let picture: TeraMediaReference?
  let banner: TeraMediaReference?
  let nip05: String?
  let website: String?
  let lightningAddress: String?

  var preferredName: String {
    for candidate in [displayName, name] {
      if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return candidate
      }
    }
    guard authorPublicKey.count > 16 else { return authorPublicKey }
    return "\(authorPublicKey.prefix(8))…\(authorPublicKey.suffix(8))"
  }
}

enum TeraThreadEntryType: String, Sendable, Equatable, Hashable {
  case profile
  case reply
  case comment
  case deletion
}

struct TeraThreadEntry: Sendable, Equatable, Hashable, Identifiable {
  let id: String
  let authorPublicKey: String
  let content: String
  let authoredAtUnixSeconds: UInt64
  let type: TeraThreadEntryType
  let root: String
  let parentEventID: String
  let authorProfile: TeraProfileSummary?
}

enum TeraCardLifecycleState: String, Sendable, Equatable, Hashable {
  case active
  case sold
  case past
}

enum TeraTodayProjectionUpdate: Sendable, Equatable {
  case incremental
  case rebuild
}

enum TeraSearchResultType: Sendable, Equatable, Hashable {
  case card
  case profile
}

struct TeraSearchResult: Sendable, Equatable, Hashable, Identifiable {
  let type: TeraSearchResultType
  let id: String
  let card: TeraTodayCard?
  let profile: TeraProfileSummary?
}

struct TeraMeSnapshot: Sendable, Equatable {
  let publicKey: String
  let profile: TeraProfileSummary?
  let cards: [TeraTodayCard]
}

enum TeraDraftKind: String, Sendable, Equatable, Hashable {
  case add
  case retraction
}

enum TeraDraftMediaStage: String, Sendable, Equatable, Hashable {
  case pending
  case preparing
  case uploading
  case verified
  case failed
  case orphaned
}

struct TeraDraftMediaStatus: Sendable, Equatable, Hashable {
  let url: String
  let stage: TeraDraftMediaStage
  let uploadAttempts: UInt8
  let verifiedAtUnixMilliseconds: UInt64?
  let possibleOrphan: Bool
  let orphanReasonCode: String?
  let orphanRecordedAtUnixMilliseconds: UInt64?
  var uploadURL: String?
}

struct TeraOperationSettlement: Sendable, Equatable, Hashable {
  let artifacts: UInt16
  let signed: UInt16
  let admitted: UInt16
  let pending: UInt16
  let retryable: UInt16
  let indeterminate: UInt16
  let failedTerminal: UInt16
  let cancelled: UInt16
  let deliveryPlans: UInt16
  let deliverySatisfied: UInt16
  let deliveryPending: UInt16
  let deliveryRetryable: UInt16
  let deliveryExhausted: UInt16
  let deliveryFailedTerminal: UInt16
  let deliveryCancelled: UInt16
}

struct TeraRetractionDraftInput: Sendable, Equatable, Hashable {
  let commandType: TeraAddCommandType
  let targetCardID: String
  let targetEventID: String
  let targetKind: UInt32
  let targetAddress: String?
  let reason: String
}

struct TeraBlossomUploadIntent: Sendable, Equatable {
  let draftID: String
  let expectedRevision: UInt64
  let media: TeraPreparedMediaHandle
}

struct TeraNativeUploadCompletion: Sendable, Equatable {
  let draftID: String
  let expectedRevision: UInt64
  let media: TeraPreparedMediaHandle
  let statusCode: UInt16
  let responseMediaType: String?
  let responseContentEncoding: String?
  let responseBody: Data
}

enum TeraRuntimeLifecycle: Sendable, Equatable {
  case stopped
  case starting(generation: TeraSessionGeneration)
  case running(generation: TeraSessionGeneration)
  case stopping(generation: TeraSessionGeneration)
  case failed(generation: TeraSessionGeneration, failure: TeraRuntimeFailure)
}
