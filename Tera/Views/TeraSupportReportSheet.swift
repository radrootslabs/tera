import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TeraSupportReportButton: View {
  let title: LocalizedStringKey
  let identifier: String
  var reference: TeraSupportReference?
  @State private var showsReport = false

  var body: some View {
    if let route = TeraSupportContact.packagedMailURL {
      Button(title) { showsReport = true }
        .frame(minHeight: 44)
        .accessibilityIdentifier(identifier)
        .sheet(isPresented: $showsReport) {
          TeraSupportReportSheet(route: route, reference: reference)
        }
    }
  }
}

private struct TeraSupportReportSheet: View {
  private enum Handoff: Equatable {
    case ready, opening(UUID), unavailable, handedOff
  }

  let route: URL
  let reference: TeraSupportReference?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var explanation = ""
  @State private var includeReference = false
  @State private var reviewed: TeraSupportReport?
  @State private var refusal: TeraSupportReport.Refusal?
  @State private var handoff = Handoff.ready
  @State private var copied = false
  @FocusState private var isWriting: Bool

  var body: some View {
    NavigationStack {
      Form {
        if let reviewed {
          reviewSections(reviewed)
        } else {
          draftSections
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle(reviewed == nil ? "Support report" : "Review report")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            handoff = .ready
            dismiss()
          }
          .accessibilityIdentifier("tera.support.report.cancel")
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") { isWriting = false }
            .accessibilityIdentifier("tera.support.report.keyboard.done")
        }
      }
    }
  }

  @ViewBuilder private var draftSections: some View {
    Section("Your explanation") {
      TextField("Describe the issue", text: $explanation, axis: .vertical)
        .lineLimit(3 ... 8)
        .focused($isWriting)
        .accessibilityIdentifier("tera.support.report.explanation")
      Text("Leave out keys and private information.")
        .foregroundStyle(.secondary)
    }
    if let reference {
      Section("Optional context") {
        Toggle(isOn: $includeReference) {
          Text(verbatim: "Include \(reference.label.lowercased())")
        }
        .accessibilityIdentifier("tera.support.report.include_reference")
        if includeReference {
          Text(verbatim: reference.identifier)
            .font(.body.monospaced())
            .textSelection(.enabled)
        }
      }
    }
    Section {
      if let refusal {
        Text(message(for: refusal)).accessibilityIdentifier("tera.support.report.refusal")
      }
      Button("Review report", action: prepareReview)
        .frame(minHeight: 44)
        .accessibilityIdentifier("tera.support.report.review")
    }
  }

  @ViewBuilder private func reviewSections(_ report: TeraSupportReport) -> some View {
    Section("To") {
      Text(verbatim: report.recipient)
        .textSelection(.enabled)
        .accessibilityIdentifier("tera.support.report.recipient")
    }
    Section("Subject") {
      Text(verbatim: TeraSupportReport.subject)
    }
    if let reference = report.reference {
      Section(reference.label) {
        Text(verbatim: reference.identifier)
          .font(.body.monospaced())
          .textSelection(.enabled)
          .accessibilityIdentifier("tera.support.report.public_reference")
      }
    }
    Section("Message") {
      Text(verbatim: report.explanation)
        .textSelection(.enabled)
        .accessibilityIdentifier("tera.support.report.preview")
    }
    handoffActions(report)
  }

  private func handoffActions(_ report: TeraSupportReport) -> some View {
    Section {
      Button(handoff == .unavailable ? "Try mail again" : "Open mail app") { openMail(report) }
        .frame(minHeight: 44)
        .disabled(isOpening)
        .accessibilityIdentifier("tera.support.report.open")
      Text(handoffMessage)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("tera.support.report.status")
      Button("Copy report") {
        UIPasteboard.general.setItems(
          [[UTType.plainText.identifier: report.body]],
          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        copied = true
      }
      .frame(minHeight: 44)
      .accessibilityIdentifier("tera.support.report.copy")
      if copied {
        Text("Report copied on this device.")
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("tera.support.report.copied")
      }
      Button("Edit report") {
        handoff = .ready
        copied = false
        reviewed = nil
      }
      .frame(minHeight: 44)
      .accessibilityIdentifier("tera.support.report.edit")
    }
  }

  private var isOpening: Bool {
    if case .opening = handoff {
      return true
    }
    return false
  }

  private var handoffMessage: LocalizedStringKey {
    switch handoff {
    case .ready: "Review and send the message in your mail app."
    case .opening: "Opening your mail app…"
    case .unavailable: "Mail could not be opened. Try again or copy the report to send later."
    case .handedOff: "Handed off to your mail app. Review and send the message there."
    }
  }

  private func prepareReview() {
    do {
      reviewed = try TeraSupportReport(explanation: explanation, reference: includeReference ? reference : nil, route: route)
      refusal = nil
    } catch {
      refusal = error as? TeraSupportReport.Refusal ?? .unavailableRoute
    }
  }

  private func openMail(_ report: TeraSupportReport) {
    let request = Handoff.opening(UUID())
    handoff = request
    openURL(report.mailURL) { accepted in
      guard handoff == request else { return }
      handoff = accepted ? .handedOff : .unavailable
    }
  }

  private func message(for refusal: TeraSupportReport.Refusal) -> LocalizedStringKey {
    switch refusal {
    case .empty: "Enter an explanation to review the report."
    case .oversized: "This report exceeds 4,096 bytes. Shorten the explanation and try again."
    case .invalidText: "Remove unsupported characters from the explanation and try again."
    case .unavailableRoute: "The approved support address is unavailable."
    }
  }
}
