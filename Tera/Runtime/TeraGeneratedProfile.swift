import TeraKitBindings

extension TeraGeneratedRuntimeBackend {
  func profileEditor() async throws -> TeraProfileEditor {
    do {
      return try await runtime.phase1ProfileEditor().appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func saveProfileEdit(input: TeraProfileEditInput) async throws -> TeraProfileStatus {
    do {
      return try await runtime.phase1SaveProfileEdit(input: input.generatedValue).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func profileStatus(operationID: String) async throws -> TeraProfileStatus {
    do {
      return try await runtime.phase1ProfileStatus(operationId: operationID).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func advanceProfile(operationID: String) async throws -> TeraProfileStatus {
    do {
      return try await runtime.phase1AdvanceProfile(operationId: operationID).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }

  func cancelProfile(
    operationID: String,
    expectedRevision: UInt64
  ) async throws -> TeraProfileStatus {
    do {
      return try await runtime.phase1CancelProfile(
        operationId: operationID,
        expectedRevision: expectedRevision
      ).appValue
    } catch {
      throw TeraGeneratedRuntimeFailure.from(error)
    }
  }
}

extension FfiProfileEditorRecord {
  fileprivate var appValue: TeraProfileEditor {
    TeraProfileEditor(
      baseline: TeraProfileBaseline(
        authorPublicKey: baseline.authorPublicKey,
        sourceGeneration: baseline.sourceGeneration,
        sourceEpoch: baseline.sourceEpoch,
        eventID: baseline.eventId
      ),
      name: name,
      displayName: displayName,
      about: about,
      nip05: nip05,
      bot: bot
    )
  }
}

extension TeraProfileEditInput {
  fileprivate var generatedValue: FfiProfileEditInputRecord {
    FfiProfileEditInputRecord(
      schemaVersion: 1,
      baseline: FfiProfileBaselineRecord(
        authorPublicKey: baseline.authorPublicKey,
        sourceGeneration: baseline.sourceGeneration,
        sourceEpoch: baseline.sourceEpoch,
        eventId: baseline.eventID
      ),
      name: name.generatedText,
      displayName: displayName.generatedText,
      about: about.generatedText,
      nip05: nip05.generatedText,
      bot: bot.generatedBot
    )
  }
}

extension TeraProfileChange where Value == String {
  fileprivate var generatedText: FfiProfileTextChange {
    switch self {
    case .keep: .keep
    case let .set(value): .set(value: value)
    case .clear: .clear
    }
  }
}

extension TeraProfileChange where Value == Bool {
  fileprivate var generatedBot: FfiProfileBotChange {
    switch self {
    case .keep: .keep
    case let .set(value): .set(value: value)
    case .clear: .clear
    }
  }
}

extension FfiProfileStatusRecord {
  fileprivate var appValue: TeraProfileStatus {
    TeraProfileStatus(
      id: operationId,
      revision: revision,
      authorPublicKey: authorPublicKey,
      state: state.appValue,
      deliveryID: deliveryId,
      createdAtUnixMilliseconds: createdAtUnixMs,
      updatedAtUnixMilliseconds: updatedAtUnixMs,
      settlement: settlement?.appValue
    )
  }
}
