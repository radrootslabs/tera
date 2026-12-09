import CryptoKit
import Foundation

struct TeraCustodyQualificationTrace: Codable, Equatable, Sendable {
  enum Mode: String, Codable, Equatable, Sendable {
    case nativePresence
    case automatedBootstrap
    case testShell
  }

  enum Observation: String, Codable, Equatable, Sendable {
    case background
    case foreground
    case protectedDataUnavailable
    case protectedReadDenied
    case protectedDataAvailable
    case interactiveUnlock
  }

  enum ExitCause: String, Codable, Equatable, Sendable {
    case systemTermination
    case operatorForceQuit
    case testTermination
  }

  struct ExitChallenge: Codable, Equatable, Sendable {
    let runID: String
    let processID: UUID
    let snapshotID: UUID
    let cause: ExitCause
  }

  struct ExitObservation: Codable, Sendable {
    let challenge: ExitChallenge
    let evidenceSHA256: String

    func matches(_ expected: ExitChallenge, evidence: Data) -> Bool {
      challenge == expected && !evidence.isEmpty && evidence.count <= maximumExitEvidenceBytes
        && evidenceSHA256 == sha256(evidence)
    }
  }

  struct WitnessedExit: Sendable {
    let stopped: Bool
    let observation: ExitObservation
    let evidence: Data
  }

  static let scenarioKey = "TERA_IOS_UI_TEST_CUSTODY_EVIDENCE"
  static let maximumObservations = 256
  static let maximumEncodedBytes = 16 * 1024
  static let maximumExitEvidenceBytes = 64 * 1024

  static let isPhysicalDevice: Bool = {
    #if os(iOS) && !targetEnvironment(simulator)
      true
    #else
      false
    #endif
  }()

  let runID: String
  let processID: UUID
  let snapshotID: UUID
  let mode: Mode
  let observations: [Observation]

  func confirmsLockRecovery(
    from initial: Self, expectedRunID: String, identityMatches: Bool
  ) -> Bool {
    guard let recent = newObservations(from: initial, expectedRunID: expectedRunID, identityMatches: identityMatches)
    else { return false }
    let loss: [Observation] = [.background, .protectedDataUnavailable, .protectedReadDenied]
    // UIKit may announce data availability before or after the scene activates.
    return recent == loss + [.protectedDataAvailable, .foreground, .interactiveUnlock]
      || recent == loss + [.foreground, .protectedDataAvailable, .interactiveUnlock]
  }

  func confirmsForegroundReturn(from initial: Self, expectedRunID: String, identityMatches: Bool) -> Bool {
    newObservations(from: initial, expectedRunID: expectedRunID, identityMatches: identityMatches)
      == [.background, .foreground]
  }

  func exitChallenge(for cause: ExitCause) -> ExitChallenge {
    ExitChallenge(runID: runID, processID: processID, snapshotID: snapshotID, cause: cause)
  }

  func confirmsRelaunch(
    from initial: Self, expectedRunID: String, identityMatches: Bool,
    expectedCause: ExitCause, witness: WitnessedExit
  ) -> Bool {
    follows(initial, expectedRunID: expectedRunID, identityMatches: identityMatches)
      && processID != initial.processID
      && witness.stopped
      && expectedCause != .testTermination
      && witness.observation.matches(initial.exitChallenge(for: expectedCause), evidence: witness.evidence)
      && observations.contains(.interactiveUnlock)
  }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func newObservations(from initial: Self, expectedRunID: String, identityMatches: Bool) -> [Observation]? {
    guard follows(initial, expectedRunID: expectedRunID, identityMatches: identityMatches),
          processID == initial.processID,
          observations.starts(with: initial.observations)
    else { return nil }
    return observations.dropFirst(initial.observations.count).reduce(into: [Observation]()) { result, observation in
      if result.last != observation {
        result.append(observation)
      }
    }
  }

  private func follows(
    _ initial: Self, expectedRunID: String, identityMatches: Bool
  ) -> Bool {
    identityMatches && !expectedRunID.isEmpty
      && runID == expectedRunID && initial.runID == expectedRunID
      && mode == .nativePresence && initial.mode == .nativePresence
      && snapshotID != initial.snapshotID
      && observations.count <= Self.maximumObservations
      && initial.observations.count <= Self.maximumObservations
  }
}
