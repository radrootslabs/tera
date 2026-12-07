import SwiftUI

struct TeraTodayDetailView: View {
  let card: TeraTodayCard
  let context: TeraLocalNetwork?
  @ObservedObject var mediaStore: TeraMediaStore
  let canRevise: Bool
  let canRetract: Bool
  let revise: (TeraTodayCard) -> Void
  let retract: (TeraTodayCard) -> Void
  let loadReplies: (String) async throws -> TeraThreadPage?
  @State private var showsRetractionConfirmation = false

  var body: some View {
    List {
      Section {
        TeraTodayCardView(card: card, context: context, mediaStore: mediaStore, presentation: .detail)
      }
      if !card.thread.isEmpty {
        TeraConversationSection(preview: card.thread, firstCursor: card.threadNextCursor, load: loadReplies)
          .id(card.threadNextCursor)
      }
      Section {
        TeraSupportReportButton(
          title: "Report post", identifier: "tera.today.detail.report",
          reference: .post(card, isViewerAuthor: canRetract)
        )
      }
    }
    .navigationTitle(card.type.label)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        TeraAuthorVisibilityMenu(author: card.authorPublicKey)
      }
      if canRevise {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Revise") { revise(card) }
            .accessibilityIdentifier("radroots.today.revise")
        }
      }
      if canRetract {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Retract", role: .destructive) { showsRetractionConfirmation = true }
            .accessibilityIdentifier("radroots.today.retract")
        }
      }
    }
    .confirmationDialog(
      "Retract this post?",
      isPresented: $showsRetractionConfirmation,
      titleVisibility: .visible
    ) {
      Button("Retract post", role: .destructive) { retract(card) }
      Button("Keep post", role: .cancel) {}
    } message: {
      Text("A signed retraction will be saved to the durable outbox before relay delivery.")
    }
    .accessibilityIdentifier("radroots.today.detail.\(card.id)")
  }
}

private struct TeraConversationSection: View {
  let preview: [TeraThreadEntry]
  let firstCursor: String?
  let load: (String) async throws -> TeraThreadPage?
  @State private var page: TeraThreadPage?
  @State private var pendingCursor: String?
  @State private var unavailable = false

  var body: some View {
    Section("Conversation") {
      if unavailable {
        Text("Replies unavailable.")
          .foregroundStyle(.secondary)
      } else {
        ForEach(page?.items ?? preview) { entry in
          VStack(alignment: .leading, spacing: 4) {
            Text(entry.authorProfile?.preferredName ?? entry.authorPublicKey)
              .font(.subheadline.weight(.semibold))
            Text(entry.content)
            TeraAuthorVisibilityMenu(author: entry.authorPublicKey)
            Text(entry.type.rawValue.capitalized)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .contain)
        }
      }
      if let cursor = page == nil ? firstCursor : page?.nextCursor {
        Button("More replies") { pendingCursor = cursor }
          .disabled(pendingCursor != nil)
          .accessibilityIdentifier("tera.thread.next")
      }
    }
    .task(id: pendingCursor) {
      guard let cursor = pendingCursor else { return }
      await show(cursor: cursor)
    }
  }

  private func show(cursor: String) async {
    let result = try? await load(cursor)
    guard !Task.isCancelled, pendingCursor == cursor else { return }
    if let result {
      page = result
    }
    unavailable = result == nil
    pendingCursor = nil
  }
}
