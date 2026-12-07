import Foundation
import SwiftUI

/// Read the approved packaged contact. No message or diagnostics are sent
/// until the person chooses an external action and submits it themselves.
enum TeraSupportContact {
  static let approvedMailURL = URL(string: "mailto:support@radroots.org")

  static func mailURL(email: String?) -> URL? {
    guard email == "support@radroots.org" else { return nil }
    return approvedMailURL
  }

  static var packagedMailURL: URL? {
    mailURL(email: Bundle.main.object(forInfoDictionaryKey: "TeraSupportEmail") as? String)
  }
}

struct TeraSupportSettingsSection: View {
  var body: some View {
    Section("Support and privacy") {
      TeraSupportReportButton(title: "Contact Radroots Support", identifier: "tera.settings.support.contact")
      if let route = TeraSupportContact.packagedMailURL,
         let address = URLComponents(url: route, resolvingAgainstBaseURL: false)?.path
      {
        Text(verbatim: address)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("tera.settings.support.address")
      }
      Text("Review a diagnostics export before you share it.")
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tera.settings.support.review")
      Text("Removing a local signing key does not erase remote copies.")
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tera.settings.support.local_removal")
      Text("Relays and other people may keep copies of public posts.")
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tera.settings.support.remote_copies")
    }
  }
}
