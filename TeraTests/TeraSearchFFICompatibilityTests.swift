@testable import TeraApp
import TeraKitBindings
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

  private func openSupportingReadFixture(at data: URL) async throws -> (TeraRuntime, String) {
    let input = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "supporting_reads_v1", withExtension: nil))
    let author = try String(contentsOf: input.appendingPathComponent("public-key.txt"), encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    let owner = data.appendingPathComponent("radroots/users/\(author)", isDirectory: true)
    try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
    for database in ["runtime.sqlite", "private.sqlite"] {
      try FileManager.default.copyItem(at: input.appendingPathComponent(database), to: owner.appendingPathComponent(database))
    }
    let runtime = try await TeraRuntime.open(
      applicationSupportDirectory: data.path, publicKeyHex: author, sourceGenerationHex: String(repeating: "04", count: 32),
      sourceGenerationCreatedAtUnixMs: 1_800_000_000_000, protectedData: .available
    )
    return (runtime, author)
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
