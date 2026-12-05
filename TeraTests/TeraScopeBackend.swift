import Foundation
@testable import TeraApp

actor TeraScopeBackend: TeraRuntimeBackend {
  let visibilityStorage = VisibilityTestStorage()
  let restoreStorage = RestoreTestStorage()
  let recoveryScheduleStorage = NativeRecoveryScheduleTestStorage()
  var nativeRepairValues: [String: TeraNativeRecoveryStatus] = [:]
  enum Call: Hashable { case snapshot, schemas, drafts, save, composer, composerLoad, composerList, legacyPage, draftStatus, probe, page, reconcile, refresh, search, me, thread, subscribe, media, invalidate, cacheCleanup }
  struct Pending {
    let pause: ResourceTestPause
    let failure: TeraRuntimeFailure?
  }

  private(set) var value = TeraScopeFixtures.snapshot()
  private let composerStorage = ComposerTestStorage()
  private var composerPages: [String: TeraComposerPage] = [:]
  private var legacyPages: [String: TeraLegacyDraftPage] = [:]
  private(set) var recoveryLimits: [UInt16] = []
  private var pending: [Call: [Pending]] = [:]
  private(set) var counts: [Call: Int] = [:]
  private var receivers: [@Sendable (TeraRuntimeChange) async -> Void] = []
  private(set) var tokens: [ResourceTestToken] = []
  private(set) var lastMeContext: TeraLocalNetwork?
  private(set) var lastSearchPageRequest: TeraTodayPageRequest?
  private(set) var lastMePageRequest: TeraTodayPageRequest?
  private var drafts: [TeraDraftStatus] = [TeraScopeFixtures.draft("old")]
  private var media: TeraVerifiedMediaArtifact
  private var pages: [String: TeraTodayPage] = [:]
  private var meCards = [TeraScopeFixtures.card("old")]
  private var meProfile: TeraProfileSummary?
  private var searchResults: [TeraSearchResult]?
  private var searchCursor: String?
  private var meCursor: String?
  private var suppliedThreadPage: TeraThreadPage?
  private var cacheCleanupResult = TeraMediaCacheCleanup(invalidatedEntries: 2, retainedCandidates: 1, remainingEntries: 3)
  private var revision: UInt64 = 0
  private var syncReceipt: TeraTodaySyncReceipt?
  var recoveryCompletion: (@Sendable (TeraRecoveryUploadReceipt, TeraPreparedMediaHandle) async throws -> TeraRecoveryCompletionReceipt)?
  private var legacyCompletionFailure: TeraRuntimeFailure?

  func failLegacyCompletion(with error: TeraRuntimeFailure) {
    legacyCompletionFailure = error
  }

  func completeAddMediaBackground(input _: TeraNativeUploadCompletion) throws -> TeraDraftStatus {
    throw legacyCompletionFailure ?? TeraComposerAcknowledgment.unconfirmed
  }

  func setRecoveryCompletion(_ value: @escaping @Sendable (TeraRecoveryUploadReceipt, TeraPreparedMediaHandle) async throws -> TeraRecoveryCompletionReceipt) {
    recoveryCompletion = value
  }

  func recoveryParent(key: String) -> TeraRecoveryEntry? {
    drafts.first(where: { $0.id == key }).map { .init(key: $0.id, revision: $0.revision, owner: .legacy) }
  }

  func recoverNativeUpload(_ receipt: TeraRecoveryUploadReceipt, media: TeraPreparedMediaHandle) async throws -> TeraRecoveryCompletionReceipt {
    guard let recoveryCompletion else { throw TeraComposerAcknowledgment.unconfirmed }
    return try await recoveryCompletion(receipt, media)
  }

  private var reconciliationCards: [TeraTodayCard]?
  private var reconciliationGeneration: UInt64 = 1
  private(set) var reconciliationRequests: [TeraTodayReconcileRequest] = []
  private(set) var pageRequests: [TeraTodayPageRequest] = []

  init() throws {
    media = try TeraScopeFixtures.artifact("a")
  }

  func pause(_ call: Call, fails: Bool = false, failure: TeraRuntimeFailure? = nil) -> ResourceTestPause {
    let pause = ResourceTestPause()
    pending[call, default: []].append(Pending(pause: pause, failure: failure ?? (fails ? TeraScopeFixtures.failure() : nil)))
    return pause
  }

  func configure(_ value: TeraRuntimeSnapshot) {
    self.value = value
  }

  func setSyncReceipt(_ receipt: TeraTodaySyncReceipt) {
    syncReceipt = receipt
  }

  func setDrafts(_ values: [TeraDraftStatus]) {
    drafts = values
  }

  func setMedia(_ value: TeraVerifiedMediaArtifact) {
    media = value
  }

  func setPage(_ value: TeraTodayPage, cursor: String = "first") {
    pages[cursor] = value
  }

  func setMeProfile(_ value: TeraProfileSummary) {
    meProfile = value
  }

  func setMeCards(_ values: [TeraTodayCard], nextCursor: String? = nil) {
    meCards = values
    meCursor = nextCursor
  }

  func setSearchResults(_ values: [TeraSearchResult], nextCursor: String? = nil) {
    searchResults = values
    searchCursor = nextCursor
  }

  func setThreadPage(_ value: TeraThreadPage) {
    suppliedThreadPage = value
  }

  func setReconciliation(_ cards: [TeraTodayCard], generation: UInt64) {
    reconciliationCards = cards
    reconciliationGeneration = generation
  }

  func reconcileToday(request: TeraTodayReconcileRequest) async throws -> TeraTodayPage {
    reconciliationRequests.append(request)
    let saved = pages.isEmpty ? [TeraScopeFixtures.card(request.context.relayURLs.first ?? "none")] : pages.values.flatMap(\.items)
    let values = reconciliationCards ?? saved
    var seen = Set<String>()
    let items = values.filter { request.cardIDs.contains($0.id) && seen.insert($0.id).inserted }
    let generation = reconciliationGeneration
    try await wait(.reconcile)
    if let expected = request.expectedGeneration, expected != generation {
      throw TeraRuntimeFailure.local(operation: "test", code: "today_cursor_invalid", safeMessage: "Changed")
    }
    return TeraTodayPage(asOfUnixSeconds: request.asOfUnixSeconds, items: items, nextCursor: nil, projectionGeneration: generation, calendar: request.calendar)
  }

  private func wait(_ call: Call) async throws {
    counts[call, default: 0] += 1
    guard var queue = pending[call], !queue.isEmpty else { return }
    let next = queue.removeFirst()
    pending[call] = queue
    await next.pause.wait()
    if let failure = next.failure {
      throw failure
    }
  }

  func snapshot() async throws -> TeraRuntimeSnapshot {
    let snapshot = value
    try await wait(.snapshot)
    return snapshot
  }

  func addSchemas() async throws -> [TeraAddSchema] {
    let schemas = TeraAddSchemaFixtures.schemas()
    try await wait(.schemas)
    return schemas
  }

  func draftHeads(limit _: UInt16) async throws -> [TeraDraftStatus] {
    let result = drafts
    try await wait(.drafts)
    return result
  }

  func saveAddIntent(
    input: TeraAddRuntimeInput, existingDraftID _: String?, expectedRevision: UInt64?
  ) async throws -> TeraDraftStatus {
    let result = TeraScopeFixtures.draft(input.form.content, revision: (expectedRevision ?? 0) + 1)
    try await wait(.save)
    drafts = [result]
    return result
  }

  func reserveComposerID() async -> String {
    await composerStorage.reserve()
  }

  func saveComposer(request: TeraComposerSaveRequest) async throws -> TeraComposerSaveReceipt {
    try await wait(.composer)
    return try await composerStorage.save(request)
  }

  func loadComposer(scope: TeraComposerScope, id: String) async throws -> TeraComposerDraft {
    let saved = try await composerStorage.load(scope, id: id)
    try await wait(.composerLoad)
    return saved
  }

  func setComposerPage(_ page: TeraComposerPage, cursor: String = "first") {
    composerPages[cursor] = page
  }

  func setLegacyPage(_ page: TeraLegacyDraftPage, cursor: String = "first") {
    legacyPages[cursor] = page
  }

  func listComposers(scope: TeraComposerScope, limit: UInt16, cursor: String?) async throws -> TeraComposerPage {
    recoveryLimits.append(limit)
    let result = composerPages[cursor ?? "first"] ?? TeraComposerPage(scope: scope, entries: [], nextCursor: nil)
    try await wait(.composerList)
    return result
  }

  func legacyDraftPage(limit: UInt16, cursor: String?) async throws -> TeraLegacyDraftPage {
    recoveryLimits.append(limit)
    let result = legacyPages[cursor ?? "first"] ?? TeraLegacyDraftPage(authorPublicKey: value.identity.publicKeyHex, entries: [], nextCursor: nil)
    try await wait(.legacyPage)
    return result
  }

  func draftStatus(id: String) async throws -> TeraDraftStatus {
    guard let result = drafts.first(where: { $0.id == id }) else { throw TeraScopeFixtures.failure() }
    try await wait(.draftStatus)
    return result
  }

  func probeBlossom() async throws -> TeraBlossomEvidence {
    let fingerprint = value.blossomConfiguration?.configFingerprint ?? ""
    try await wait(.probe)
    return TeraBlossomEvidence(
      schemaVersion: 2, origin: "http://127.0.0.1:3000", configFingerprint: fingerprint,
      state: "reachable", lastSuccessfulState: "probe", transportSecurity: "loopback_plaintext",
      observedAtUnixMilliseconds: 1, httpStatus: 200, errorCode: nil, serverErrorCode: nil,
      errorPhase: nil, retryable: false, possibleOrphan: false, attempts: 1
    )
  }

  func todayPage(request: TeraTodayPageRequest) async throws -> TeraTodayPage {
    pageRequests.append(request)
    let result = pages[request.cursor ?? "first"] ?? TeraTodayPage(asOfUnixSeconds: 1, items: [TeraScopeFixtures.card(request.context.relayURLs.first ?? "none")], nextCursor: nil, calendar: TeraScopeFixtures.viewerCalendar(asOf: 1))
    try await wait(.page)
    return result
  }

  private(set) var lastBackfillCursor: String?

  func refreshToday(
    context _: TeraLocalNetwork, nowUnixSeconds _: UInt64, update: TeraTodayProjectionUpdate,
    backfillCursor: String?
  ) async throws -> TeraTodaySyncReceipt {
    lastBackfillCursor = backfillCursor
    let result = syncReceipt ?? TeraTodaySyncFixtures.receipt(update: update)
    try await wait(.refresh)
    return result
  }

  func retrieveMedia(context _: TeraLocalNetwork, reference _: TeraMediaReference) async throws -> TeraVerifiedMediaArtifact {
    let result = media
    try await wait(.media)
    return result
  }

  func cleanupMediaCache(context _: TeraLocalNetwork) async throws -> TeraMediaCacheCleanup {
    try await wait(.cacheCleanup)
    return cacheCleanupResult
  }

  func invalidateMediaArtifact(context _: TeraLocalNetwork, artifactID _: String) async throws -> Bool {
    try await wait(.invalidate)
    return true
  }

  func subscribe(
    bufferCapacity _: Int, receive: @escaping @Sendable (TeraRuntimeChange) async -> Void
  ) async throws -> any TeraRuntimeSubscriptionToken {
    let token = ResourceTestToken()
    receivers.append(receive)
    tokens.append(token)
    try await wait(.subscribe)
    return token
  }

  func emit(
    _ kind: TeraRuntimeChangeKind,
    delivery: TeraRuntimeChangeDelivery = .change,
    context: TeraLocalNetwork? = nil,
    exhausted: Bool = false
  ) async {
    revision += 1
    let emittedRevision = revision
    for receive in receivers {
      await receive(TeraRuntimeChange(
        schemaVersion: 3,
        scope: TeraRuntimeChangeScope(publicKey: String(repeating: "a", count: 64), sourceGeneration: String(repeating: "a", count: 64), context: context),
        epoch: String(repeating: "1", count: 32),
        revision: TeraProjectionRevision(rawValue: exhausted ? nil : emittedRevision),
        delivery: delivery, kind: kind, entityID: nil
      ))
    }
  }

  func shutdown() -> TeraRuntimeShutdownReceipt {
    TeraRuntimeShutdownReceipt(state: "closed", alreadyClosed: false)
  }
}

extension TeraScopeBackend {
  func search(query: String, request: TeraTodayPageRequest) async throws -> TeraSearchPage {
    lastSearchPageRequest = request
    let results = searchResults ?? [TeraSearchResult(type: .card, id: query, card: TeraScopeFixtures.card(query), profile: nil)]
    let page = TeraSearchPage(results: results, nextCursor: searchCursor)
    try await wait(.search)
    return page
  }

  func me(request: TeraTodayPageRequest) async throws -> TeraMePage {
    lastMeContext = request.context
    lastMePageRequest = request
    let snapshot = TeraMeSnapshot(publicKey: value.identity.publicKeyHex, profile: meProfile, cards: meCards)
    let page = TeraMePage(snapshot: snapshot, nextCursor: meCursor)
    try await wait(.me)
    return page
  }

  func threadPage(context _: TeraLocalNetwork, limit _: UInt16, cursor _: String) async throws -> TeraThreadPage {
    let page = suppliedThreadPage
    try await wait(.thread)
    guard let page else {
      throw TeraRuntimeFailure.local(operation: "thread", code: "fixture_missing", safeMessage: "Thread fixture unavailable.")
    }
    return page
  }

  func setCacheCleanupResult(_ value: TeraMediaCacheCleanup) {
    cacheCleanupResult = value
  }
}
