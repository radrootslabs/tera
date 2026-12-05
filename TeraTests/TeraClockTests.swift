import Foundation
@testable import TeraApp
import XCTest

final class TeraClockTests: XCTestCase {
  func testUnixClockUsesCheckedFlooringAtBothPrecisions() throws {
    let clock = TeraClock(now: { Date(timeIntervalSince1970: 1_800_000_000.125) })

    XCTAssertEqual(try clock.unixSeconds(), 1_800_000_000)
    XCTAssertEqual(try clock.unixMilliseconds(), 1_800_000_000_125)
    XCTAssertEqual(try TeraClock.fixed(unixSeconds: 1).unixSeconds(requirePositive: true), 1)
  }

  func testUnixClockRejectsNonfinitePreEpochZeroAndOverflow() {
    let vectors: [(TimeInterval, TeraClockError)] = [
      (.nan, .nonfinite),
      (.infinity, .nonfinite),
      (-0.001, .beforeUnixEpoch),
      (TimeInterval.greatestFiniteMagnitude, .overflow),
    ]
    for (value, expected) in vectors {
      XCTAssertThrowsError(
        try TeraClock.unixMilliseconds(from: Date(timeIntervalSince1970: value))
      ) { error in
        XCTAssertEqual(error as? TeraClockError, expected)
      }
    }
    XCTAssertThrowsError(
      try TeraClock.unixSeconds(
        from: Date(timeIntervalSince1970: 0),
        requirePositive: true
      )
    ) { error in
      XCTAssertEqual(error as? TeraClockError, .zeroNotAllowed)
    }
    XCTAssertThrowsError(
      try TeraClock.signedUnixMilliseconds(
        from: Date(timeIntervalSince1970: TimeInterval(Int64.max) / 1000 + 1)
      )
    ) { error in
      XCTAssertEqual(error as? TeraClockError, .overflow)
    }
  }

  @MainActor
  func testInvalidClockRefusesFreshSupportingReadsBeforeRuntime() async throws {
    let backend = try TeraScopeBackend()
    let client = try await TeraScopeFixtures.client(backend)
    let context = TeraLocalNetwork.defaultContext(snapshot: TeraScopeFixtures.snapshot())
    let clock = TeraClock(now: { Date(timeIntervalSince1970: -1) })
    let search = TeraSearchStore(runtimeClient: client, clock: clock)
    let me = TeraMeStore(runtimeClient: client, clock: clock)
    search.configure(context: context)
    search.updateQuery("local")
    me.configure(context: context)

    await search.search()
    await me.reload()

    guard case .failed = search.state, case .failed = me.state else {
      XCTFail("An invalid clock must fail both fresh reads")
      return
    }
    let counts = await backend.counts
    XCTAssertNil(counts[.search])
    XCTAssertNil(counts[.me])
    XCTAssertTrue(search.results.isEmpty)
    XCTAssertNil(me.snapshot)
    _ = try await client.stop()
  }

  func testGenerationTransitionRejectsMaximumWithoutWrapping() throws {
    XCTAssertEqual(try TeraCheckedStateTransition.nextGeneration(after: 0), 1)
    XCTAssertEqual(try TeraCheckedStateTransition.nextGeneration(after: UInt64.max - 1), .max)
    XCTAssertThrowsError(try TeraCheckedStateTransition.nextGeneration(after: .max)) {
      error in
      XCTAssertEqual(error as? TeraStateTransitionError, .generationOverflow)
    }
  }
}
