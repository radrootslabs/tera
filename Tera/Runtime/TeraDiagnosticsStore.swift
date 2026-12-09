import Foundation
import RadrootsKit

@MainActor
final class TeraDiagnosticsStore: ObservableObject {
  @Published var preparedExport: RadrootsPreparedExportDocument?
  @Published private(set) var isPreparing = false
  @Published private(set) var message: String?

  private let coordinator: TeraLifecycleCoordinator
  private var activeExport: RadrootsPreparedExportDocument?

  #if DEBUG
    private var custodyProbe: TeraCustodyProtectedDataProbe?
    private var recordsCustodyQualification = false
  #endif

  init(coordinator: TeraLifecycleCoordinator) {
    self.coordinator = coordinator
  }

  #if DEBUG
    func armCustodyProtectedDataProbe(_ makeProbe: @autoclosure () throws -> TeraCustodyProtectedDataProbe) throws {
      if let custodyProbe {
        try custodyProbe.requireReadable()
        return
      }
      let probe = try makeProbe()
      try probe.requireReadable()
      custodyProbe = probe
      probe.beginBackgroundObservation()
    }

    func custodyQualificationObservations() async -> [TeraCustodyQualificationTrace.Observation] {
      recordsCustodyQualification = true
      let records = await coordinator.custodyQualificationRecords()
      return records.compactMap { record in
        switch record.name {
        case "ios.lifecycle.background":
          .background
        case "ios.lifecycle.custody_foreground":
          .foreground
        case "ios.lifecycle.protected_data_unavailable":
          .protectedDataUnavailable
        case "ios.lifecycle.protected_data_available":
          .protectedDataAvailable
        case "ios.lifecycle.custody_protected_read_denied":
          .protectedReadDenied
        case "ios.lifecycle.operation_completed"
          where record.fields["operation"] == "identity_unlock" && record.fields["phase"] == "running":
          .interactiveUnlock
        default:
          nil
        }
      }
    }
  #endif

  func observeCustodyProtectionLoss(whileCurrent isCurrent: @escaping @MainActor () -> Bool) -> Task<Void, Never>? {
    #if DEBUG
      guard let probe = custodyProbe, isCurrent() else { return nil }
      return Task {
        defer { probe.endBackgroundObservation() }
        guard await probe.observeDenial(), isCurrent() else { return }
        await coordinator.record("ios.lifecycle.custody_protected_read_denied")
      }
    #else
      nil
    #endif
  }

  func recordCustodyForeground(onReturn: Bool) async {
    #if DEBUG
      if onReturn, recordsCustodyQualification, !Task.isCancelled {
        await coordinator.record("ios.lifecycle.custody_foreground")
      }
    #endif
  }

  func prepare(snapshot: TeraRuntimeSnapshot, bundle: Bundle = .main) async {
    guard !isPreparing, preparedExport == nil, activeExport == nil else { return }
    isPreparing = true
    message = nil
    defer { isPreparing = false }
    do {
      let export = try await coordinator.prepareDiagnostics(
        snapshot: snapshot,
        appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
          ?? "0",
        appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
        phase: "running"
      )
      activeExport = export
      preparedExport = export
    } catch {
      activeExport = nil
      preparedExport = nil
      message = TeraUserMessages.text(.diagnosticsPrepareFailed)
    }
  }

  func completeExport(_ result: Result<RadrootsExportDocumentResult, Error>) {
    let export = activeExport
    activeExport = nil
    preparedExport = nil
    switch result {
    case .success:
      message = TeraUserMessages.text(.diagnosticsExportSucceeded)
    case .failure:
      message = TeraUserMessages.text(.diagnosticsExportFailed)
    }
    guard let export else { return }
    Task { await coordinator.releaseDiagnostics(export) }
  }
}
