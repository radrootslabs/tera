import Foundation
import TeraKitBindings

enum TeraGeneratedComposer {
  static func reserveID() throws -> String {
    let record = try composerReserveId()
    try version(record.schemaVersion)
    return record.id
  }

  static func save(runtime: TeraRuntime, request: TeraComposerSaveRequest) async throws -> TeraComposerSaveReceipt {
    let record = try await runtime.composerSave(request: request.generatedValue)
    try version(record.schemaVersion)
    let draft = try record.draft.composerAppValue
    guard draft.scope == request.scope, draft.id == request.id,
          draft.editSequence == request.editSequence, draft.form == request.form,
          draft.revision == (request.expectedRevision.map { $0 &+ 1 } ?? 1)
    else { throw mismatch() }
    return TeraComposerSaveReceipt(draft: draft, replayed: record.replayed)
  }

  static func load(runtime: TeraRuntime, scope: TeraComposerScope, id: String) async throws -> TeraComposerDraft {
    let draft = try await runtime.composerLoad(scope: scope.generatedValue, composerId: id).composerAppValue
    guard draft.scope == scope, draft.id == id else { throw mismatch() }
    return draft
  }

  static func list(runtime: TeraRuntime, scope: TeraComposerScope, limit: UInt16, cursor: String?) async throws -> TeraComposerPage {
    let record = try await runtime.composerList(schemaVersion: 1, scope: scope.generatedValue, limit: limit, cursor: cursor)
    try version(record.schemaVersion)
    let actualScope = try record.scope.composerAppValue
    guard actualScope == scope else { throw mismatch() }
    return try TeraComposerPage(scope: actualScope, entries: record.entries.map { entry in
      switch entry {
      case let .draft(summary):
        try version(summary.schemaVersion)
        return .draft(TeraComposerSummary(
          id: summary.id, revision: summary.revision, editSequence: summary.editSequence,
          commandType: summary.commandType.composerAppValue,
          createdAtUnixMilliseconds: summary.createdAtUnixMs,
          updatedAtUnixMilliseconds: summary.updatedAtUnixMs
        ))
      case let .repair(draftKey, revision, reason):
        return .repair(draftKey: draftKey, revision: revision,
                       reason: reason == .unsupportedSchema ? .unsupportedSchema : .corruptRecord)
      }
    }, nextCursor: record.nextCursor)
  }

  static func version(_ version: UInt16) throws {
    guard version == 1 else {
      throw TeraRuntimeFailure.local(operation: "runtime.composer", code: "composer_schema_unsupported",
                                     safeMessage: "This local composer format requires a compatible app.")
    }
  }

  private static func mismatch() -> TeraRuntimeFailure {
    .local(operation: "runtime.composer", code: "composer_receipt_mismatch",
           safeMessage: "The local composer response could not be reconciled.")
  }
}
