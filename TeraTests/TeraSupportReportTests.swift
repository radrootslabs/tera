import Foundation
@testable import TeraApp
import XCTest

final class TeraSupportReportTests: XCTestCase {
  func testAdmitsExactly4096UTF8BytesAndRefusesOneOver() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    let explanation = String(repeating: "é", count: 2048)
    let report = try TeraSupportReport(explanation: explanation, reference: nil, route: route)
    XCTAssertEqual(report.body.utf8.count, 4096)
    XCTAssertEqual(report.body, explanation)
    XCTAssertThrowsError(try TeraSupportReport(explanation: explanation + "a", reference: nil, route: route)) {
      XCTAssertEqual($0 as? TeraSupportReport.Refusal, .oversized)
    }
  }

  func testContextCountsTowardBoundBeforeMailEncoding() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    let author = String(repeating: "a", count: 64)
    let reference = try XCTUnwrap(TeraSupportReference.author(author))
    let prefix = "Public author key\n\(author)\n\n"
    let mailPrefix = "Public author key\r\n\(author)\r\n\r\n"
    let explanation = String(repeating: "&", count: 4096 - mailPrefix.utf8.count)
    let report = try TeraSupportReport(explanation: explanation, reference: reference, route: route)
    XCTAssertEqual(report.reference, reference)
    XCTAssertEqual(report.explanation, explanation)
    XCTAssertEqual(report.body, prefix + explanation)
    XCTAssertEqual(try mailBody(report), mailPrefix + explanation)
    XCTAssertEqual(try mailBody(report).utf8.count, 4096)
    XCTAssertGreaterThan(report.mailURL.absoluteString.utf8.count, 4096)
    XCTAssertThrowsError(try TeraSupportReport(explanation: explanation + "&", reference: reference, route: route)) {
      XCTAssertEqual($0 as? TeraSupportReport.Refusal, .oversized)
    }
  }

  func testMultilineMailBodyAdmitsExactly4096BytesAndRefusesOneOver() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    let explanation = String(repeating: "A\n", count: 1365) + "Z"
    let report = try TeraSupportReport(explanation: explanation, reference: nil, route: route)
    let decoded = try mailBody(report)
    XCTAssertEqual(report.body, explanation)
    XCTAssertEqual(decoded, String(repeating: "A\r\n", count: 1365) + "Z")
    XCTAssertEqual(decoded.utf8.count, 4096)
    XCTAssertThrowsError(try TeraSupportReport(explanation: explanation + "Z", reference: nil, route: route)) {
      XCTAssertEqual($0 as? TeraSupportReport.Refusal, .oversized)
    }
  }

  func testReviewedTextRoundTripsAsBodyOnly() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    let explanation = "A+B & 50% = #1 🪴\r\nSecond line"
    let report = try TeraSupportReport(explanation: explanation, reference: nil, route: route)
    let components = try XCTUnwrap(URLComponents(url: report.mailURL, resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.scheme, "mailto")
    XCTAssertEqual(components.path, report.recipient)
    XCTAssertEqual(components.queryItems, [
      URLQueryItem(name: "subject", value: TeraSupportReport.subject),
      URLQueryItem(name: "body", value: explanation),
    ])
    XCTAssertTrue(report.mailURL.absoluteString.contains("A%2BB%20%26%2050%25"))
    XCTAssertNil(report.reference)
    XCTAssertEqual(report.explanation, explanation.replacingOccurrences(of: "\r\n", with: "\n"))
    XCTAssertEqual(report.body, report.explanation)
  }

  func testRefusesAnUnapprovedRouteAndMalformedExplanation() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    for candidate in ["mailto:other@example.invalid", route.absoluteString + "?subject=other", "https://example.invalid"] {
      let invalid = try XCTUnwrap(URL(string: candidate))
      XCTAssertThrowsError(try TeraSupportReport(explanation: "Details", reference: nil, route: invalid)) {
        XCTAssertEqual($0 as? TeraSupportReport.Refusal, .unavailableRoute)
      }
    }
    let invalidText: [(String, TeraSupportReport.Refusal)] = [(" \n ", .empty), ("A\u{0000}B", .invalidText)]
    for (text, expected) in invalidText {
      XCTAssertThrowsError(try TeraSupportReport(explanation: text, reference: nil, route: route)) {
        XCTAssertEqual($0 as? TeraSupportReport.Refusal, expected)
      }
    }
  }

  func testOnlyAdmitsOneBoundedPublicReferenceAndExcludesLocalPosts() throws {
    let route = try XCTUnwrap(TeraSupportContact.packagedMailURL)
    let id = String(repeating: "b", count: 64)
    var card = TeraScopeFixtures.card(id)
    let reference = try XCTUnwrap(TeraSupportReference.post(card, isViewerAuthor: false))
    let report = try TeraSupportReport(explanation: "Details", reference: reference, route: route)
    XCTAssertEqual(report.body, "Public post ID\n\(id)\n\nDetails")
    XCTAssertNil(TeraSupportReference.post(card, isViewerAuthor: true))
    card.localSourceDraftID = "private-draft"
    XCTAssertNil(TeraSupportReference.post(card, isViewerAuthor: false))
    XCTAssertNil(TeraSupportReference.author(String(repeating: "a", count: 65)))
    XCTAssertNil(TeraSupportReference.author(String(repeating: "G", count: 64)))
    XCTAssertNil(TeraSupportReference.post(TeraScopeFixtures.card("invalid"), isViewerAuthor: false))
  }

  private func mailBody(_ report: TeraSupportReport) throws -> String {
    let components = try XCTUnwrap(URLComponents(url: report.mailURL, resolvingAgainstBaseURL: false))
    return try XCTUnwrap(components.queryItems?.first { $0.name == "body" }?.value)
  }
}
