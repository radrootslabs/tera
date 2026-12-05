import TeraKitBindings

extension TeraGeneratedRuntimeBackend {
  func search(query: String, request: TeraTodayPageRequest) async throws -> TeraSearchPage {
    do {
      let page = try await runtime.phase1SearchPage(
        context: request.context.generatedValue, query: query, limit: request.limit,
        asOfUnixS: request.asOfUnixSeconds, cursor: request.cursor, viewerTimeZone: request.viewerTimeZone
      )
      return try TeraSearchPage(results: page.results.map { try $0.appValue() }, nextCursor: page.nextCursor)
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func me(request: TeraTodayPageRequest) async throws -> TeraMePage {
    do {
      let page = try await runtime.phase1MePage(
        context: request.context.generatedValue, limit: request.limit,
        asOfUnixS: request.asOfUnixSeconds, cursor: request.cursor, viewerTimeZone: request.viewerTimeZone
      )
      return try TeraMePage(snapshot: page.snapshot.appValue(), nextCursor: page.nextCursor)
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func threadPage(context: TeraLocalNetwork, limit: UInt16, cursor: String) async throws -> TeraThreadPage {
    do {
      let page = try await runtime.phase1TodayThreadPage(context: context.generatedValue, limit: limit, cursor: cursor)
      return TeraThreadPage(cardID: page.cardId, items: page.items.map(\.appValue), nextCursor: page.nextCursor)
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }
}

extension FfiProfileRecord {
  var appValue: TeraProfileSummary {
    TeraProfileSummary(
      authorPublicKey: authorPublicKey,
      name: name,
      displayName: displayName,
      about: about,
      picture: picture?.appValue,
      banner: banner?.appValue,
      nip05: nip05,
      website: website,
      lightningAddress: lightningAddress
    )
  }
}

private extension FfiSearchResultRecord {
  func appValue() throws -> TeraSearchResult {
    try TeraSearchResult(type: resultType.appValue, id: stableId, card: card?.appValue(), profile: profile?.appValue)
  }
}

private extension FfiSearchResultType {
  var appValue: TeraSearchResultType {
    switch self {
    case .card: .card
    case .profile: .profile
    }
  }
}

private extension FfiMeRecord {
  func appValue() throws -> TeraMeSnapshot {
    try TeraMeSnapshot(publicKey: publicKey, profile: profile?.appValue, cards: cards.map { try $0.appValue() })
  }
}

extension FfiThreadEntryRecord {
  var appValue: TeraThreadEntry {
    TeraThreadEntry(
      id: eventId,
      authorPublicKey: authorPublicKey,
      content: content,
      authoredAtUnixSeconds: authoredAtUnixS,
      type: profile.appValue,
      root: root,
      parentEventID: parentEventId,
      authorProfile: authorProfile?.appValue
    )
  }
}

private extension FfiThreadProfile {
  var appValue: TeraThreadEntryType {
    switch self {
    case .profile: .profile
    case .reply: .reply
    case .comment: .comment
    case .deletion: .deletion
    }
  }
}
