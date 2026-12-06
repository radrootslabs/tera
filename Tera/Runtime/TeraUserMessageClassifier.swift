import Foundation
import RadrootsKit

enum TeraUserMessageClassifier {
  static func key(
    for error: Error,
    fallback: TeraUserMessageKey
  ) -> TeraUserMessageKey {
    runtimeKey(for: error, fallback: fallback)
      ?? platformKey(for: error)
      ?? identityCustodyKey(for: error)
      ?? fallback
  }

  private static func runtimeKey(
    for error: Error,
    fallback: TeraUserMessageKey
  ) -> TeraUserMessageKey? {
    switch TeraRuntimeFailure.from(error)?.code {
    case "profile_baseline_changed": return .stateChanged
    case "profile_editor_unavailable", "profile_media_unverified": return .profileUnavailable
    default: break
    }
    if error is CancellationError {
      return .operationOutcomeUnknown
    }
    if let error = error as? TeraRuntimeClientError {
      return runtimeClientKey(error, fallback: fallback)
    }
    if let failure = error as? TeraRuntimeFailure {
      return failure.messageKey(fallback: fallback)
    }
    if error is TeraConfigurationError {
      return .configurationInvalid
    }
    if error is TeraIdentityStoreError {
      return .identityOperationFailed
    }
    return nil
  }

  private static func identityCustodyKey(for error: Error) -> TeraUserMessageKey? {
    error is RadrootsIdentityCustodyError ? .secureStateUnavailable : nil
  }

  private static func platformKey(for error: Error) -> TeraUserMessageKey? {
    if let error = error as? RadrootsCaptureIntakeError {
      return captureKey(error)
    }
    if let error = error as? RadrootsBackgroundTransferError {
      return backgroundTransferKey(error)
    }
    if let error = error as? RadrootsDocumentInterchangeError {
      return documentKey(error)
    }
    if let error = error as? RadrootsAppLocalStateResetError {
      return localStateResetKey(error)
    }
    if let error = error as? RadrootsAppleMediaPreparationError {
      return mediaPreparationKey(error)
    }
    return secondaryPlatformKey(for: error)
  }

  private static func secondaryPlatformKey(
    for error: Error
  ) -> TeraUserMessageKey? {
    if let error = error as? RadrootsTelemetryError {
      return telemetryKey(error)
    }
    if let error = error as? RadrootsExternalActionError {
      return externalActionKey(error)
    }
    if let error = error as? RadrootsAppleFileError {
      return fileKey(error)
    }
    if let error = error as? RadrootsLocationServicesError {
      return locationKey(error)
    }
    if let error = error as? RadrootsUserPresenceError {
      return userPresenceKey(error)
    }
    return tertiaryPlatformKey(for: error)
  }

  private static func tertiaryPlatformKey(
    for error: Error
  ) -> TeraUserMessageKey? {
    if let error = error as? RadrootsBackgroundTaskError {
      return backgroundTaskKey(error)
    }
    if let error = error as? RadrootsAppleSecurityError {
      return securityKey(error)
    }
    if let error = error as? RadrootsAppleMobileStoreError {
      return mobileStoreKey(error)
    }
    if let error = error as? RadrootsVerifiedArtifactAccessError {
      return verifiedArtifactKey(error)
    }
    return nil
  }

  private static func runtimeClientKey(
    _ error: TeraRuntimeClientError,
    fallback: TeraUserMessageKey
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidBufferCapacity: .invalidRequest
    case .notRunning: .runtimeUnavailable
    case .superseded: .operationOutcomeUnknown
    case let .startup(failure): failure.messageKey(fallback: .startupFailed)
    case let .subscription(failure): failure.messageKey(fallback: .runtimeObservationUnavailable)
    case let .shutdown(failure): failure.messageKey(fallback: .shutdownFailed)
    case let .status(failure), let .today(failure), let .add(failure), let .support(failure):
      failure.messageKey(fallback: fallback)
    }
  }

  private static func captureKey(
    _ error: RadrootsCaptureIntakeError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .spaceInsufficient: .storageFull
    case .unavailable: .addMediaUnavailable
    case .permissionDenied: .permissionDenied
    case .userCancelled: .operationCancelled
    case .transientFailure: .tryAgain
    case .permanentFailure: .addMediaUnavailable
    }
  }

  private static func backgroundTransferKey(
    _ error: RadrootsBackgroundTransferError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .unavailable: .backgroundTransferUnavailable
    case .transferFailure: .backgroundTransferFailed
    case .persistenceFailure: .secureStateUnavailable
    case .spaceInsufficient: .storageFull
    case .receiptCapacityExceeded: .receiptCapacityExceeded
    }
  }

  private static func documentKey(
    _ error: RadrootsDocumentInterchangeError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .notFound: .fileOperationFailed
    case .userCancelled: .operationCancelled
    case .permissionDenied: .permissionDenied
    case .transientFailure: .tryAgain
    case .permanentFailure: .fileOperationFailed
    }
  }

  private static func localStateResetKey(
    _ error: RadrootsAppLocalStateResetError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .fileSystemFailure, .keychainFailure: .secureStateUnavailable
    }
  }

  private static func mediaPreparationKey(
    _ error: RadrootsAppleMediaPreparationError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .unavailable, .preparationFailure: .addMediaUnavailable
    }
  }

  private static func telemetryKey(
    _ error: RadrootsTelemetryError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    }
  }

  private static func externalActionKey(
    _ error: RadrootsExternalActionError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .blockedByPolicy, .unavailable: .permissionDenied
    case .transientFailure: .tryAgain
    case .permanentFailure: .runtimeOperationFailed
    }
  }

  private static func fileKey(
    _ error: RadrootsAppleFileError
  ) -> TeraUserMessageKey {
    switch error {
    case .spaceInsufficient: .storageFull
    case .invalidRequest: .invalidRequest
    case .notFound, .permanentFailure: .fileOperationFailed
    case .permissionDenied: .permissionDenied
    case .transientFailure: .tryAgain
    }
  }

  private static func locationKey(
    _ error: RadrootsLocationServicesError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .permissionDenied: .permissionDenied
    case .unavailable, .timeout, .cancelled, .transientFailure, .permanentFailure:
      .locationUnavailable
    }
  }

  private static func userPresenceKey(
    _ error: RadrootsUserPresenceError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .userCancelled: .operationCancelled
    case .permissionDenied: .permissionDenied
    case .unavailable, .timeout, .transientFailure, .permanentFailure:
      .userPresenceUnavailable
    }
  }

  private static func backgroundTaskKey(
    _ error: RadrootsBackgroundTaskError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .unavailable, .schedulerFailure: .runtimeUnavailable
    }
  }

  private static func securityKey(
    _ error: RadrootsAppleSecurityError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidRequest: .invalidRequest
    case .permissionDenied: .permissionDenied
    case .userCancelled: .operationCancelled
    case .notFound, .transientFailure, .unavailable, .permanentFailure,
         .keychainFailure:
      .secureStateUnavailable
    }
  }

  private static func mobileStoreKey(
    _ error: RadrootsAppleMobileStoreError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidPublicKey: .invalidRequest
    case .protectedDataUnavailable, .invalidDirectoryLayout, .fileSystemFailure:
      .secureStateUnavailable
    }
  }

  private static func verifiedArtifactKey(
    _ error: RadrootsVerifiedArtifactAccessError
  ) -> TeraUserMessageKey {
    switch error {
    case .invalidDescriptor: .invalidRequest
    case .protectedDataUnavailable: .secureStateUnavailable
    case .artifactUnavailable, .artifactCorrupt, .fileSystemFailure:
      .fileOperationFailed
    }
  }
}
