import Combine
import Foundation
import RadrootsKit
import UIKit

actor TeraBackgroundEventRouter {
  typealias Handler =
    @Sendable (
      _ identifier: String,
      _ completion: @escaping @Sendable () -> Void
    ) async -> Void

  static let shared = TeraBackgroundEventRouter()
  private static let maximumPendingEvents = 8
  private static let pendingTimeoutNanoseconds: UInt64 = 15_000_000_000

  private struct PendingEvent: Sendable {
    let token: UUID
    let identifier: String
    let completion: TeraCompletionOnce
    let timeout: Task<Void, Never>
  }

  private struct Attachment: Sendable {
    let generation: UUID
    let owner: UUID?
    let call: Handler
  }

  private var expectedIdentifier: String?
  private var handler: Attachment?
  private var pending: [PendingEvent] = []
  private var attachmentGeneration = UUID()

  func attachmentTicket() -> UUID {
    attachmentGeneration
  }

  func invalidatePendingAttachments() {
    attachmentGeneration = UUID()
  }

  @discardableResult
  func attach(
    identifier: String, admission: UUID, mediaRoot: URL? = nil, owner: UUID? = nil, handler: @escaping Handler
  ) async -> Bool {
    let current = attachmentGeneration
    guard admission == current else { return false }
    if let owner, self.handler?.generation == current, self.handler?.owner == owner {
      return true
    }
    let mediaUse = mediaRoot.flatMap { try? TeraMediaProcessUse.admit(root: $0) }
    guard mediaRoot == nil || mediaUse != nil else { return false }
    defer { withExtendedLifetime(mediaUse) {} }
    expectedIdentifier = identifier
    self.handler = Attachment(generation: current, owner: owner, call: handler)
    let events = pending
    pending.removeAll(keepingCapacity: true)
    for event in events {
      event.timeout.cancel()
      guard attachmentGeneration == current, event.identifier == identifier else {
        event.completion.complete()
        continue
      }
      await handler(event.identifier) {
        event.completion.complete()
      }
    }
    return attachmentGeneration == current
  }

  func handle(identifier: String, completion: TeraCompletionOnce) async {
    if let expectedIdentifier, identifier != expectedIdentifier {
      completion.complete()
      return
    }
    if let handler, handler.generation == attachmentGeneration {
      await handler.call(identifier) {
        completion.complete()
      }
      return
    }

    while pending.count >= Self.maximumPendingEvents {
      let oldest = pending.removeFirst()
      oldest.timeout.cancel()
      oldest.completion.complete()
    }
    let token = UUID()
    let timeout = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: Self.pendingTimeoutNanoseconds)
      } catch {
        return
      }
      await self?.expire(token: token)
    }
    pending.append(
      PendingEvent(
        token: token,
        identifier: identifier,
        completion: completion,
        timeout: timeout
      )
    )
  }

  func detachAndCompletePending() {
    invalidatePendingAttachments()
    handler = nil
    expectedIdentifier = nil
    let events = pending
    pending.removeAll()
    for event in events {
      event.timeout.cancel()
      event.completion.complete()
    }
  }

  private func expire(token: UUID) {
    guard let index = pending.firstIndex(where: { $0.token == token }) else { return }
    let event = pending.remove(at: index)
    event.completion.complete()
  }
}

struct TeraDiagnosticRecord: Codable, Sendable, Equatable {
  let name: String
  let category: String
  let level: String
  let fields: [String: String]
  let occurredAtUnixMilliseconds: Int64
}

actor TeraDiagnosticsBuffer: RadrootsTelemetry {
  private struct Entry: Sendable {
    let event: RadrootsTelemetryEvent
    let occurredAtUnixMilliseconds: Int64
  }

  private let capacity: Int
  private var events: [Entry] = []

  init(capacity: Int = 128) {
    self.capacity = min(max(capacity, 16), 256)
  }

  func record(_ event: RadrootsTelemetryEvent) {
    guard let event = TeraDiagnosticPolicy.sanitized(event) else { return }
    guard let occurredAtUnixMilliseconds = try? TeraClock.signedUnixMilliseconds(
      from: event.occurredAt
    ) else {
      return
    }
    events.append(
      Entry(
        event: event,
        occurredAtUnixMilliseconds: occurredAtUnixMilliseconds
      )
    )
    if events.count > capacity {
      events.removeFirst(events.count - capacity)
    }
  }

  func records() -> [TeraDiagnosticRecord] {
    events.map { entry in
      let event = entry.event
      return TeraDiagnosticRecord(
        name: event.name,
        category: event.category,
        level: event.level.rawValue,
        fields: event.fields.reduce(into: [String: String]()) { values, field in
          if values[field.key] == nil {
            values[field.key] = field.value.renderedValue
          }
        },
        occurredAtUnixMilliseconds: entry.occurredAtUnixMilliseconds
      )
    }
  }
}

private struct TeraDiagnosticsDocument: Codable, Sendable {
  let schema: String
  let appVersion: String
  let appBuild: String
  let runtimeCrate: String
  let runtimeVersion: String
  let runtimePhase: String
  let relayProfile: String?
  let relayState: String?
  let relayCount: Int
  let records: [TeraDiagnosticRecord]
}

struct TeraProductionLifecycleServices: Sendable {
  let coordinator: TeraLifecycleCoordinator
  let backgroundTransfer: any RadrootsBackgroundTransfer
}

actor TeraLifecycleCoordinator {
  private static let maximumExportBytes = 256 * 1024

  private let telemetry: any RadrootsTelemetry
  private let buffer: TeraDiagnosticsBuffer
  private let fileAccess: RadrootsAppleFileAccess?
  private let background: (transfer: any RadrootsBackgroundTransfer, identifier: String)?
  private let startupMaintenance: @Sendable (RadrootsAppleFileRoots) async -> Void
  private let attachmentOwner = UUID()
  private var mediaMaintenance: Task<Void, Never>?
  private var attachmentAttempts: [UUID: Task<Bool, Never>] = [:]

  init(
    telemetry: any RadrootsTelemetry,
    buffer: TeraDiagnosticsBuffer,
    fileAccess: RadrootsAppleFileAccess?,
    background: (transfer: any RadrootsBackgroundTransfer, identifier: String)? = nil,
    startupMaintenance: @escaping @Sendable (RadrootsAppleFileRoots) async -> Void = {
      _ = await TeraMediaCleanup.run(roots: $0)
    }
  ) {
    self.telemetry = TeraSanitizedTelemetry(sink: telemetry)
    self.buffer = buffer
    self.fileAccess = fileAccess
    self.background = background
    self.startupMaintenance = startupMaintenance
  }

  static func productionServices(
    roots: RadrootsAppleFileRoots, qualification: TeraRemoteQualificationEnvironment?
  ) throws -> TeraProductionLifecycleServices {
    let fileAccess = RadrootsAppleFileAccess(roots: roots)
    let buffer = TeraDiagnosticsBuffer()
    let logger = RadrootsAppleLoggerTelemetry(subsystem: roots.appIdentifier)
    let telemetry = RadrootsMultiplexTelemetry([
      logger,
      buffer,
    ])
    let identifier = try RadrootsBackgroundTransferValidation.normalizedIdentifier(
      TeraRemoteQualificationEnvironment.backgroundTransferIdentifier(
        appIdentifier: roots.appIdentifier, qualification: qualification
      )
    )
    let transfer = try RadrootsAppleBackgroundTransfer(
      roots: roots,
      sessionIdentifier: identifier
    )
    let coordinator = TeraLifecycleCoordinator(
      telemetry: telemetry,
      buffer: buffer,
      fileAccess: fileAccess,
      background: (transfer, identifier)
    )
    return TeraProductionLifecycleServices(
      coordinator: coordinator,
      backgroundTransfer: transfer
    )
  }

  static func disabled() -> TeraLifecycleCoordinator {
    let buffer = TeraDiagnosticsBuffer()
    return TeraLifecycleCoordinator(
      telemetry: buffer,
      buffer: buffer,
      fileAccess: nil
    )
  }

  static func testing(roots: RadrootsAppleFileRoots, capacity: Int = 128)
    -> TeraLifecycleCoordinator
  {
    let buffer = TeraDiagnosticsBuffer(capacity: capacity)
    return TeraLifecycleCoordinator(
      telemetry: buffer,
      buffer: buffer,
      fileAccess: RadrootsAppleFileAccess(roots: roots)
    )
  }

  @discardableResult
  func attachBackgroundEvents(admission: UUID? = nil) async -> Bool {
    guard let background, let roots = fileAccess?.roots else { return true }
    let router = TeraBackgroundEventRouter.shared
    let ticket: UUID = if let admission {
      admission
    } else {
      await router.attachmentTicket()
    }
    guard await MainActor.run(body: { UIApplication.shared.isProtectedDataAvailable }) else { return false }
    if mediaMaintenance == nil {
      // Explicit host-owned startup work; concurrent lifecycle callers await the
      // same bounded pass. Cancellation of a waiter does not abandon its fence.
      mediaMaintenance = Task { await startupMaintenance(roots) }
    }
    _ = await mediaMaintenance?.value
    guard await MainActor.run(body: { UIApplication.shared.isProtectedDataAvailable }) else { return false }
    if let attempt = attachmentAttempts[ticket] {
      return await attempt.value
    }
    let task = Task {
      await router.attach(
        identifier: background.identifier, admission: ticket, mediaRoot: roots.dataRoot, owner: attachmentOwner
      ) {
        identifier,
        completion in
        await background.transfer.handleEventsForBackgroundURLSession(
          identifier: identifier,
          completionHandler: completion
        )
      }
    }
    attachmentAttempts[ticket] = task
    let attached = await task.value
    attachmentAttempts[ticket] = nil
    return attached
  }

  func record(
    _ name: String,
    level: RadrootsTelemetryLevel = .info,
    fields: [String: String] = [:]
  ) async {
    let values = fields.prefix(8).sorted(by: { $0.key < $1.key }).compactMap { key, value in
      try? RadrootsTelemetryField.string(key, value)
    }
    guard
      let event = try? RadrootsTelemetryEvent(
        name: name,
        category: "ios_lifecycle",
        level: level,
        fields: values
      )
    else {
      return
    }
    await telemetry.record(event)
  }

  #if DEBUG
    func custodyQualificationRecords() async -> [TeraDiagnosticRecord] {
      await buffer.records()
    }
  #endif

  func prepareDiagnostics(
    snapshot: TeraRuntimeSnapshot,
    appVersion: String,
    appBuild: String,
    phase: String
  ) async throws -> RadrootsPreparedExportDocument {
    guard let fileAccess else {
      throw TeraRuntimeFailure.local(
        operation: "diagnostics.prepare",
        code: "ios.diagnostics.unavailable",
        safeMessage: "Diagnostics export is unavailable."
      )
    }
    let mediaUse = try TeraMediaProcessUse.admit(root: fileAccess.roots.dataRoot)
    defer { withExtendedLifetime(mediaUse) {} }
    let records = await buffer.records()
    let document = TeraDiagnosticsDocument(
      schema: "radroots.ios.diagnostics.v1",
      appVersion: TeraDiagnosticPolicy.version(appVersion),
      appBuild: TeraDiagnosticPolicy.build(appBuild),
      runtimeCrate: TeraDiagnosticPolicy.code(snapshot.crateName, allowed: ["tera_ffi"]),
      runtimeVersion: TeraDiagnosticPolicy.version(snapshot.crateVersion),
      runtimePhase: TeraDiagnosticPolicy.code(phase, allowed: TeraDiagnosticPolicy.phases),
      relayProfile: snapshot.relay.map { TeraDiagnosticPolicy.code($0.profile, allowed: ["public", "simulator_local", "simulator", "device_development", "unknown"]) },
      relayState: snapshot.relay.map { TeraDiagnosticPolicy.code($0.state, allowed: ["configured", "connecting", "read_only", "writable", "degraded", "offline", "failed", "closed", "unknown"]) },
      relayCount: snapshot.relay?.relays.count ?? 0,
      records: records
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(document)
    guard data.count <= Self.maximumExportBytes else {
      throw TeraRuntimeFailure.local(
        operation: "diagnostics.prepare",
        code: "ios.diagnostics.too_large",
        safeMessage: "The bounded diagnostics report could not be prepared."
      )
    }
    return try fileAccess.prepareExport(
      RadrootsExportDocumentRequest(
        source: .inlineData(data),
        suggestedFilename: "tera-diagnostics.json",
        mediaType: "application/json",
        sizeBytes: UInt64(data.count)
      )
    )
  }

  func releaseDiagnostics(_ export: RadrootsPreparedExportDocument) {
    guard let fileAccess else { return }
    try? fileAccess.releasePreparedExport(export)
  }
}
