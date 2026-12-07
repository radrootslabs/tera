#if DEBUG
  import RadrootsKit
  import SwiftUI

  /// Isolated presentation qualification: real stores and SQLite, no credentials
  /// or external relays. The photo fixture cannot confirm durability or upload bytes.
  struct TeraAccessibilityUITestSurface: View {
    @StateObject private var fixture = TeraAccessibilityFixture()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    private let scenario = ProcessInfo.processInfo.environment["TERA_IOS_UI_TEST_ACCESSIBILITY"]

    private var usesDetailFixture: Bool {
      scenario?.hasPrefix("report-") == true || scenario == "thread-continuation"
    }

    var body: some View {
      Group {
        if let scenario, usesDetailFixture {
          TeraDetailUIFixture(scenario: scenario)
        } else if scenario == "failure" || scenario == "identity" {
          RuntimeStatusView(phase: scenario == "identity" ? .identityRequired : .failed(.local(
            operation: "fixture", code: "ios.fixture.unavailable", safeMessage: "Local state is unavailable."
          )), retry: { fixture.retried = true }, createIdentity: {}, importIdentity: { _ in },
                            unlockIdentity: {}, recoverIdentity: {}, applyConfigurationReconfiguration: {})
          .overlay(alignment: .bottom) {
            if fixture.retried {
              Text("Local state checked").accessibilityIdentifier("tera.test.accessibility.retried")
            }
          }
        } else if let stores = fixture.stores, let snapshot = fixture.snapshot {
          if scenario == "profile-read-failure" {
            TeraMeSheet(
              runtimeSnapshot: snapshot, context: .defaultContext(snapshot: snapshot), store: fixture.unavailableProfile,
              todayStore: stores.today, addStore: stores.add, settingsStore: stores.settings, mediaStore: stores.media,
              revise: { _ in }, retract: { _ in }
            )
            .environmentObject(stores.visibility)
          } else if scenario == "author-visibility" {
            visibilitySettings(stores.visibility)
          } else {
            TeraRootShell(snapshot: snapshot, stores: stores)
          }
        } else {
          Text(fixture.failure ?? "Preparing isolated accessibility fixture")
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("tera.test.accessibility.root")
      .accessibilityValue(Text(verbatim: "text=\(textSize); reduceMotion=\(reduceMotion)"))
      .task {
        if !usesDetailFixture {
          await fixture.start(cameraAccess: scenario == "denied-camera" ? .denied : .unavailable)
        }
      }
      .overlay {
        if scenario == "save-error", !fixture.hasPreparedSaveError {
          Button("Prepare unconfirmed Save") {
            Task { await fixture.prepareSaveError() }
          }
          .buttonStyle(.borderedProminent)
        }
      }
    }

    private func visibilitySettings(_ store: TeraVisibilityStore) -> some View {
      let author = "c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5"
      return NavigationStack {
        Form {
          TeraVisibilitySettingsSection()
        }
        .navigationTitle("Visibility")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { TeraAuthorVisibilityMenu(author: author) }
      }
      .environmentObject(store)
    }
  }

  private struct TeraDetailUIFixture: View {
    let scenario: String
    @StateObject private var media: TeraMediaStore
    @StateObject private var visibility: TeraVisibilityStore
    @State private var mailAttempts = 0
    @State private var lastMailURL: URL?

    init(scenario: String) {
      let client = TeraRuntimeClient.production()
      self.scenario = scenario
      _media = StateObject(wrappedValue: TeraMediaStore(runtimeClient: client))
      _visibility = StateObject(wrappedValue: TeraVisibilityStore(runtimeClient: client))
    }

    var body: some View {
      NavigationStack {
        switch scenario {
        case "report-post":
          TeraTodayDetailView(
            card: Self.card(), context: nil, mediaStore: media,
            canRevise: false, canRetract: false, revise: { _ in }, retract: { _ in },
            loadReplies: { _ in nil }
          )
        case "thread-continuation":
          TeraTodayDetailView(
            card: Self.card(thread: [Self.reply("First synthetic reply", eventDigit: "c")],
                            nextCursor: Self.replyCursor),
            context: nil, mediaStore: media,
            canRevise: false, canRetract: false, revise: { _ in }, retract: { _ in },
            loadReplies: { cursor in
              guard cursor == Self.replyCursor else { return nil }
              return TeraThreadPage(cardID: Self.cardID, items: [Self.reply("Next synthetic reply", eventDigit: "d")],
                                    nextCursor: nil)
            }
          )
        case "report-author":
          TeraProfileView(
            profile: .init(authorPublicKey: Self.author, name: "Synthetic author", displayName: nil, about: nil,
                           picture: nil, banner: nil, nip05: nil, website: nil, lightningAddress: nil),
            context: nil, mediaStore: media
          )
        default:
          Form {
            TeraSupportSettingsSection()
            Text("Mail app attempts \(mailAttempts)")
              .accessibilityIdentifier("tera.test.report.mail_attempts")
          }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if let lastMailURL {
          Text("Simulated mail request")
            .accessibilityIdentifier("tera.test.report.mail_request")
            .accessibilityValue(Text(verbatim: lastMailURL.absoluteString))
        }
      }
      .environmentObject(visibility)
      .environment(\.openURL, OpenURLAction { url in
        mailAttempts += 1
        lastMailURL = url
        return mailAttempts == 1 ? .discarded : .handled
      })
    }

    private static let author = String(repeating: "a", count: 64)
    private static let event = String(repeating: "b", count: 64)
    private static let cardID = "report-fixture-post"
    private static let replyCursor = "synthetic-reply-cursor"

    private static func reply(_ content: String, eventDigit: String) -> TeraThreadEntry {
      TeraThreadEntry(
        id: String(repeating: eventDigit, count: 64), authorPublicKey: author, content: content,
        authoredAtUnixSeconds: 2, type: .reply, root: event, parentEventID: event, authorProfile: nil
      )
    }

    private static func card(thread: [TeraThreadEntry] = [], nextCursor: String? = nil) -> TeraTodayCard {
      TeraTodayCard(
        id: cardID, type: .update, sourceEventID: event, sourceAddress: nil,
        authorPublicKey: author, contractID: "test.update", title: nil, content: "Synthetic post content",
        authoredAtUnixSeconds: 1, effectiveAtUnixSeconds: 1, calendarTiming: nil,
        location: "Synthetic location", priceAmount: nil, priceCurrency: nil, priceUnit: nil, quantity: nil,
        foodSummary: nil, foodPublishedAtUnixSeconds: nil, foodStatus: nil, contextRank: 1,
        inclusionReason: "fixture", media: [], lifecycle: .active, rankDigest: nil, authorProfile: nil,
        thread: thread, threadNextCursor: nextCursor, localOperationID: nil, localOperationState: nil
      )
    }
  }

  @MainActor
  private final class TeraAccessibilityFixture: ObservableObject {
    @Published var stores: TeraProductStores?
    @Published var snapshot: TeraRuntimeSnapshot?
    @Published var failure: String?
    @Published var retried = false
    @Published var hasPreparedSaveError = false
    private let client = TeraRuntimeClient.production()
    lazy var unavailableProfile = TeraMeStore(runtimeClient: .production())

    func start(cameraAccess: TeraCameraAccess) async {
      guard stores == nil, failure == nil else { return }
      do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tera-accessibility-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let publicKey = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
        let roots = try RadrootsAppleFileRoots(appIdentifier: "test.tera.accessibility", dataRoot: root,
                                               cacheRoot: root, temporaryRoot: root)
        let mobileStore = try RadrootsAppleMobileStore.prepare(roots: roots, publicKeyHex: publicKey,
                                                               protectedDataAvailability: .available)
        let configuration = TeraRuntimeLaunchConfiguration(
          applicationSupportDirectory: mobileStore.applicationSupportDirectory.path,
          publicKeyHex: publicKey,
          sourceGenerationHex: String(repeating: "04", count: 32), sourceGenerationCreatedAtUnixMilliseconds: 1_800_000_000_000,
          protectedData: .available, networkProfile: .simulator, writableRelays: ["ws://127.0.0.1:19999"], blossom: nil,
          app: .init(bundleIdentifier: "test.tera.accessibility", version: "1", buildNumber: "1", buildSHA: nil),
          signerGeneration: "accessibility-fixture", signer: TeraAccessibilitySigner(), adoptBootstrapSettings: false
        )
        let snapshot = try await client.start(configuration: configuration)
        let stores = TeraProductStores(runtimeClient: client, addMedia: TeraAccessibilityMedia(cameraAccess: cameraAccess))
        stores.configure(snapshot: snapshot)
        await stores.resume()
        if let label = ProcessInfo.processInfo.environment["TERA_IOS_UI_TEST_FORM"],
          let type = TeraAddCommandType.allCases.first(where: { $0.label == label })
        {
          stores.add.selectType(type)
        }
        self.snapshot = snapshot
        self.stores = stores
      } catch {
        if case let TeraRuntimeClientError.startup(report) = error {
          failure = "Accessibility fixture failed to start: " + report.code
        } else {
          failure = "Accessibility fixture failed to start."
        }
      }
    }

    func prepareSaveError() async {
      guard let stores, !hasPreparedSaveError else { return }
      await stores.add.importPhotos()
      await stores.add.save()
      hasPreparedSaveError = true
    }
  }

  private struct TeraAccessibilitySigner: TeraRuntimeSigner {
    func availability() async -> TeraRuntimeSignerAvailability {
      .unavailable
    }

    func sign(_: TeraRuntimeSigningRequest) async -> TeraRuntimeSigningOutcome {
      .unavailable
    }
  }

  private struct TeraAccessibilityMedia: TeraAddMediaHandling {
    let cameraAccess: TeraCameraAccess

    func support() async throws -> TeraAddMediaSupport {
      .init(library: true, camera: cameraAccess != .unavailable, cameraAccess: cameraAccess)
    }

    func importImages(limit: Int) async throws -> [TeraPreparedMedia] {
      guard limit > 0 else { return [] }
      return [.init(opaqueReference: "media:" + String(repeating: "0", count: 64), remoteURL: nil,
                    sha256: String(repeating: "0", count: 64), mediaType: "image/png", byteSize: 4,
                    width: 2, height: 2, alt: "", preparedAtUnixSeconds: 1_800_000_000)]
    }

    func captureImage() async throws -> TeraPreparedMedia {
      throw TeraComposerAcknowledgment.unconfirmed
    }

    func open(_: [TeraPreparedMedia]) async throws -> TeraOpenedMedia {
      throw TeraComposerAcknowledgment.unconfirmed
    }
  }
#endif
