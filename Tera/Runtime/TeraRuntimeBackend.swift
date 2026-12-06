import Foundation

protocol TeraRuntimeSubscriptionToken: Sendable {
  func cancel() async
}

protocol TeraRuntimeBackend: Sendable {
  func authorVisibility() async throws -> TeraAuthorVisibilityPolicy
  func setAuthorVisibility(author: String, visibility: TeraAuthorVisibility) async throws -> TeraAuthorVisibilityPolicy
  func prepareRetractionForKeyRemoval(_ request: TeraKeyRemovalRequest) async throws
  func cleanupMediaCache(context: TeraLocalNetwork) async throws -> TeraMediaCacheCleanup
  func restoreStatus() async throws -> TeraRestoreStatus?
  func reconcileRestoredTarget(_ target: TeraRestoreTarget) async throws
  func reviewRestoredWork() async throws -> String
  func resumeRestoredWork(reviewedInventory: String) async throws
  func nativeRecoveryStatus(key: String) async throws -> TeraNativeRecoveryStatus?
  func nativeRecoverySchedule() async throws -> TeraNativeRecoverySchedule
  func advanceNativeRecoverySchedule(expected: TeraNativeRecoverySchedule, after: String?) async throws -> TeraNativeRecoverySchedule
  func reportNativeRecoveryStatus(key: String, reason: TeraNativeRecoveryReason) async throws -> TeraNativeRecoveryStatus?
  func recoveryPage(limit: UInt16, cursor: String?) async throws -> TeraRecoveryPage
  func recoverNativeUpload(_ receipt: TeraRecoveryUploadReceipt, media: TeraPreparedMediaHandle) async throws -> TeraRecoveryCompletionReceipt
  func recoveryParent(key: String) async throws -> TeraRecoveryEntry?
  func reserveSubmissionID() async throws -> String
  func reserveSubmission(request: TeraSubmissionRequest) async throws -> TeraSubmissionReservation
  func prepareSubmission(request: TeraSubmissionRequest, media: [TeraPreparedMediaHandle]) async throws -> TeraSubmissionStatus
  func recoverSubmission(request: TeraSubmissionRequest) async throws -> TeraSubmissionStatus?
  func submissionStatus(request: TeraSubmissionRequest) async throws -> TeraSubmissionStatus
  func requestSubmissionStop(request: TeraSubmissionRequest) async throws -> TeraSubmissionStatus
  func reconcileSubmissionLocal(request: TeraSubmissionRequest, context: TeraLocalNetwork) async throws -> TeraSubmissionStatus
  func advanceSubmission(request: TeraSubmissionRequest, expectedRevision: UInt64) async throws -> TeraSubmissionStatus
  func listSubmissions(scope: TeraComposerScope, limit: UInt16, cursor: String?) async throws -> TeraSubmissionPage
  func prepareSubmissionUpload(input: TeraSubmissionMediaRequest) async throws -> TeraSubmissionUploadJob
  func uploadSubmissionMedia(input: TeraSubmissionMediaRequest) async throws -> TeraSubmissionStatus
  func renewSubmissionUpload(input: TeraSubmissionMediaRequest, renewal: TeraSubmissionUploadRenewal) async throws -> TeraSubmissionUploadJob
  func renewSubmissionMedia(input: TeraSubmissionMediaRequest, renewal: TeraSubmissionUploadRenewal) async throws -> TeraSubmissionStatus
  func completeSubmissionUpload(input: TeraSubmissionMediaRequest, response: TeraAddBackgroundUploadReceipt) async throws -> TeraSubmissionStatus
  func reserveComposerID() async throws -> String
  func saveComposer(request: TeraComposerSaveRequest) async throws -> TeraComposerSaveReceipt
  func loadComposer(scope: TeraComposerScope, id: String) async throws -> TeraComposerDraft
  func listComposers(scope: TeraComposerScope, limit: UInt16, cursor: String?) async throws -> TeraComposerPage
  func legacyDraftPage(limit: UInt16, cursor: String?) async throws -> TeraLegacyDraftPage
  func snapshot() async throws -> TeraRuntimeSnapshot
  func todayPage(request: TeraTodayPageRequest) async throws -> TeraTodayPage
  func reconcileToday(request: TeraTodayReconcileRequest) async throws -> TeraTodayPage
  func refreshToday(
    context: TeraLocalNetwork,
    nowUnixSeconds: UInt64,
    update: TeraTodayProjectionUpdate,
    backfillCursor: String?
  ) async throws -> TeraTodaySyncReceipt
  func search(query: String, request: TeraTodayPageRequest) async throws -> TeraSearchPage
  func me(request: TeraTodayPageRequest) async throws -> TeraMePage
  func threadPage(context: TeraLocalNetwork, limit: UInt16, cursor: String) async throws -> TeraThreadPage
  func retrieveMedia(
    context: TeraLocalNetwork,
    reference: TeraMediaReference
  ) async throws -> TeraVerifiedMediaArtifact
  func verifiedMediaArtifact(
    context: TeraLocalNetwork,
    artifactID: String
  ) async throws -> TeraVerifiedMediaArtifact?
  func invalidateMediaArtifact(
    context: TeraLocalNetwork,
    artifactID: String
  ) async throws -> Bool
  func addSchemas() async throws -> [TeraAddSchema]
  func saveAddIntent(
    input: TeraAddRuntimeInput,
    existingDraftID: String?,
    expectedRevision: UInt64?
  ) async throws -> TeraDraftStatus
  func saveRetractionDraft(
    id: String,
    input: TeraRetractionDraftInput,
    authoredAtUnixSeconds: UInt64,
    persistedAtUnixMilliseconds: UInt64
  ) async throws -> TeraDraftStatus
  func saveRevisionIntent(
    requestID: String,
    target: TeraRevisionTarget,
    replacement: TeraAddRuntimeInput
  ) async throws -> TeraRevisionStatus
  func revisionSourceForm(card: TeraTodayCard, sourceDraftID: String) async throws -> TeraAddForm
  func revisionStatus(operationID: String) async throws -> TeraRevisionStatus
  func advanceRevision(operationID: String) async throws -> TeraRevisionStatus
  func cancelRevision(operationID: String) async throws -> TeraRevisionStatus
  func draftStatus(id: String) async throws -> TeraDraftStatus
  func draftHeads(limit: UInt16) async throws -> [TeraDraftStatus]
  func queueAddIntent(
    id: String,
    expectedRevision: UInt64
  ) async throws -> TeraDraftStatus
  func recoverAddIntent(id: String) async throws -> TeraDraftStatus
  func uploadAddMediaIntent(input: TeraBlossomUploadIntent) async throws -> TeraDraftStatus
  func prepareAddMediaBackground(
    input: TeraBlossomUploadIntent
  ) async throws -> TeraNativeUploadJob
  func completeAddMediaBackground(
    input: TeraNativeUploadCompletion
  ) async throws -> TeraDraftStatus
  func probeBlossom() async throws -> TeraBlossomEvidence
  func mobileSettings() async throws -> TeraMobileSettings
  func replaceMobileSettings(
    input: TeraReplaceSettings
  ) async throws -> TeraSettingsTransition
  func applyIdentityCommand(
    expectedRevision: UInt64,
    command: TeraIdentityCommand
  ) async throws -> TeraSettingsTransition
  func profileEditor() async throws -> TeraProfileEditor
  func saveProfileEdit(input: TeraProfileEditInput) async throws -> TeraProfileStatus
  func profileStatus(operationID: String) async throws -> TeraProfileStatus
  func advanceProfile(operationID: String) async throws -> TeraProfileStatus
  func cancelProfile(operationID: String, expectedRevision: UInt64) async throws
    -> TeraProfileStatus
  func advanceDraft(id: String, expectedRevision: UInt64) async throws -> TeraDraftStatus
  func cancelAddIntent(
    id: String,
    expectedRevision: UInt64
  ) async throws -> TeraDraftStatus
  func subscribe(
    bufferCapacity: Int,
    receive: @escaping @Sendable (TeraRuntimeChange) async -> Void
  ) async throws -> any TeraRuntimeSubscriptionToken
  func shutdown() async throws -> TeraRuntimeShutdownReceipt
}

extension TeraRuntimeBackend {
  func prepareRetractionForKeyRemoval(_: TeraKeyRemovalRequest) async throws {
    throw addUnsupported()
  }

  func legacyDraftPage(limit _: UInt16, cursor _: String?) async throws -> TeraLegacyDraftPage {
    throw addUnsupported()
  }

  func reserveComposerID() async throws -> String {
    throw addUnsupported()
  }

  func saveComposer(request _: TeraComposerSaveRequest) async throws -> TeraComposerSaveReceipt {
    throw addUnsupported()
  }

  func loadComposer(scope _: TeraComposerScope, id _: String) async throws -> TeraComposerDraft {
    throw addUnsupported()
  }

  func listComposers(scope _: TeraComposerScope, limit _: UInt16, cursor _: String?) async throws -> TeraComposerPage {
    throw addUnsupported()
  }

  func reconcileToday(request _: TeraTodayReconcileRequest) async throws -> TeraTodayPage {
    throw supportUnsupported()
  }

  private func supportUnsupported() -> TeraRuntimeFailure {
    .local(
      operation: "runtime.support",
      code: "ios.support.unsupported",
      safeMessage: "This supporting surface is unavailable in the current runtime."
    )
  }

  private func addUnsupported() -> TeraRuntimeFailure {
    .local(
      operation: "runtime.add",
      code: "ios.add.unsupported",
      safeMessage: "Add is unavailable in this runtime."
    )
  }

  func addSchemas() async throws -> [TeraAddSchema] {
    throw addUnsupported()
  }

  func saveAddIntent(
    input _: TeraAddRuntimeInput,
    existingDraftID _: String?,
    expectedRevision _: UInt64?
  ) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func saveRetractionDraft(
    id _: String,
    input _: TeraRetractionDraftInput,
    authoredAtUnixSeconds _: UInt64,
    persistedAtUnixMilliseconds _: UInt64
  ) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func saveRevisionIntent(
    requestID _: String,
    target _: TeraRevisionTarget,
    replacement _: TeraAddRuntimeInput
  ) async throws -> TeraRevisionStatus {
    throw addUnsupported()
  }

  func revisionSourceForm(card _: TeraTodayCard, sourceDraftID _: String) async throws -> TeraAddForm {
    throw addUnsupported()
  }

  func revisionStatus(operationID _: String) async throws -> TeraRevisionStatus {
    throw addUnsupported()
  }

  func advanceRevision(operationID _: String) async throws -> TeraRevisionStatus {
    throw addUnsupported()
  }

  func cancelRevision(operationID _: String) async throws -> TeraRevisionStatus {
    throw addUnsupported()
  }

  func draftStatus(id _: String) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func draftHeads(limit _: UInt16) async throws -> [TeraDraftStatus] {
    throw addUnsupported()
  }

  func queueAddIntent(
    id _: String,
    expectedRevision _: UInt64
  ) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func recoverAddIntent(id _: String) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func uploadAddMediaIntent(input _: TeraBlossomUploadIntent) async throws
    -> TeraDraftStatus
  {
    throw addUnsupported()
  }

  func prepareAddMediaBackground(
    input _: TeraBlossomUploadIntent
  ) async throws -> TeraNativeUploadJob {
    throw addUnsupported()
  }

  func completeAddMediaBackground(
    input _: TeraNativeUploadCompletion
  ) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func probeBlossom() async throws -> TeraBlossomEvidence {
    throw supportUnsupported()
  }

  func mobileSettings() async throws -> TeraMobileSettings {
    throw supportUnsupported()
  }

  func replaceMobileSettings(
    input _: TeraReplaceSettings
  ) async throws -> TeraSettingsTransition {
    throw supportUnsupported()
  }

  func applyIdentityCommand(
    expectedRevision _: UInt64,
    command _: TeraIdentityCommand
  ) async throws -> TeraSettingsTransition {
    throw supportUnsupported()
  }

  func profileEditor() async throws -> TeraProfileEditor {
    throw supportUnsupported()
  }

  func saveProfileEdit(input _: TeraProfileEditInput) async throws -> TeraProfileStatus {
    throw supportUnsupported()
  }

  func profileStatus(operationID _: String) async throws -> TeraProfileStatus {
    throw supportUnsupported()
  }

  func advanceProfile(operationID _: String) async throws -> TeraProfileStatus {
    throw supportUnsupported()
  }

  func cancelProfile(operationID _: String, expectedRevision _: UInt64) async throws
    -> TeraProfileStatus
  {
    throw supportUnsupported()
  }

  func advanceDraft(id _: String, expectedRevision _: UInt64) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func cancelAddIntent(
    id _: String,
    expectedRevision _: UInt64
  ) async throws -> TeraDraftStatus {
    throw addUnsupported()
  }

  func search(query _: String, request _: TeraTodayPageRequest) async throws -> TeraSearchPage {
    throw supportUnsupported()
  }

  func me(request _: TeraTodayPageRequest) async throws -> TeraMePage {
    throw supportUnsupported()
  }

  func threadPage(context _: TeraLocalNetwork, limit _: UInt16, cursor _: String) async throws -> TeraThreadPage {
    throw supportUnsupported()
  }

  func retrieveMedia(
    context _: TeraLocalNetwork,
    reference _: TeraMediaReference
  ) async throws -> TeraVerifiedMediaArtifact {
    throw supportUnsupported()
  }

  func verifiedMediaArtifact(
    context _: TeraLocalNetwork,
    artifactID _: String
  ) async throws -> TeraVerifiedMediaArtifact? {
    throw supportUnsupported()
  }

  func invalidateMediaArtifact(
    context _: TeraLocalNetwork,
    artifactID _: String
  ) async throws -> Bool {
    throw supportUnsupported()
  }
}

struct TeraRuntimeBackendStart: Sendable {
  let backend: any TeraRuntimeBackend
  let snapshot: TeraRuntimeSnapshot
}

typealias TeraRuntimeBackendFactory =
  @Sendable (
    TeraRuntimeLaunchConfiguration
  ) async throws -> TeraRuntimeBackendStart
