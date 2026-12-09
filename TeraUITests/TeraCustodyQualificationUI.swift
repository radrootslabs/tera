import Foundation
import XCTest

@MainActor
extension TeraRemoteQualificationUITests {
  @objc func testManualDeviceForegroundCustodyRecovery() throws {
    try verifyDeviceCustody(.foreground)
  }

  @objc func testManualDeviceSystemTerminationCustodyRecovery() throws {
    try verifyDeviceCustody(.relaunch(.systemTermination))
  }

  @objc func testManualDeviceForceQuitCustodyRecovery() throws {
    try verifyDeviceCustody(.relaunch(.operatorForceQuit))
  }
}

@MainActor
struct TeraCustodyQualificationUI {
  enum Scenario: Equatable {
    case lock
    case foreground
    case relaunch(TeraCustodyQualificationTrace.ExitCause)

    var receiptName: String {
      switch self {
      case .lock: "lock-recovery"
      case .foreground: "foreground-recovery"
      case let .relaunch(cause): cause.rawValue + "-recovery"
      }
    }
  }

  private struct RecoveryReceipt: Encodable {
    let initial: TeraCustodyQualificationTrace
    let recovered: TeraCustodyQualificationTrace
    let equivalentIdentitySHA256: String
  }

  private struct RelaunchReceipt: Encodable {
    let recovery: RecoveryReceipt
    let exit: TeraCustodyQualificationTrace.ExitObservation
    let observedStopped: Bool
  }

  let app: XCUIApplication

  static func launch(
    environment: [String: String], networkProfile: String, scenario: Scenario
  ) throws -> Self {
    guard TeraCustodyQualificationTrace.isPhysicalDevice else {
      throw XCTSkip("Physical custody qualification requires an actual device")
    }
    _ = try XCTUnwrap(
      networkProfile == "public" ? networkProfile : nil,
      "Physical custody qualification requires the native presence policy"
    )
    let app = XCUIApplication()
    app.launchEnvironment = environment
    app.launchEnvironment[TeraCustodyQualificationTrace.scenarioKey] = scenario == .lock ? "lock" : "lifecycle"
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    let qualification = Self(app: app)
    try qualification.requireQualificationProbe()
    return qualification
  }

  func verify(
    _ scenario: Scenario, runID: String, test: XCTestCase, readPublicKey: (XCUIApplication) throws -> String
  ) throws {
    let originalKey = try readPublicKey(app)
    let initial = try capture()
    try require(initial.runID == runID && initial.mode == .nativePresence, "Require the selected native presence run")
    let exit = try recover(scenario, from: initial, test: test)

    try requireQualificationProbe()
    let recoveredKey = try readPublicKey(app)
    let recovered = try capture(after: initial.snapshotID)
    let identityMatches = originalKey == recoveredKey
    let receipt = RecoveryReceipt(
      initial: initial, recovered: recovered,
      equivalentIdentitySHA256: TeraCustodyQualificationTrace.sha256(Data(originalKey.utf8))
    )
    switch scenario {
    case .lock:
      try require(recovered.confirmsLockRecovery(from: initial, expectedRunID: runID, identityMatches: identityMatches),
                  "Require one complete observed lock, protected read denial and interactive unlock")
      try attach(receipt, name: scenario.receiptName, test: test)
    case .foreground:
      try require(recovered.confirmsForegroundReturn(from: initial, expectedRunID: runID, identityMatches: identityMatches),
                  "Require one same-process background-to-foreground cycle with the original identity")
      try attach(receipt, name: scenario.receiptName, test: test)
    case let .relaunch(cause):
      let exit = try XCTUnwrap(exit)
      try require(recovered.confirmsRelaunch(
        from: initial, expectedRunID: runID, identityMatches: identityMatches, expectedCause: cause,
        witness: exit
      ), "Require a witnessed app exit, bound external proof, new app process and interactive unlock")
      let proof = RelaunchReceipt(recovery: receipt, exit: exit.observation, observedStopped: exit.stopped)
      try attach(proof, name: scenario.receiptName, test: test)
    }
  }

  private func recover(
    _ scenario: Scenario, from initial: TeraCustodyQualificationTrace, test: XCTestCase
  ) throws -> TeraCustodyQualificationTrace.WitnessedExit? {
    switch scenario {
    case .lock:
      XCUIDevice.shared.press(.home)
      Thread.sleep(forTimeInterval: 60)
      app.activate()
      try unlockOriginalIdentity()
      return nil
    case .foreground:
      XCUIDevice.shared.press(.home)
      let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        app.state == .runningBackground || app.state == .runningBackgroundSuspended
      }, object: nil)
      try require(XCTWaiter.wait(for: [background], timeout: 10) == .completed, "Require app background before foreground return")
      app.activate()
      return nil
    case let .relaunch(cause):
      let exit = try waitForWitnessedExit(initial.exitChallenge(for: cause), test: test)
      if app.state == .notRunning {
        app.launch()
      } else {
        app.activate()
      }
      try unlockOriginalIdentity()
      return exit
    }
  }

  private func unlockOriginalIdentity() throws {
    try requireQualificationProbe()
    let unlock = app.buttons["Unlock identity"].firstMatch
    _ = try XCTUnwrap(
      unlock.waitForExistence(timeout: 80) ? unlock : nil,
      "The stopped identity must require native identity unlock"
    )
    unlock.tap()
    _ = try XCTUnwrap(
      app.tabBars.firstMatch.waitForExistence(timeout: 40) ? app.tabBars.firstMatch : nil,
      "The original identity must unlock after user presence"
    )
  }

  private func waitForWitnessedExit(
    _ challenge: TeraCustodyQualificationTrace.ExitChallenge, test: XCTestCase
  ) throws -> TeraCustodyQualificationTrace.WitnessedExit {
    let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
    let directory = documents.appendingPathComponent("tera-custody-\(challenge.runID)-\(challenge.cause.rawValue)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let write = try JSONEncoder().encode(challenge)
    try write.write(to: directory.appendingPathComponent("challenge.json"), options: .atomic)
    try attach(challenge, name: "exit-challenge", test: test)

    XCUIDevice.shared.press(.home)
    let stopped = app.wait(for: .notRunning, timeout: 180)
    try require(stopped, "The original process must exit independently of the test")
    let exitFile = directory.appendingPathComponent("exit.json")
    let supplied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      FileManager.default.fileExists(atPath: exitFile.path)
    }, object: nil)
    try require(XCTWaiter.wait(for: [supplied], timeout: 120) == .completed, "The independent exit witness is required")
    let exit = try JSONDecoder().decode(
      TeraCustodyQualificationTrace.ExitObservation.self,
      from: read(exitFile, limit: TeraCustodyQualificationTrace.maximumEncodedBytes)
    )
    let evidence = try read(directory.appendingPathComponent("exit-evidence"), limit: TeraCustodyQualificationTrace.maximumExitEvidenceBytes)
    try require(exit.matches(challenge, evidence: evidence), "The witness must match this process, snapshot and exact evidence")
    return .init(stopped: stopped, observation: exit, evidence: evidence)
  }

  private func read(_ file: URL, limit: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let data = try XCTUnwrap(handle.read(upToCount: limit + 1))
    try require(!data.isEmpty && data.count <= limit, "Exit evidence input must be nonempty and bounded")
    return data
  }

  private func require(_ condition: Bool, _ message: String) throws {
    _ = try XCTUnwrap(condition ? true : nil, message)
  }

  private func attach(_ receipt: some Encodable, name: String, test: XCTestCase) throws {
    let attachment = try XCTAttachment(
      data: JSONEncoder().encode(receipt), uniformTypeIdentifier: "public.json"
    )
    attachment.name = "tera-custody-\(name).json"
    attachment.lifetime = .keepAlways
    test.add(attachment)
  }

  @discardableResult
  private func requireQualificationProbe() throws -> XCUIElement {
    let probe = app.buttons["tera.qualification.custody.trace"].firstMatch
    return try XCTUnwrap(probe.waitForExistence(timeout: 10) ? probe : nil, "Require the isolated native qualification app")
  }

  private func capture(after previous: UUID? = nil) throws -> TeraCustodyQualificationTrace {
    let probe = try requireQualificationProbe()
    probe.tap()
    let updated = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard let trace = Self.decode(probe.value) else { return false }
        return trace.snapshotID != previous
      }, object: nil
    )
    _ = try XCTUnwrap(
      XCTWaiter.wait(for: [updated], timeout: 10) == .completed ? probe : nil,
      "The running app must supply a fresh custody observation"
    )
    return try XCTUnwrap(Self.decode(probe.value))
  }

  private static func decode(_ value: Any?) -> TeraCustodyQualificationTrace? {
    guard let text = value as? String,
          text.utf8.count <= TeraCustodyQualificationTrace.maximumEncodedBytes
    else { return nil }
    return try? JSONDecoder().decode(TeraCustodyQualificationTrace.self, from: Data(text.utf8))
  }
}
