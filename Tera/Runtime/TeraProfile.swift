struct TeraProfileBaseline: Sendable, Equatable {
  let authorPublicKey: String
  let sourceGeneration: String
  let sourceEpoch: UInt64
  let eventID: String?
}

struct TeraProfileEditor: Sendable, Equatable {
  let baseline: TeraProfileBaseline
  let name: String?
  let displayName: String?
  let about: String?
  let nip05: String?
  let bot: Bool?
}

enum TeraProfileChange<Value: Sendable & Equatable>: Sendable, Equatable {
  case keep
  case set(Value)
  case clear
}

struct TeraProfileEditInput: Sendable, Equatable {
  let baseline: TeraProfileBaseline
  let name: TeraProfileChange<String>
  let displayName: TeraProfileChange<String>
  let about: TeraProfileChange<String>
  let nip05: TeraProfileChange<String>
  let bot: TeraProfileChange<Bool>

  var hasChanges: Bool {
    name != .keep || displayName != .keep || about != .keep || nip05 != .keep || bot != .keep
  }
}

struct TeraProfileStatus: Sendable, Equatable, Identifiable {
  let id: String
  let revision: UInt64
  let authorPublicKey: String
  let state: TeraOutboxState
  let deliveryID: String?
  let createdAtUnixMilliseconds: UInt64
  let updatedAtUnixMilliseconds: UInt64
  let settlement: TeraOperationSettlement?

  var honestSummary: String {
    state.summary(settlement: settlement)
  }
}

extension TeraRuntimeClient {
  func profileEditor() async throws -> TeraProfileEditor {
    try await supportOperation("runtime.profile.editor") { backend in
      try await backend.profileEditor()
    }
  }

  func saveProfileEdit(input: TeraProfileEditInput) async throws -> TeraProfileStatus {
    try await supportOperation("runtime.profile.save") { backend in
      try await backend.saveProfileEdit(input: input)
    }
  }

  func profileStatus(operationID: String) async throws -> TeraProfileStatus {
    try await supportOperation("runtime.profile.status") { backend in
      try await backend.profileStatus(operationID: operationID)
    }
  }

  func advanceProfile(operationID: String) async throws -> TeraProfileStatus {
    try await supportOperation("runtime.profile.advance") { backend in
      try await backend.advanceProfile(operationID: operationID)
    }
  }

  func cancelProfile(
    operationID: String,
    expectedRevision: UInt64
  ) async throws -> TeraProfileStatus {
    try await supportOperation("runtime.profile.cancel") { backend in
      try await backend.cancelProfile(
        operationID: operationID,
        expectedRevision: expectedRevision
      )
    }
  }
}
