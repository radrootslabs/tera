import Foundation
@testable import TeraApp
import XCTest

@MainActor
final class TeraCustodyQualificationTraceTests: XCTestCase {
  private let runID = "custody-fixture"
  private let process = UUID()
  private let lockSequence: [TeraCustodyQualificationTrace.Observation] = [
    .background, .protectedDataUnavailable, .protectedReadDenied,
    .protectedDataAvailable, .foreground, .interactiveUnlock,
  ]

  func testSuspendedLifecycleAdmitsCompleteOrderedCustodyRecovery() async throws {
    let fixture = try await TeraSessionResourceTests.Fixture()
    defer { fixture.state.remove() }
    let model = TeraAppModel(sessionStore: fixture.session, runtimeClient: fixture.client, environment: [:])
    await model.start()
    let initialIdentity = await fixture.identity.snapshot()
    XCTAssertNotNil(initialIdentity.publicKeyHex)
    let unlocked = await trace(model.diagnosticsStore.custodyQualificationObservations())
    await model.suspend()
    await model.resume()
    let returnedWithoutLock = await trace(model.diagnosticsStore.custodyQualificationObservations())
    let foregroundIdentity = await fixture.identity.snapshot()
    let foregroundIdentityMatches = initialIdentity.publicKeyHex == foregroundIdentity.publicKeyHex
    XCTAssertTrue(returnedWithoutLock.confirmsForegroundReturn(
      from: unlocked, expectedRunID: runID, identityMatches: foregroundIdentityMatches
    ))
    XCTAssertFalse(returnedWithoutLock.confirmsLockRecovery(
      from: unlocked, expectedRunID: runID, identityMatches: foregroundIdentityMatches
    ))

    var probeAccess = TeraCustodyProtectedDataProbe.Access.open
    let probe = TeraCustodyProtectedDataProbe { probeAccess }
    try model.diagnosticsStore.armCustodyProtectedDataProbe(probe)

    await model.suspend()
    probeAccess = .denied
    await model.updateProtectedDataAvailability(false)
    XCTAssertEqual(model.phase, .stopped)
    probeAccess = .open
    await model.updateProtectedDataAvailability(true)
    await model.resume()
    guard case .identityLocked = model.phase else { return XCTFail("The original identity must require unlock") }
    await model.unlockIdentity()
    let unlockedIdentity = await fixture.identity.snapshot()
    guard case .running = model.phase else { return XCTFail("The original identity must resume") }
    let returned = await trace(model.diagnosticsStore.custodyQualificationObservations())

    XCTAssertEqual(returned.observations, returnedWithoutLock.observations + lockSequence)
    XCTAssertTrue(returned.confirmsLockRecovery(
      from: returnedWithoutLock, expectedRunID: runID, identityMatches: initialIdentity.publicKeyHex == unlockedIdentity.publicKeyHex
    ))
    XCTAssertNotNil(unlockedIdentity.publicKeyHex)
  }

  func testProtectedReadProbeRejectsMissingCanaryAndOnlyObservesDenial() async throws {
    let diagnostics = TeraDiagnosticsStore(coordinator: .disabled())
    let missing = TeraCustodyProtectedDataProbe { .unavailable }
    XCTAssertThrowsError(try diagnostics.armCustodyProtectedDataProbe(missing))
    let missingDenied = await missing.observeDenial()
    XCTAssertFalse(missingDenied)

    var opens = 0
    let delayed = TeraCustodyProtectedDataProbe {
      opens += 1
      return opens < 3 ? .open : .denied
    }
    try diagnostics.armCustodyProtectedDataProbe(delayed)
    let didObserve = await delayed.observeDenial()
    XCTAssertTrue(didObserve)
    XCTAssertEqual(opens, 3)
  }

  func testLockRecoveryRejectsTabReturnAndUnprovenDenial() {
    let initial = trace([.interactiveUnlock])
    let unproven: [[TeraCustodyQualificationTrace.Observation]] = [
      [.background],
      [.background, .interactiveUnlock],
      [.background, .protectedDataUnavailable, .protectedDataAvailable, .foreground, .interactiveUnlock],
      [.background, .protectedDataUnavailable, .protectedDataAvailable, .protectedReadDenied, .foreground, .interactiveUnlock],
      [.background, .protectedDataUnavailable, .protectedReadDenied, .protectedDataAvailable],
      [.background, .protectedDataUnavailable, .protectedReadDenied, .protectedDataAvailable, .background, .foreground, .interactiveUnlock],
      [.background, .protectedDataUnavailable, .foreground, .protectedReadDenied, .protectedDataAvailable, .interactiveUnlock],
    ]
    for observations in unproven {
      XCTAssertFalse(trace(initial.observations + observations).confirmsLockRecovery(
        from: initial, expectedRunID: runID, identityMatches: true
      ))
    }
  }

  func testForegroundReturnAcceptsOnlyOneUnlockedCycle() {
    let initial = trace([])
    let rejected: [[TeraCustodyQualificationTrace.Observation]] = [
      [], [.foreground], [.background, .foreground, .background, .foreground], lockSequence,
    ]
    for events in rejected {
      XCTAssertFalse(trace(events).confirmsForegroundReturn(from: initial, expectedRunID: runID, identityMatches: true))
    }
    let foreground = trace([.background, .foreground])
    XCTAssertTrue(foreground.confirmsForegroundReturn(from: initial, expectedRunID: runID, identityMatches: true))
    XCTAssertFalse(foreground.confirmsForegroundReturn(from: initial, expectedRunID: runID, identityMatches: false))
  }

  func testCustodyProbeAdmitsOnlyExplicitPhysicalNativePresence() {
    var environment = [
      TeraCustodyQualificationTrace.scenarioKey: "lock",
      TeraRemoteQualificationEnvironment.enabledKey: "1",
      TeraRemoteQualificationEnvironment.runIDKey: runID,
      TeraRemoteQualificationEnvironment.relayURLsKey: "wss://relay.example.test",
      TeraRemoteQualificationEnvironment.blossomOriginsKey: "https://blossom.example.test",
      TeraRemoteQualificationEnvironment.networkProfileKey: "public",
    ]
    XCTAssertEqual(
      TeraCustodyQualificationAdmission.current(environment: environment, isPhysicalDevice: true),
      TeraCustodyQualificationAdmission(runID: runID, observeLock: true)
    )
    XCTAssertNil(TeraCustodyQualificationAdmission.current(environment: environment, isPhysicalDevice: false))
    environment["TERA_IOS_UI_TEST_SHELL"] = "1"
    XCTAssertNil(TeraCustodyQualificationAdmission.current(environment: environment, isPhysicalDevice: true))

    environment["TERA_IOS_UI_TEST_SHELL"] = nil
    environment[TeraCustodyQualificationTrace.scenarioKey] = "lifecycle"
    XCTAssertEqual(
      TeraCustodyQualificationAdmission.current(environment: environment, isPhysicalDevice: true),
      TeraCustodyQualificationAdmission(runID: runID, observeLock: false)
    )
    environment[TeraRemoteQualificationEnvironment.networkProfileKey] = "simulator"
    environment[TeraRemoteQualificationEnvironment.relayURLsKey] = "ws://127.0.0.1:43111"
    environment[TeraRemoteQualificationEnvironment.blossomOriginsKey] = "http://127.0.0.1:43112"
    XCTAssertNil(TeraCustodyQualificationAdmission.current(environment: environment, isPhysicalDevice: true))
  }

  func testLockRecoveryRejectsBootstrapChangedIdentityAndNewProcess() {
    #if targetEnvironment(simulator)
      XCTAssertFalse(TeraCustodyQualificationTrace.isPhysicalDevice)
    #endif
    let initial = trace([])
    let returned = trace(lockSequence)
    for mode in [TeraCustodyQualificationTrace.Mode.automatedBootstrap, .testShell] {
      XCTAssertFalse(trace(lockSequence, mode: mode).confirmsLockRecovery(
        from: initial, expectedRunID: runID, identityMatches: true
      ))
    }
    XCTAssertFalse(returned.confirmsLockRecovery(
      from: initial, expectedRunID: runID, identityMatches: false
    ))
    XCTAssertFalse(returned.confirmsLockRecovery(
      from: initial, expectedRunID: "different-run", identityMatches: true
    ))
    XCTAssertFalse(trace(lockSequence, processID: UUID()).confirmsLockRecovery(
      from: initial, expectedRunID: runID, identityMatches: true
    ))
  }

  func testLockRecoveryRejectsAStaleOrTruncatedTrace() {
    let initial = trace([.interactiveUnlock])
    XCTAssertFalse(initial.confirmsLockRecovery(
      from: initial, expectedRunID: runID, identityMatches: true
    ))
    XCTAssertFalse(trace(lockSequence).confirmsLockRecovery(
      from: initial, expectedRunID: runID, identityMatches: true
    ))
    let oversized = Array(
      repeating: TeraCustodyQualificationTrace.Observation.background,
      count: TeraCustodyQualificationTrace.maximumObservations
    ) + lockSequence
    XCTAssertFalse(trace(oversized).confirmsLockRecovery(
      from: trace([]), expectedRunID: runID, identityMatches: true
    ))
  }

  func testRelaunchRequiresWitnessForEachDistinctExitCause() {
    let initial = trace([.background])
    let newProcess = trace([.interactiveUnlock], processID: UUID())
    let sameProcess = trace([.interactiveUnlock])
    let evidence = Data("synthetic exit witness".utf8)
    let digest = TeraCustodyQualificationTrace.sha256(evidence)
    for cause in [
      TeraCustodyQualificationTrace.ExitCause.systemTermination, .operatorForceQuit,
    ] {
      let observation = TeraCustodyQualificationTrace.ExitObservation(
        challenge: initial.exitChallenge(for: cause), evidenceSHA256: digest
      )
      let witness = TeraCustodyQualificationTrace.WitnessedExit(
        stopped: true, observation: observation, evidence: evidence
      )
      let otherCause: TeraCustodyQualificationTrace.ExitCause =
        cause == .systemTermination ? .operatorForceQuit : .systemTermination
      XCTAssertTrue(newProcess.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: true,
        expectedCause: cause, witness: witness
      ))
      XCTAssertFalse(newProcess.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: true,
        expectedCause: otherCause, witness: witness
      ))
      XCTAssertFalse(sameProcess.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: true,
        expectedCause: cause, witness: witness
      ))
      XCTAssertFalse(newProcess.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: true,
        expectedCause: cause, witness: .init(stopped: false, observation: observation, evidence: evidence)
      ))
      XCTAssertFalse(newProcess.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: true,
        expectedCause: cause, witness: .init(stopped: true, observation: observation, evidence: Data([0]))
      ))
      XCTAssertFalse(newProcess.confirmsRelaunch(
        from: trace([.background]), expectedRunID: runID, identityMatches: true,
        expectedCause: cause, witness: witness
      ))
    }
    let testExit = TeraCustodyQualificationTrace.ExitObservation(
      challenge: initial.exitChallenge(for: .testTermination), evidenceSHA256: digest
    )
    XCTAssertFalse(newProcess.confirmsRelaunch(
      from: initial, expectedRunID: runID, identityMatches: true,
      expectedCause: .testTermination, witness: .init(stopped: true, observation: testExit, evidence: evidence)
    ))
  }

  private func trace(
    _ observations: [TeraCustodyQualificationTrace.Observation],
    mode: TeraCustodyQualificationTrace.Mode = .nativePresence, processID: UUID? = nil
  ) -> TeraCustodyQualificationTrace {
    TeraCustodyQualificationTrace(
      runID: runID, processID: processID ?? process, snapshotID: UUID(),
      mode: mode, observations: observations
    )
  }
}
