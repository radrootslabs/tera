import Foundation

struct TeraSupportReference: Equatable {
  let label: String
  let identifier: String

  private init?(label: String, identifier: String) {
    let bytes = identifier.utf8
    guard bytes.prefix(65).count == 64,
          bytes.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
    else { return nil }
    self.label = label
    self.identifier = identifier
  }

  static func author(_ key: String) -> Self? {
    Self(label: "Public author key", identifier: key)
  }

  static func post(_ card: TeraTodayCard, isViewerAuthor: Bool) -> Self? {
    guard !isViewerAuthor, card.localSourceDraftID == nil,
          card.localOperationID == nil, card.localOperationState == nil
    else { return nil }
    return Self(label: "Public post ID", identifier: card.sourceEventID)
  }
}

struct TeraSupportReport: Equatable {
  enum Refusal: Error, Equatable {
    case empty, oversized, invalidText, unavailableRoute
  }

  static let maximumPayloadBytes = 4096
  static let subject = "Tera support report"

  let recipient: String
  let explanation: String
  let reference: TeraSupportReference?
  let body: String
  let mailURL: URL

  init(explanation: String, reference: TeraSupportReference?, route: URL) throws {
    // Canonical mail newlines can only increase the size of the input.
    guard explanation.utf8.prefix(Self.maximumPayloadBytes + 1).count <= Self.maximumPayloadBytes else {
      throw Refusal.oversized
    }
    let text = explanation
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Refusal.empty }
    guard text.unicodeScalars.allSatisfy({ scalar in
      scalar.value == 10 || (scalar.value >= 32 && !(127 ... 159).contains(scalar.value))
    }) else { throw Refusal.invalidText }

    let body = reference.map { "\($0.label)\n\($0.identifier)\n\n\(text)" } ?? text
    let mailBody = body.replacingOccurrences(of: "\n", with: "\r\n")
    guard mailBody.utf8.count <= Self.maximumPayloadBytes else { throw Refusal.oversized }
    guard route == TeraSupportContact.approvedMailURL,
          var components = URLComponents(url: route, resolvingAgainstBaseURL: false),
          let subject = Self.encodeQueryValue(Self.subject),
          let encodedBody = Self.encodeQueryValue(mailBody)
    else { throw Refusal.unavailableRoute }
    let recipient = components.path
    components.percentEncodedQuery = "subject=\(subject)&body=\(encodedBody)"
    guard let url = components.url else { throw Refusal.unavailableRoute }

    self.recipient = recipient
    self.explanation = text
    self.reference = reference
    self.body = body
    mailURL = url
  }

  private static func encodeQueryValue(_ value: String) -> String? {
    value.addingPercentEncoding(withAllowedCharacters: CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    ))
  }
}
