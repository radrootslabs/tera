extension TeraRuntimeClient {
  func mobileSettings() async throws -> TeraMobileSettings {
    try await supportOperation("runtime.settings.read") { backend in
      try await backend.mobileSettings()
    }
  }

  func replaceMobileSettings(input: TeraReplaceSettings) async throws -> TeraSettingsTransition {
    try await supportOperation("runtime.settings.replace", survivesSuspension: true) { backend in
      try await backend.replaceMobileSettings(input: input)
    }
  }

  func applyIdentityCommand(
    expectedRevision: UInt64,
    command: TeraIdentityCommand
  ) async throws -> TeraSettingsTransition {
    try await supportOperation("runtime.settings.identity") { backend in
      try await backend.applyIdentityCommand(expectedRevision: expectedRevision, command: command)
    }
  }
}
