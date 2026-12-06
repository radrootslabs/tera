import CryptoKit
import Foundation
import TeraKitBindings

struct TeraRemoteQualificationAuthorizationEvidence: Codable, Equatable {
  static let schema = "radroots.ios.remote-qualification.authorization-evidence.v1"
  static let digestDomain = "radroots.ios.remote-qualification.authorization-digest.v1\0"
  static let maximumEncodedBytes = 512

  let schema: String
  let schemaVersion: UInt16
  let authorizationDigestSHA256: String

  enum CodingKeys: String, CodingKey {
    case schema
    case schemaVersion = "schema_version"
    case authorizationDigestSHA256 = "authorization_digest_sha256"
  }

  init(runID: String, request: HostSigningRequest, signatureHex: String) {
    schema = Self.schema
    schemaVersion = 1
    authorizationDigestSHA256 = Self.digest(
      fields: [
        Data(runID.utf8),
        Data(request.operationId.utf8),
        Data(request.artifactId.utf8),
        Data(request.signerRequestId.utf8),
        Data(request.publicKey.utf8),
        Data(request.expectedEventId.utf8),
        request.eventIdDigest,
        Data(signatureHex.utf8),
      ]
    )
  }

  private static func digest(fields: [Data]) -> String {
    var hasher = SHA256()
    hasher.update(data: Data(digestDomain.utf8))
    for field in fields {
      var length = UInt64(field.count).bigEndian
      withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
      hasher.update(data: field)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

struct TeraRemoteQualificationEvidenceStore: Sendable {
  static let evidenceFileName = "authorization-evidence.v1.json"
  static let legacyAuthorizationFileName = "radroots-remote-qualification-bud11.json"

  let runID: String
  let directory: URL
  let evidenceFile: URL
  let legacyAuthorizationFile: URL

  init(
    runID: String,
    temporaryRoot: URL,
    documentsRoot: URL
  ) {
    self.runID = runID
    directory = temporaryRoot
      .appendingPathComponent("radroots-qualification-evidence", isDirectory: true)
      .appendingPathComponent(runID, isDirectory: true)
    evidenceFile = directory.appendingPathComponent(Self.evidenceFileName)
    legacyAuthorizationFile = documentsRoot.appendingPathComponent(
      Self.legacyAuthorizationFileName
    )
  }

  static func current(fileManager: FileManager = .default) throws -> Self? {
    try forEnvironment(TeraRemoteQualificationEnvironment.current(), fileManager: fileManager)
  }

  static func forEnvironment(
    _ environment: TeraRemoteQualificationEnvironment?, fileManager: FileManager = .default
  ) throws -> Self? {
    guard let environment else {
      return nil
    }
    guard let documentsRoot = fileManager.urls(
      for: .documentDirectory,
      in: .userDomainMask
    ).first else {
      throw CocoaError(.fileNoSuchFile)
    }
    return Self(
      runID: environment.runID,
      temporaryRoot: fileManager.temporaryDirectory,
      documentsRoot: documentsRoot
    )
  }

  static func cleanupLegacyAuthorization(fileManager: FileManager = .default) throws {
    guard let documentsRoot = fileManager.urls(
      for: .documentDirectory,
      in: .userDomainMask
    ).first else {
      throw CocoaError(.fileNoSuchFile)
    }
    let legacy = documentsRoot.appendingPathComponent(Self.legacyAuthorizationFileName)
    if fileManager.fileExists(atPath: legacy.path) {
      try fileManager.removeItem(at: legacy)
    }
  }

  func prepare() throws {
    try cleanup()
  }

  func record(request: HostSigningRequest, signatureHex: String) throws {
    let evidence = TeraRemoteQualificationAuthorizationEvidence(
      runID: runID,
      request: request,
      signatureHex: signatureHex
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(evidence)
    guard data.count <= TeraRemoteQualificationAuthorizationEvidence.maximumEncodedBytes else {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    let fileManager = FileManager()
    try fileManager.createDirectory(
      at: directory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    try data.write(to: evidenceFile, options: [.atomic, .completeFileProtection])
    try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: evidenceFile.path)
  }

  func cleanup() throws {
    let fileManager = FileManager()
    for url in [legacyAuthorizationFile, evidenceFile, directory] where fileManager.fileExists(atPath: url.path) {
      try fileManager.removeItem(at: url)
    }
  }
}

enum TeraRemoteQualificationEvidence {
  static func prepare(
    qualification: TeraRemoteQualificationEnvironment?
  ) throws -> TeraRemoteQualificationEvidenceStore? {
    try TeraRemoteQualificationEvidenceStore.cleanupLegacyAuthorization()
    let store = try TeraRemoteQualificationEvidenceStore.forEnvironment(qualification)
    try store?.prepare()
    return store
  }

  static func recordBlossomAuthorization(
    request: HostSigningRequest,
    signatureHex: String
  ) throws {
    guard try TeraRemoteQualificationEnvironment.current()?.networkMode
      == .isolatedLoopback
    else { return }
    try TeraRemoteQualificationEvidenceStore.current()?.record(
      request: request,
      signatureHex: signatureHex
    )
  }
}
