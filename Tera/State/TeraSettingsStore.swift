import Foundation

@MainActor
final class TeraSettingsStore: ObservableObject {
    @Published private(set) var settings: TeraMobileSettings?
    @Published private(set) var settingsReceipt: TeraSettingsSaveReceipt?
    @Published private(set) var profileStatus: TeraProfileStatus?
    @Published private(set) var profileEditor: TeraProfileEditor?
    @Published private(set) var isWorking = false
    @Published private(set) var message: String?
    @Published private(set) var failureCode: String?

    @Published var networkEnvironment: TeraSettingsNetworkEnvironment = .publicNetwork
    @Published var relays: [TeraRelayPreference] = []
    @Published var blossomAuthority: TeraBlossomAuthorityPreference = .publicWebPKI
    @Published var blossomPrimaryOrigin = ""
    @Published var blossomFallbackOrigins = ""
    @Published var allowCellularDownloads = true
    @Published var allowCellularUploads = true
    @Published var allowBackgroundTransfers = true
    @Published var mediaCacheMegabytes = 256
    @Published var mediaCacheArtifacts = 1024
    @Published var profileName = ""
    @Published var profileDisplayName = ""
    @Published var profileAbout = ""
    @Published var profileNip05 = ""
    @Published var profileBot = false

    private let runtimeClient: TeraRuntimeClient
    private var generation = TeraSessionGeneration.initial
    private var loadGeneration = TeraSessionGeneration.initial
    private var feedbackBeforeLoadFailure: (message: String?, failureCode: String?)?
    /// Presentation invalidation cannot release an active mutation's admission.
    private enum Mutation { case settings, other }
    private var mutation: Mutation?
    private var configuration: TeraPresentationConfiguration?

    init(runtimeClient: TeraRuntimeClient) {
        self.runtimeClient = runtimeClient
    }

    func load() async {
        guard generation.isActive, mutation == nil, !Task.isCancelled else { return }
        loadGeneration = loadGeneration.invalidated()
        let scope = generation
        let observation = loadGeneration
        isWorking = observation.isActive
        guard isWorking else { return }
        defer {
            if scope == generation, observation == loadGeneration {
                isWorking = false
            }
        }
        do {
            let loaded = try await runtimeClient.mobileSettings()
            guard ownsLoad(observation, in: scope), loaded.revision >= (settings?.revision ?? 0) else { return }
            if loaded.revision == settings?.revision {
                settings = loaded
            } else {
                apply(loaded)
            }
            if !hasProfileEdits {
                try await refreshProfileEditor(scope, observation: observation)
            }
            if ownsLoad(observation, in: scope), let feedback = feedbackBeforeLoadFailure {
                message = feedback.message
                failureCode = feedback.failureCode
                feedbackBeforeLoadFailure = nil
            }
        } catch {
            guard ownsLoad(observation, in: scope) else { return }
            if feedbackBeforeLoadFailure == nil {
                feedbackBeforeLoadFailure = (message, failureCode)
            }
            record(error)
        }
    }

    private func ownsLoad(_ observation: TeraSessionGeneration, in scope: TeraSessionGeneration) -> Bool {
        scope == generation && observation == loadGeneration && !Task.isCancelled
    }

    func addRelay() {
        relays.append(TeraRelayPreference(url: "", access: .readWrite))
    }

    func removeRelays(at offsets: IndexSet) {
        relays.remove(atOffsets: offsets)
    }

    func saveSettings() async -> Bool {
        guard let settings, reserveMutation(.settings) else { return false }
        defer { mutation = nil }
        generation = generation.invalidated()
        let requestedGeneration = generation
        isWorking = true
        defer {
            if requestedGeneration == generation {
                isWorking = false
            }
        }
        let fallbacks = blossomFallbackOrigins
            .components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        do {
            let (bytes, artifacts) = try TeraSettingsCapacityInput.convert(megabytes: mediaCacheMegabytes, artifacts: mediaCacheArtifacts)
            let transition = try await runtimeClient.replaceMobileSettings(
                input: TeraReplaceSettings(
                  expectedRevision: settings.revision,
                  networkEnvironment: networkEnvironment,
                  relays: relays,
                  blossomAuthority: blossomAuthority,
                  blossomPrimaryOrigin: blossomPrimaryOrigin,
                  blossomFallbackOrigins: fallbacks,
                  allowCellularDownloads: allowCellularDownloads,
                  allowCellularUploads: allowCellularUploads,
                  allowBackgroundTransfers: allowBackgroundTransfers,
                  mediaCacheBytes: bytes,
                  mediaCacheArtifacts: artifacts
                )
            )
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return false }
            apply(transition.settings)
            let receipt = TeraSettingsSaveReceipt(transition)
            settingsReceipt = receipt
            message = receipt.message
            failureCode = nil
            return transition.runtimeRestartRequired
        } catch {
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return false }
            record(error)
            return false
        }
    }

    func suspend() {
        loadGeneration = loadGeneration.invalidated()
        guard mutation != .settings else { return }
        generation = generation.invalidated()
        isWorking = false
    }

    func stop() {
        generation = generation.invalidated()
        isWorking = false
        if message == settingsReceipt?.message {
          message = nil
        }
        settingsReceipt = nil
        feedbackBeforeLoadFailure = nil
    }

    func configure(snapshot: TeraRuntimeSnapshot, preservingReceipt receipt: TeraSettingsSaveReceipt? = nil) {
        defer {
            if let receipt {
                settingsReceipt = receipt
                message = receipt.message
                failureCode = nil
                feedbackBeforeLoadFailure = nil
            }
        }
        let updated = TeraPresentationConfiguration(snapshot: snapshot)
        guard configuration != updated else { return }
        configuration = updated
        stop()
        settings = nil
        profileStatus = nil
        profileEditor = nil
        message = nil
        failureCode = nil
        networkEnvironment = .publicNetwork
        relays = []
        blossomAuthority = .publicWebPKI
        blossomPrimaryOrigin = ""
        blossomFallbackOrigins = ""
        allowCellularDownloads = true
        allowCellularUploads = true
        allowBackgroundTransfers = true
        mediaCacheMegabytes = 256
        mediaCacheArtifacts = 1024
        profileName = ""
        profileDisplayName = ""
        profileAbout = ""
        profileNip05 = ""
        profileBot = false
    }

    private func reserveMutation(_ requested: Mutation = .other) -> Bool {
        guard mutation == nil, !Task.isCancelled else { return false }
        mutation = requested
        feedbackBeforeLoadFailure = nil
        return true
    }

    private func apply(_ loaded: TeraMobileSettings) {
        settings = loaded
        networkEnvironment = loaded.networkEnvironment
        relays = loaded.relays
        blossomAuthority = loaded.blossomAuthority
        blossomPrimaryOrigin = loaded.blossomPrimaryOrigin
        blossomFallbackOrigins = loaded.blossomFallbackOrigins.joined(separator: "\n")
        allowCellularDownloads = loaded.allowCellularDownloads
        allowCellularUploads = loaded.allowCellularUploads
        allowBackgroundTransfers = loaded.allowBackgroundTransfers
        mediaCacheMegabytes = Int(loaded.mediaCacheBytes / 1_048_576)
        mediaCacheArtifacts = Int(loaded.mediaCacheArtifacts)
    }

    private func record(_ error: Error) {
        if case let TeraRuntimeClientError.support(failure) = error {
            failureCode = failure.code
            if ["profile_baseline_changed", "profile_editor_unavailable"].contains(failure.code) {
                profileEditor = nil
            }
        } else {
            failureCode = "ios.settings.operation_failed"
        }
        message = TeraUserMessages.text(for: error, fallback: .settingsOperationFailed)
    }
}

extension TeraSettingsStore {
    var canSaveProfile: Bool {
        !isWorking && profileEdit() != nil && profileStatus?.state.canCancel != true
    }

    func reloadProfile() async {
        guard reserveMutation() else { return }
        defer { mutation = nil }
        generation = generation.invalidated()
        let requestedGeneration = generation
        isWorking = true
        defer {
            if requestedGeneration == generation {
                isWorking = false
            }
        }
        do {
            try await refreshProfileEditor(requestedGeneration)
            if let operationID = profileStatus?.id {
                await refreshProfileStatus(operationID, requestedGeneration)
            }
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            message = nil
            failureCode = nil
        } catch {
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            profileEditor = nil
            record(error)
        }
    }

    func saveProfile() async {
        guard canSaveProfile, let edit = profileEdit(), reserveMutation() else { return }
        defer { mutation = nil }
        generation = generation.invalidated()
        let requestedGeneration = generation
        isWorking = true
        defer {
            if requestedGeneration == generation {
                isWorking = false
            }
        }
        do {
            let status = try await runtimeClient.saveProfileEdit(input: edit)
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            profileStatus = status
            message = "Profile update saved to the durable outbox."
            failureCode = nil
        } catch {
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            record(error)
        }
    }

    func advanceProfile() async {
        guard let profileStatus else { return }
        await runProfileOperation(profileStatus.id) {
            try await self.runtimeClient.advanceProfile(operationID: profileStatus.id)
        }
    }

    func cancelProfile() async {
        guard let profileStatus else { return }
        await runProfileOperation(profileStatus.id) {
            try await self.runtimeClient.cancelProfile(
              operationID: profileStatus.id,
              expectedRevision: profileStatus.revision
            )
        }
    }

    private func runProfileOperation(
      _ operationID: String,
      _ operation: @escaping () async throws -> TeraProfileStatus
    ) async {
        guard reserveMutation() else { return }
        defer { mutation = nil }
        generation = generation.invalidated()
        let requestedGeneration = generation
        isWorking = true
        defer {
            if requestedGeneration == generation {
                isWorking = false
            }
        }
        do {
            let status = try await operation()
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            profileStatus = status
            message = status.honestSummary
            failureCode = nil
            if status.state == .complete {
                try await refreshProfileEditor(requestedGeneration)
            }
        } catch {
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            record(error)
            await refreshProfileStatus(operationID, requestedGeneration)
        }
    }

    private func refreshProfileStatus(_ operationID: String, _ requestedGeneration: TeraSessionGeneration) async {
        guard requestedGeneration == generation, generation.isActive, !Task.isCancelled,
              let status = try? await runtimeClient.profileStatus(operationID: operationID),
              requestedGeneration == generation, generation.isActive, !Task.isCancelled
        else { return }
        profileStatus = status
    }

    private func refreshProfileEditor(
      _ requestedGeneration: TeraSessionGeneration, observation: TeraSessionGeneration? = nil
    ) async throws {
        let editor = try await runtimeClient.profileEditor()
        guard requestedGeneration == generation, generation.isActive, !Task.isCancelled,
              observation == nil || (observation == loadGeneration && !hasProfileEdits) else { return }
        profileEditor = editor
        profileName = editor.name ?? ""
        profileDisplayName = editor.displayName ?? ""
        profileAbout = editor.about ?? ""
        profileNip05 = editor.nip05 ?? ""
        profileBot = editor.bot ?? false
    }

    private var hasProfileEdits: Bool {
        guard let editor = profileEditor else { return false }
        return profileName != (editor.name ?? "")
            || profileDisplayName != (editor.displayName ?? "")
            || profileAbout != (editor.about ?? "")
            || profileNip05 != (editor.nip05 ?? "")
            || profileBot != (editor.bot ?? false)
    }

    private func profileEdit() -> TeraProfileEditInput? {
        guard let editor = profileEditor else { return nil }
        return TeraProfileForm(
          name: profileName, displayName: profileDisplayName, about: profileAbout, nip05: profileNip05, bot: profileBot
        ).edit(from: editor)
    }
}

extension TeraSettingsStore {
    func cleanupMediaCache(context: TeraLocalNetwork) async {
        guard reserveMutation() else { return }
        defer { mutation = nil }
        generation = generation.invalidated()
        let requestedGeneration = generation
        isWorking = true
        defer {
          if requestedGeneration == generation {
            isWorking = false
          }
        }
        do {
            let result = try await runtimeClient.cleanupMediaCache(context: context)
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            message = "Cleared \(result.invalidatedEntries) cache entries; \(result.remainingEntries) remain in this context. \(result.retainedCandidates) shared or unverified file candidates were retained. Cached photos can reload; pending work is preserved."
            if result.recoveredOrphanFiles > 0 {
              message = (message ?? "") + " Recovered \(result.recoveredOrphanFiles) unreferenced cache files."
            }
            if result.scanPending {
              message = (message ?? "") + " More cache recovery remains; run cleanup again."
            }
            failureCode = nil
        } catch {
            guard requestedGeneration == generation, generation.isActive, !Task.isCancelled else { return }
            record(error)
        }
    }
}
