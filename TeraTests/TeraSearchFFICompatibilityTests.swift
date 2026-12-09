import CryptoKit
@testable import TeraApp
import TeraKitBindings
import UIKit
import XCTest

final class TeraSearchFFICompatibilityTests: XCTestCase {
  func testInstalledSupportingReadsPageThroughLocalCardsProfilesAndReplies() async throws {
    let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let (runtime, author) = try await openSupportingReadFixture(at: data)
    let context = network(authors: [])
    let first = try await runtime.phase1SearchPage(
      context: context, query: "garden", limit: 1, asOfUnixS: 1_800_000_000, cursor: nil, viewerTimeZone: "UTC"
    )
    let root = try XCTUnwrap(first.results.first?.card)
    XCTAssertEqual(root.content, "Garden new")
    let next = try XCTUnwrap(first.nextCursor)
    do {
      _ = try await runtime.phase1SearchPage(
        context: context, query: "different", limit: 1, asOfUnixS: nil, cursor: next, viewerTimeZone: nil
      )
      XCTFail("A cursor must remain bound to its matching query")
    } catch let TeraAppError.Failure(report) {
      XCTAssertEqual(report.code, "today_cursor_invalid")
    }
    let remainder = try await runtime.phase1SearchPage(
      context: context, query: "Garden", limit: 2, asOfUnixS: nil, cursor: next, viewerTimeZone: nil
    )
    XCTAssertEqual(remainder.results.first?.card?.content, "Garden old")
    XCTAssertEqual(remainder.results.last?.profile?.name, "Garden fixture")
    XCTAssertNil(remainder.nextCursor)

    let me = try await runtime.phase1MePage(
      context: context, limit: 1, asOfUnixS: 1_800_000_000, cursor: nil, viewerTimeZone: "UTC"
    )
    XCTAssertEqual(me.snapshot.publicKey, author)
    XCTAssertEqual(me.snapshot.cards.map(\.content), ["Garden new"])
    let older = try await runtime.phase1MePage(
      context: context, limit: 1, asOfUnixS: nil, cursor: XCTUnwrap(me.nextCursor), viewerTimeZone: nil
    )
    XCTAssertEqual(older.snapshot.cards.map(\.content), ["Garden old"])
    XCTAssertNil(older.nextCursor)

    XCTAssertEqual(root.thread.count, 8)
    let replies = try await runtime.phase1TodayThreadPage(
      context: context, limit: 8, cursor: XCTUnwrap(root.threadNextCursor)
    )
    XCTAssertEqual(replies.cardId, root.cardId)
    XCTAssertEqual(replies.items.count, 2)
    XCTAssertEqual(Set((root.thread + replies.items).map(\.content)), Set((0 ..< 10).map { "Reply \($0)" }))
    XCTAssertNil(replies.nextCursor)
    _ = try await runtime.shutdown()
  }

  @MainActor
  func testClosedRuntimeReopensReadableCachedTodayAndRecordsNativeResourceSamples() async throws {
    let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let author = try copySupportingReadFixture(to: data)
    let signer = ComposerForbiddenSigner()
    let configuration = cachedStartupConfiguration(data: data, author: author, signer: signer)
    try await Self.prepareCachedToday(configuration: configuration, data: data)

    let progress = TeraNativeTimingReceipt(.cachedStartup, warmups: 1, measured: 3)
    let frameProbe = CachedStartupDisplayProbe()
    defer {
      frameProbe.stop()
      progress.observeDisplay(frameProbe.intervals)
      progress.attach(to: self)
    }
    try await verifyCachedReadWithoutWrite(configuration: configuration, data: data)
    progress.comparedCachedReadDatabaseAndWAL = true
    frameProbe.start()
    await TeraScopeFixtures.eventually { !frameProbe.intervals.isEmpty }
    for index in 0 ..< 4 {
      try await measureCachedRead(configuration: configuration, index: index, progress: progress)
      await TeraScopeFixtures.eventually { progress.observeDisplay(frameProbe.intervals) }
    }
    try progress.validate()
    let signingRequests = await signer.requests
    XCTAssertEqual(signingRequests, 0)
  }

  private func openSupportingReadFixture(at data: URL) async throws -> (TeraRuntime, String) {
    let author = try copySupportingReadFixture(to: data)
    return try await (Self.openSupportingReadRuntime(at: data, author: author), author)
  }

  private func copySupportingReadFixture(to data: URL) throws -> String {
    let input = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "supporting_reads_v1", withExtension: nil))
    let author = try String(contentsOf: input.appendingPathComponent("public-key.txt"), encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    let owner = fixtureOwner(at: data, author: author)
    try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
    for database in ["runtime.sqlite", "private.sqlite"] {
      try FileManager.default.copyItem(at: input.appendingPathComponent(database), to: owner.appendingPathComponent(database))
    }
    return author
  }

  private func fixtureOwner(at data: URL, author: String) -> URL {
    data.appendingPathComponent("radroots/users/\(author)", isDirectory: true)
  }

  private static func openSupportingReadRuntime(at data: URL, author: String) async throws -> TeraRuntime {
    try await TeraRuntime.open(
      applicationSupportDirectory: data.path, publicKeyHex: author, sourceGenerationHex: String(repeating: "04", count: 32),
      sourceGenerationCreatedAtUnixMs: 1_800_000_000_000, protectedData: .available
    )
  }

  func testInstalledContextEnforcesAggregateAdmission() async throws {
    let fixture = try MediaOwnershipFixture()
    defer { fixture.remove() }
    let runtime = try await fixture.runtime()
    let authors = (0 ..< 4096).map { index in
      let suffix = String(index, radix: 16)
      return String(repeating: "0", count: 64 - suffix.count) + suffix
    }
    let context = network(authors: authors)
    XCTAssertEqual(try runtime.phase1LocalNetwork(context: context).followedAuthors, authors)
    for invalid in [
      authors + [String(repeating: "0", count: 60) + "1000"],
      [String(repeating: "a", count: 64), String(repeating: "a", count: 64)],
      [String(repeating: "A", count: 64)], [String(repeating: "x", count: 262_145)],
    ] {
      do {
        _ = try await runtime.phase1Search(context: network(authors: invalid), query: "carrot", limit: 20, asOfUnixS: 1_800_000_000, viewerTimeZone: "UTC")
        XCTFail("Invalid public context must fail before query execution")
      } catch let TeraAppError.Failure(report) {
        XCTAssertEqual(report.code, "invalid_local_network")
        XCTAssertFalse(report.retryable)
        XCTAssertEqual(report.recoveryActions, ["correct_input"])
      }
    }
    _ = try await runtime.shutdown()
    do {
      _ = try await runtime.phase1Search(context: context, query: "carrot", limit: 20, asOfUnixS: 1_800_000_000, viewerTimeZone: "UTC")
      XCTFail("Valid-context closed runtime retains lifecycle precedence")
    } catch let TeraAppError.Failure(report) {
      XCTAssertEqual(report.code, "client_closed")
    }
  }

  func testHostContextDebugRedactsRawFields() {
    let context = TeraLocalNetwork(
      schemaVersion: 1, id: "private-id-sentinel", label: "private-label-sentinel",
      relayURLs: ["wss://private-relay-sentinel.example"], locality: "private-location-sentinel",
      followedAuthors: [String(repeating: "a", count: 64)], generation: 7
    )
    let debug = String(reflecting: context)
    for sentinel in [context.id, context.label, context.relayURLs[0], context.locality ?? "", context.followedAuthors[0]] {
      XCTAssertFalse(debug.contains(sentinel))
    }
    XCTAssertTrue(debug.contains("relayCount: 1"))
    XCTAssertTrue(debug.contains("followedAuthorCount: 1"))
    XCTAssertTrue(debug.contains("generation: 7"))
    XCTAssertEqual(context.label, "private-label-sentinel")
  }

  private func network(authors: [String]) -> FfiLocalNetworkRecord {
    FfiLocalNetworkRecord(
      schemaVersion: 1, id: "nearby", label: "Nearby", relayUrls: ["wss://relay.example"],
      locality: nil, followedAuthors: authors, generation: 1
    )
  }

  func testInstalledSearchEnforcesRawAndNormalizedByteAdmission() async throws {
    let fixture = try MediaOwnershipFixture()
    defer { fixture.remove() }
    let runtime = try await fixture.runtime()
    let context = FfiLocalNetworkRecord(
      schemaVersion: 1, id: "nearby", label: "Nearby", relayUrls: ["wss://relay.example"],
      locality: nil, followedAuthors: [], generation: 1
    )
    _ = try await runtime.phase1RefreshToday(context: context, nowUnixS: 1_800_000_000, update: .rebuild)
    for query in [
      String(repeating: "x", count: 257), String(repeating: "é", count: 128) + "a",
      String(repeating: " ", count: 1_048_576) + "carrots", String(repeating: "x", count: 1_048_576),
      "   ", "\ncarrots", "carrots\0", String(repeating: "İ", count: 86),
    ] {
      do {
        _ = try await runtime.phase1Search(context: context, query: query, limit: 20, asOfUnixS: 1_800_000_000, viewerTimeZone: "UTC")
        XCTFail("Invalid query of \(query.utf8.count) raw bytes must fail at the installed boundary")
      } catch let TeraAppError.Failure(report) {
        XCTAssertEqual(report.code, "today_invalid_request")
        XCTAssertFalse(report.retryable)
        XCTAssertEqual(report.recoveryActions, ["correct_input"])
      }
    }
    for query in [
      String(repeating: "x", count: 256), String(repeating: "é", count: 128),
      String(repeating: "İ", count: 85) + "a", "  CARROT  ",
    ] {
      let results = try await runtime.phase1Search(context: context, query: query, limit: 20, asOfUnixS: 1_800_000_000, viewerTimeZone: "UTC")
      XCTAssertTrue(results.isEmpty)
    }
    _ = try await runtime.shutdown()
    do {
      _ = try await runtime.phase1Search(context: context, query: String(repeating: "x", count: 257), limit: 20, asOfUnixS: 1_800_000_000, viewerTimeZone: "UTC")
      XCTFail("Closed runtime admission must retain precedence")
    } catch let TeraAppError.Failure(report) {
      XCTAssertEqual(report.code, "client_closed")
    }
  }
}

extension TeraSearchFFICompatibilityTests {
  @MainActor
  private func measureCachedRead(configuration: TeraRuntimeLaunchConfiguration, index: Int,
                                 progress: TeraNativeTimingReceipt) async throws
  {
    let client = TeraRuntimeClient.production()
    do {
      let store = try await progress.capture {
        let snapshot = try await client.start(configuration: configuration)
        return try await readableCachedStore(client: client, snapshot: snapshot, index: index)
      }
      store.stop()
    } catch {
      _ = try await client.stop()
      throw error
    }
    _ = try await client.stop()
  }

  @MainActor
  private func readableCachedStore(client: TeraRuntimeClient, snapshot: TeraRuntimeSnapshot, index: Int) async throws -> TeraTodayStore {
    let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    let store = TeraTodayStore(runtimeClient: client, clock: .fixed(unixSeconds: 1_800_000_000 + UInt64(index)),
                               viewerTimeZone: { zone })
    store.configure(snapshot: snapshot)
    await store.reload(refreshProjection: false)
    guard store.presentation.content == .available, store.cards.map(\.content) == ["Garden new", "Garden old"] else {
      store.stop()
      throw TeraNativeTimingError.effectMissing
    }
    return store
  }

  @MainActor
  private func verifyCachedReadWithoutWrite(configuration: TeraRuntimeLaunchConfiguration, data: URL) async throws {
    let client = TeraRuntimeClient.production()
    let owner = fixtureOwner(at: data, author: configuration.publicKeyHex)
    do {
      let snapshot = try await client.start(configuration: configuration)
      let before = try runtimeCacheFingerprint(at: owner)
      let store = try await readableCachedStore(client: client, snapshot: snapshot, index: 0)
      defer { store.stop() }
      guard try runtimeCacheFingerprint(at: owner) == before else {
        throw TeraNativeTimingError.effectMissing
      }
    } catch {
      _ = try await client.stop()
      throw error
    }
    _ = try await client.stop()
  }

  private func runtimeCacheFingerprint(at owner: URL) throws -> [Data?] {
    let database = try Data(contentsOf: owner.appendingPathComponent("runtime.sqlite"), options: .mappedIfSafe)
    guard !database.isEmpty else { throw TeraNativeTimingError.effectMissing }
    let wal = owner.appendingPathComponent("runtime.sqlite-wal")
    let walDigest: Data? = if FileManager.default.fileExists(atPath: wal.path) {
      try Data(SHA256.hash(data: Data(contentsOf: wal, options: .mappedIfSafe)))
    } else {
      nil
    }
    return [Data(SHA256.hash(data: database)), walDigest]
  }

  private static func prepareCachedToday(configuration: TeraRuntimeLaunchConfiguration, data: URL) async throws {
    let client = TeraRuntimeClient.production()
    let selection = try await client.start(configuration: configuration)
    let context = TeraLocalNetwork.defaultContext(snapshot: selection)
    _ = try await client.stop()
    let runtime = try await openSupportingReadRuntime(at: data, author: configuration.publicKeyHex)
    let receipt = try await runtime.phase1RefreshToday(context: context.generatedValue, nowUnixS: 1_800_000_000, update: .rebuild)
    XCTAssertEqual(receipt.visibleCards, 2)
    _ = try await runtime.shutdown()
  }

  private func cachedStartupConfiguration(data: URL, author: String, signer: ComposerForbiddenSigner) -> TeraRuntimeLaunchConfiguration {
    TeraRuntimeLaunchConfiguration(
      applicationSupportDirectory: data.path, publicKeyHex: author,
      sourceGenerationHex: String(repeating: "04", count: 32), sourceGenerationCreatedAtUnixMilliseconds: 1_800_000_000_000,
      protectedData: .available, networkProfile: .publicNetwork, writableRelays: ["wss://relay.example"], blossom: nil,
      app: TeraRuntimeAppMetadata(bundleIdentifier: "test.cached-today", version: "1", buildNumber: "1", buildSHA: nil),
      signerGeneration: "cached-today", signer: signer, adoptBootstrapSettings: false
    )
  }
}

@MainActor
private final class CachedStartupDisplayProbe: NSObject {
  private var link: CADisplayLink?
  private var previous: CFTimeInterval?
  private(set) var intervals: [TeraNativeTimingReceipt.DisplayInterval] = []

  func start() {
    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
    self.link = link
    link.add(to: .main, forMode: .common)
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    if let previous {
      intervals.append(.init(startSeconds: previous, endSeconds: link.timestamp))
    }
    previous = link.timestamp
    if intervals.count == 256 {
      stop()
    }
  }
}
