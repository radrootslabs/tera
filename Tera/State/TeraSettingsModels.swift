import Foundation

struct TeraSettingsSaveReceipt: Sendable, Equatable {
  let revision: UInt64
  let message: String

  init(_ transition: TeraSettingsTransition) {
    revision = transition.settings.revision
    let effects = [
      transition.runtimeRestartRequired ? "runtime restart" : nil,
      transition.outboxRequeueRequired ? "outbox requeue" : nil,
      transition.mediaCacheInvalidationRequired ? "media cache refresh" : nil,
    ].compactMap(\.self)
    message = effects.isEmpty
      ? "Settings saved."
      : "Settings saved; required changes: \(effects.joined(separator: ", "))."
  }
}

struct TeraProfileForm {
  let name: String
  let displayName: String
  let about: String
  let nip05: String
  let bot: Bool

  func edit(from editor: TeraProfileEditor) -> TeraProfileEditInput? {
    let name = textChange(name, original: editor.name)
    if editor.baseline.eventID == nil {
      guard case .set = name else { return nil }
    }
    let edit = TeraProfileEditInput(
      baseline: editor.baseline,
      name: name,
      displayName: textChange(displayName, original: editor.displayName),
      about: textChange(about, original: editor.about),
      nip05: textChange(nip05, original: editor.nip05),
      bot: bot == (editor.bot ?? false) ? .keep : .set(bot)
    )
    return edit.hasChanges ? edit : nil
  }

  private func textChange(_ value: String, original: String?) -> TeraProfileChange<String> {
    if value == (original ?? "") {
      return .keep
    }
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return normalized.isEmpty ? .clear : .set(normalized)
  }
}

enum TeraSettingsCapacityInput: Error {
  case invalid

  static func convert(megabytes: Int, artifacts: Int) throws -> (UInt64, UInt32) {
    guard let megabytes = UInt64(exactly: megabytes), let artifacts = UInt32(exactly: artifacts) else { throw invalid }
    let (bytes, overflow) = megabytes.multipliedReportingOverflow(by: 1_048_576)
    guard !overflow else { throw Self.invalid }
    return (bytes, artifacts)
  }
}
