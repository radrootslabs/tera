import Darwin
import Foundation
import QuartzCore
@testable import TeraApp
import XCTest

@MainActor
final class TeraComposerSaveLatencyTests: XCTestCase {
  func testTextOnlyExplicitSaveMeasuresActualDurableReceiptsAndReopen() async throws {
    let fixture = try MediaOwnershipFixture()
    defer { fixture.remove() }
    let signer = ComposerForbiddenSigner()
    let configuration = configuration(fixture, signer: signer)
    let client = TeraRuntimeClient.production()
    let snapshot = try await client.start(configuration: configuration)
    let scope = TeraComposerScope(authorPublicKey: snapshot.identity.publicKeyHex, localNetworkID: "default")
    let oldest = try await seedHistory(client, scope: scope)
    let store = TeraAddStore(runtimeClient: client)
    store.configure(snapshot: snapshot)
    await store.start()
    XCTAssertNil(store.savedComposer)
    let progress = TeraNativeTimingReceipt(.durableTextSave, warmups: 1, measured: 24)
    defer { progress.attach(to: self) }
    let saved = try await measureSaves(store, progress: progress)
    store.stop()
    _ = try await client.stop()
    _ = try await client.start(configuration: configuration)
    let reopened = try await client.loadComposer(scope: saved.scope, id: saved.id)
    XCTAssertEqual(reopened, saved)
    let retained = try await client.loadComposer(scope: scope, id: oldest.id)
    XCTAssertEqual(retained, oldest)
    _ = try await client.stop()
    let signingRequests = await signer.requests
    XCTAssertEqual(signingRequests, 0)
    try progress.validate()
  }

  private func measureSaves(_ store: TeraAddStore, progress: TeraNativeTimingReceipt) async throws -> TeraComposerDraft {
    var previous: TeraComposerDraft?
    for index in 0 ..< 25 {
      let content = "bounded text-only sample \(index)"
      store.updateForm(\.content, content)
      let saved = try await progress.capture {
        await store.save()
        let receipt = try XCTUnwrap(store.savedComposer)
        guard store.composerState == .saved, receipt.form.content == content, receipt.form.media.isEmpty else {
          throw TeraNativeTimingError.effectMissing
        }
        if let previous {
          guard receipt.id == previous.id, receipt.revision == previous.revision + 1 else {
            throw TeraNativeTimingError.effectMissing
          }
        }
        return receipt
      }
      previous = saved
    }
    return try XCTUnwrap(previous)
  }

  func testNativeReceiptRefusesMissingFailedInvalidOrWrongBoundarySamples() throws {
    let sample = TeraNativeTimingReceipt.Sample(
      sequence: 1, warmup: true, milliseconds: 12, startSeconds: 1, endSeconds: 1.012,
      peakResidentBytes: 1024, thermal: 0, success: true
    )
    let measured = TeraNativeTimingReceipt.Sample(
      sequence: 2, warmup: false, milliseconds: 9, startSeconds: 2, endSeconds: 2.009,
      peakResidentBytes: 1024, thermal: 0, success: true
    )
    XCTAssertEqual(try TeraNativeTimingReceipt.p95([sample, measured], warmups: 1, measured: 1), 9)
    XCTAssertThrowsError(try TeraNativeTimingReceipt.p95([measured], warmups: 1, measured: 1))
    var invalid = measured
    invalid.success = false
    XCTAssertThrowsError(try TeraNativeTimingReceipt.p95([sample, invalid], warmups: 1, measured: 1))
    invalid = measured
    invalid.milliseconds = .infinity
    XCTAssertThrowsError(try TeraNativeTimingReceipt.p95([sample, invalid], warmups: 1, measured: 1))
    invalid = measured
    invalid.warmup = true
    XCTAssertThrowsError(try TeraNativeTimingReceipt.p95([sample, invalid], warmups: 1, measured: 1))
    XCTAssertFalse(TeraNativeTimingReceipt.displayCovers([sample, measured], intervals: []))
    let idle = TeraNativeTimingReceipt.DisplayInterval(startSeconds: 3, endSeconds: 3.01)
    XCTAssertFalse(TeraNativeTimingReceipt.displayCovers([sample, measured], intervals: [idle]))
    let warmupFrame = TeraNativeTimingReceipt.DisplayInterval(startSeconds: 0.999, endSeconds: 1.01)
    let measuredFrame = TeraNativeTimingReceipt.DisplayInterval(startSeconds: 2.001, endSeconds: 2.005)
    XCTAssertFalse(TeraNativeTimingReceipt.displayCovers([sample, measured], intervals: [warmupFrame]))
    XCTAssertTrue(TeraNativeTimingReceipt.displayCovers([sample, measured], intervals: [warmupFrame, measuredFrame]))
  }

  private func seedHistory(_ client: TeraRuntimeClient, scope: TeraComposerScope) async throws -> TeraComposerDraft {
    var oldest: TeraComposerDraft?
    var ids = Set<String>()
    for index in 0 ..< 1000 {
      let id = try await client.reserveComposerID()
      var form = TeraComposerForm(commandType: .createUpdate)
      form.content = "Synthetic retained composer \(index)"
      let receipt = try await client.saveComposer(request: TeraComposerSaveRequest(
        scope: scope, id: id, expectedRevision: nil, editSequence: 1, form: form
      ))
      guard ids.insert(id).inserted, receipt.draft.id == id, receipt.draft.revision == 1 else {
        throw TeraNativeTimingError.effectMissing
      }
      if oldest == nil {
        oldest = receipt.draft
      }
    }
    XCTAssertEqual(ids.count, 1000)
    return try XCTUnwrap(oldest)
  }

  private func configuration(_ fixture: MediaOwnershipFixture, signer: ComposerForbiddenSigner) -> TeraRuntimeLaunchConfiguration {
    TeraRuntimeLaunchConfiguration(
      applicationSupportDirectory: fixture.root.path,
      publicKeyHex: "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
      sourceGenerationHex: String(repeating: "04", count: 32),
      sourceGenerationCreatedAtUnixMilliseconds: 1_800_000_000_000,
      protectedData: .available, networkProfile: .publicNetwork,
      writableRelays: ["wss://relay.example"], blossom: nil,
      app: TeraRuntimeAppMetadata(bundleIdentifier: "test.composer-latency", version: "1", buildNumber: "1", buildSHA: nil),
      signerGeneration: "composer-latency", signer: signer, adoptBootstrapSettings: false
    )
  }
}

enum TeraNativeTimingError: Error {
  case effectMissing
  case invalidInventory
}

@MainActor
final class TeraNativeTimingReceipt {
  enum Operation: String {
    case durableTextSave = "durable_text_save"
    case cachedStartup = "cached_runtime_startup"

    var boundary: String {
      switch self {
      case .durableTextSave: "Explicit Add Save to validated durable receipt"
      case .cachedStartup: "Closed runtime entry to first readable cached Today presentation"
      }
    }
  }

  struct Sample: Encodable {
    let sequence: Int
    var warmup: Bool
    var milliseconds: Double
    let startSeconds: Double
    let endSeconds: Double
    let peakResidentBytes: Int
    let thermal: Int
    var success: Bool
  }

  struct DisplayInterval: Encodable {
    let startSeconds: Double
    let endSeconds: Double

    func overlaps(_ sample: Sample) -> Bool {
      startSeconds.isFinite && endSeconds.isFinite && startSeconds < endSeconds
        && startSeconds < sample.endSeconds && endSeconds > sample.startSeconds
    }
  }

  private let operation: Operation
  private let warmups: Int
  private let measured: Int
  private var samples: [Sample] = []
  private var displayIntervals: [DisplayInterval] = []
  var comparedCachedReadDatabaseAndWAL = false

  init(_ operation: Operation, warmups: Int, measured: Int) {
    self.operation = operation
    self.warmups = warmups
    self.measured = measured
  }

  func capture<Value>(_ effect: @MainActor () async throws -> Value) async rethrows -> Value {
    let thermal = ProcessInfo.processInfo.thermalState.rawValue
    let before = CACurrentMediaTime()
    var succeeded = false
    defer {
      let after = CACurrentMediaTime()
      var usage = rusage()
      let resident = getrusage(RUSAGE_SELF, &usage) == 0 ? usage.ru_maxrss : 0
      samples.append(Sample(sequence: samples.count + 1, warmup: samples.count < warmups,
                            milliseconds: (after - before) * 1000, startSeconds: before, endSeconds: after,
                            peakResidentBytes: resident, thermal: thermal, success: succeeded))
    }
    let value = try await effect()
    succeeded = true
    return value
  }

  static func p95(_ samples: [Sample], warmups: Int, measured: Int) throws -> Double {
    guard warmups >= 0, measured > 0, samples.count - warmups == measured else {
      throw TeraNativeTimingError.invalidInventory
    }
    for (index, sample) in samples.enumerated() {
      guard sample.sequence == index + 1, sample.warmup == (index < warmups), sample.success,
            sample.milliseconds.isFinite, sample.milliseconds > 0, sample.peakResidentBytes > 0,
            sample.startSeconds.isFinite, sample.endSeconds.isFinite, sample.startSeconds < sample.endSeconds
      else { throw TeraNativeTimingError.invalidInventory }
    }
    let ordered = samples.dropFirst(warmups).map(\.milliseconds).sorted()
    return ordered[Int(ceil(Double(measured) * 0.95)) - 1]
  }

  static func displayCovers(_ samples: [Sample], intervals: [DisplayInterval]) -> Bool {
    !samples.isEmpty && samples.allSatisfy { sample in intervals.contains { $0.overlaps(sample) } }
  }

  @discardableResult
  func observeDisplay(_ intervals: [DisplayInterval]) -> Bool {
    displayIntervals = intervals.filter { interval in samples.contains { interval.overlaps($0) } }
    return Self.displayCovers(samples, intervals: displayIntervals)
  }

  func validate() throws {
    _ = try Self.p95(samples, warmups: warmups, measured: measured)
    if operation == .cachedStartup {
      guard comparedCachedReadDatabaseAndWAL, Self.displayCovers(samples, intervals: displayIntervals) else {
        throw TeraNativeTimingError.invalidInventory
      }
    }
  }

  func attach(to test: XCTestCase) {
    #if targetEnvironment(simulator)
      let platform = "ios_simulator"
    #else
      let platform = "ios_physical_device"
    #endif
    do {
      let phase: [String: Any] = try [
        "schema": "tera.native-performance-preparation.v1",
        "platform": platform,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "operation": operation.rawValue,
        "boundary": operation.boundary,
        "elapsed_unit": "milliseconds",
        "resident_unit": "bytes",
        "resident_measurement": "process_lifetime_high_water",
        "process_cold_launch": false,
        "physical_qualification": false,
        "expected_warmups": warmups,
        "expected_measured_attempts": measured,
        "attempts": JSONSerialization.jsonObject(with: JSONEncoder().encode(samples)),
        "display_link_clock": "core_animation_monotonic_seconds",
        "display_intervals": JSONSerialization.jsonObject(with: JSONEncoder().encode(displayIntervals)),
        "cached_read_database_and_wal_unchanged": comparedCachedReadDatabaseAndWAL,
      ]
      var value = phase
      if let quantile = try? Self.p95(samples, warmups: warmups, measured: measured) {
        value["nearest_rank_p95_ms"] = quantile
      }
      let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
      let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
      attachment.name = "tera-native-performance-\(operation.rawValue).json"
      attachment.lifetime = .keepAlways
      test.add(attachment)
      try print("TERA_NATIVE_PERFORMANCE \(XCTUnwrap(String(data: data, encoding: .utf8)))")
    } catch {
      XCTFail("Could not retain native performance attempts: \(error)")
    }
  }
}
