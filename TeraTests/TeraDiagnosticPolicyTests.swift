import Foundation
import RadrootsKit
@testable import TeraApp
import XCTest

final class TeraDiagnosticPolicyTests: XCTestCase {
  func testAllSinksReceiveOnlyClosedFieldsAndNoRawMessageCategoryOrValues() async throws {
    let capture = DiagnosticSink()
    let buffer = TeraDiagnosticsBuffer()
    let telemetry = TeraSanitizedTelemetry(sink: RadrootsMultiplexTelemetry([capture, buffer]))
    let canary = "ordinary private text 49.123456,-123.987654 Bearer CANARY_TOKEN /Users/private/file"
    let event = try RadrootsTelemetryEvent(
      name: "ios.lifecycle.operation_completed", category: "private_category", message: canary,
      fields: [
        .string("operation", "start"), .string("phase", "running"),
        .string("code", canary), .string("authorization", canary),
        .string("plain", canary), .integer("count", 7), .integer("id", 123_456_789),
        .stringList("list", [canary]), .double("latitude", 49.123456),
      ]
    )
    await telemetry.record(event)
    let observed = await capture.events
    let safe = try XCTUnwrap(observed.first)
    XCTAssertNil(safe.message)
    XCTAssertEqual(safe.category, "ios_lifecycle")
    XCTAssertEqual(safe.fields.map(\.key), ["operation", "phase", "count"])
    XCTAssertFalse(String(describing: safe).contains(canary))
    let records = await buffer.records()
    XCTAssertEqual(records.first?.fields, ["operation": "start", "phase": "running", "count": "7"])
    XCTAssertEqual(TeraDiagnosticPolicy.sanitized(safe), safe)
  }

  func testDirectBufferRejectsUnknownNamesKeysAndHighCardinalityValues() async throws {
    let buffer = TeraDiagnosticsBuffer(capacity: 16)
    for index in 0 ..< 40 {
      let event = try RadrootsTelemetryEvent(
        name: "private.post.\(index)", category: "private_location",
        message: "Raw private content", fields: [.string("unknown", "Bearer canary")]
      )
      await buffer.record(event)
    }
    let records = await buffer.records()
    XCTAssertEqual(records.count, 16)
    XCTAssertTrue(records.allSatisfy { $0.name == "ios.diagnostics.redacted" && $0.category == "ios_lifecycle" && $0.fields.isEmpty })
    let event = try RadrootsTelemetryEvent(name: "ios.lifecycle.active", fields: [
      .integer("count", Int64.max), .integer("schema", -1), .string("phase", "secret"),
    ])
    await buffer.record(event)
    let final = await buffer.records()
    XCTAssertEqual(final.last?.fields, [:])
  }

  func testMetadataUsesFiniteCodesAndBoundedNumericBuilds() {
    let canary = "public key or private content /Users/person/file"
    XCTAssertEqual(TeraDiagnosticPolicy.version(canary), "unavailable")
    XCTAssertEqual(TeraDiagnosticPolicy.version("0.1.0-alpha"), "0.1.0-alpha")
    XCTAssertEqual(TeraDiagnosticPolicy.build(canary), "unavailable")
    XCTAssertEqual(TeraDiagnosticPolicy.build(String(repeating: "1", count: 11)), "unavailable")
    XCTAssertEqual(TeraDiagnosticPolicy.build("1"), "1")
    XCTAssertEqual(TeraDiagnosticPolicy.code(canary, allowed: TeraDiagnosticPolicy.phases), "unavailable")
  }

  func testPreparedExportContainsOnlyReviewedSyntheticDiagnosticFields() async throws {
    let fixture = try StateFixture()
    defer { fixture.remove() }
    let coordinator = TeraLifecycleCoordinator.testing(roots: fixture.roots)
    let fragments = ["PrivateDraftCanary", "49.123456", "-123.987654", "BearerTokenCanary", "hidden-endpoint"]
    let canary = fragments.joined(separator: " ")
    await coordinator.record("private_event", fields: ["value": canary, "phase": canary])
    await coordinator.record("ios.lifecycle.operation_failed", fields: ["operation": "start", "code": "bootstrap_failed"])
    let export = try await coordinator.prepareDiagnostics(
      snapshot: TeraScopeFixtures.snapshot(relay: "hidden-endpoint", profile: canary),
      appVersion: canary, appBuild: canary, phase: canary
    )
    let data = try Data(contentsOf: export.fileURL)
    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
    guard fragments.allSatisfy({ !text.contains($0) }) else {
      XCTFail("The prepared diagnostics file retained a synthetic private-value fragment")
      return
    }
    let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in ["appVersion", "appBuild", "runtimePhase", "relayProfile"] {
      XCTAssertEqual(document[key] as? String, "unavailable", key)
    }
    XCTAssertEqual(document["relayCount"] as? Int, 1)
    let records = try XCTUnwrap(document["records"] as? [[String: Any]])
    XCTAssertEqual(records.compactMap { $0["name"] as? String },
                   ["ios.diagnostics.redacted", "ios.lifecycle.operation_failed"])
    XCTAssertEqual(records.compactMap { $0["fields"] as? [String: String] },
                   [[:], ["operation": "start", "code": "bootstrap_failed"]])
    XCTAssertLessThanOrEqual(data.count, 256 * 1024)
    let sample = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    sample.name = "Checked synthetic diagnostics export"
    sample.lifetime = .keepAlways
    add(sample)
    await coordinator.releaseDiagnostics(export)
    XCTAssertFalse(FileManager.default.fileExists(atPath: export.fileURL.path))
  }
}

actor DiagnosticSink: RadrootsTelemetry {
  private let beforeRecord: (@Sendable (String) async -> Void)?
  var events: [RadrootsTelemetryEvent] = []

  init(beforeRecord: (@Sendable (String) async -> Void)? = nil) {
    self.beforeRecord = beforeRecord
  }

  func record(_ event: RadrootsTelemetryEvent) async {
    await beforeRecord?(event.name)
    events.append(event)
  }
}
