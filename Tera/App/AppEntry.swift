import Foundation
import SwiftUI

public enum TeraAppRelease: Sendable {
  public static let version = "0.1.0-alpha"
}

public struct TeraAppView: View {
  public init() {}

  public var body: some View {
    TeraProvider {
      AppEntry()
    }
  }
}

struct AppEntry: View {
  @EnvironmentObject private var appModel: TeraAppModel

  var body: some View {
    #if DEBUG
      if ProcessInfo.processInfo.environment["TERA_IOS_UI_TEST_SHELL"] == "1",
        ProcessInfo.processInfo.environment["TERA_IOS_UI_TEST_ACCESSIBILITY"] != nil
      {
        TeraAccessibilityUITestSurface()
      } else if let qualification = TeraCustodyQualificationAdmission.current() {
        product.safeAreaInset(edge: .bottom) {
          TeraCustodyQualificationProbe(qualification: qualification)
        }
      } else {
        product
      }
    #else
      product
    #endif
  }

  private var product: some View {
    Group {
      if case let .running(snapshot) = appModel.phase {
        TeraRootShell(
          snapshot: snapshot,
          stores: appModel.productStores
        )
      } else {
        RuntimeStatusView(
          phase: appModel.phase,
          retry: { Task { await appModel.retry() } },
          createIdentity: { Task { await appModel.createIdentity() } },
          importIdentity: { material in
            Task { await appModel.importIdentity(material) }
          },
          unlockIdentity: { Task { await appModel.unlockIdentity() } },
          recoverIdentity: { Task { await appModel.recoverIdentity() } },
          applyConfigurationReconfiguration: {
            Task { await appModel.applyConfigurationReconfiguration() }
          }
        )
      }
    }
    .accessibilityIdentifier("radroots.app_entry")
  }
}

#if DEBUG
  private struct TeraCustodyQualificationProbe: View {
    @EnvironmentObject private var appModel: TeraAppModel
    @State private var trace = ""

    static let processID = UUID()
    let qualification: TeraCustodyQualificationAdmission

    var body: some View {
      Button("Capture custody observations") {
        Task {
          trace = ""
          guard case .running = appModel.phase else { return }
          let diagnostics = appModel.diagnosticsStore
          if qualification.observeLock {
            do {
              try diagnostics.armCustodyProtectedDataProbe(.protectedFile(runID: qualification.runID))
            } catch {
              return
            }
          }
          let observations = await diagnostics.custodyQualificationObservations()
          let snapshot = TeraCustodyQualificationTrace(
            runID: qualification.runID,
            processID: Self.processID,
            snapshotID: UUID(),
            mode: .nativePresence,
            observations: observations
          )
          if let data = try? JSONEncoder().encode(snapshot),
             let encoded = String(bytes: data, encoding: .utf8)
          {
            trace = encoded
          }
        }
      }
      .accessibilityIdentifier("tera.qualification.custody.trace")
      .accessibilityValue(trace)
    }
  }
#endif
