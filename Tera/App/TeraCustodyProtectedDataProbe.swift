#if DEBUG
  import Darwin
  import Foundation
  import UIKit

  struct TeraCustodyQualificationAdmission: Equatable {
    let runID: String
    let observeLock: Bool

    static func current(
      environment: [String: String] = ProcessInfo.processInfo.environment,
      isPhysicalDevice: Bool = TeraCustodyQualificationTrace.isPhysicalDevice
    ) -> Self? {
      guard isPhysicalDevice, environment["TERA_IOS_UI_TEST_SHELL"] != "1",
            let scenario = environment[TeraCustodyQualificationTrace.scenarioKey],
            scenario == "lock" || scenario == "lifecycle",
            let qualification = try? TeraRemoteQualificationEnvironment.current(environment: environment),
            qualification.networkMode == .publicEndpoint,
            !qualification.automatesIdentity
      else { return nil }
      return Self(runID: qualification.runID, observeLock: scenario == "lock")
    }
  }

  @MainActor
  final class TeraCustodyProtectedDataProbe {
    enum Access: Equatable {
      case open, denied, unavailable
    }

    private let access: () -> Access
    private let keepsBackgroundTime: Bool
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expiration: Task<Void, Never>?

    init(keepsBackgroundTime: Bool = false, access: @escaping () -> Access) {
      self.keepsBackgroundTime = keepsBackgroundTime
      self.access = access
    }

    static func protectedFile(runID: String) throws -> Self {
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("tera-custody-\(runID).canary", isDirectory: false)
      try Data([0]).write(to: file, options: [.atomic, .completeFileProtection])
      let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
      let protection = attributes[.protectionKey]
      guard protection as? FileProtectionType == .complete || protection as? String == FileProtectionType.complete.rawValue else {
        throw CocoaError(.fileWriteUnknown)
      }
      return Self(keepsBackgroundTime: true) { Self.open(file) }
    }

    func requireReadable() throws {
      guard access() == .open else { throw CocoaError(.fileReadNoPermission) }
    }

    func observeDenial() async -> Bool {
      // The OS warning may precede the protection change. Reopen the canary
      // briefly, without retaining an open file descriptor across the lock.
      for _ in 0 ..< 30 where !Task.isCancelled {
        switch access() {
        case .denied: return true
        case .unavailable: return false
        case .open:
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
      }
      return false
    }

    func endBackgroundObservation() {
      expiration?.cancel()
      expiration = nil
      guard backgroundTask != .invalid else { return }
      UIApplication.shared.endBackgroundTask(backgroundTask)
      backgroundTask = .invalid
    }

    func beginBackgroundObservation() {
      guard keepsBackgroundTime, backgroundTask == .invalid else { return }
      backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Custody lock observation") { [weak self] in
        self?.endBackgroundObservation()
      }
      guard backgroundTask != .invalid else { return }
      expiration = Task {
        do { try await Task.sleep(for: .seconds(25)) } catch { return }
        endBackgroundObservation()
      }
    }

    private static func open(_ file: URL) -> Access {
      let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard descriptor >= 0 else {
        return errno == EACCES || errno == EPERM ? .denied : .unavailable
      }
      _ = Darwin.close(descriptor)
      return .open
    }
  }
#endif
