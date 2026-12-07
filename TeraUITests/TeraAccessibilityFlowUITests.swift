import XCTest

@MainActor
final class TeraAccessibilityFlowUITests: XCTestCase {
  func testSigningKeyReviewCanBeReadAndCancelled() {
    let app = TeraAccessibilityTestApplication.launch(scenario: "forms", restoring: self)
    let today = app.tabBars.buttons["Today"]
    XCTAssertTrue(today.waitForExistence(timeout: 15))
    today.tap()
    app.buttons["Account"].tap()
    let settings = app.buttons["Settings"]
    TeraAccessibilityNavigation.scroll(app, to: settings, test: self)
    settings.tap()
    let removal = app.buttons["tera.settings.identity.remove"]
    TeraAccessibilityNavigation.scroll(app, to: removal, test: self)
    removal.tap()
    let review = app.navigationBars["Remove signing key"]
    XCTAssertTrue(review.waitForExistence(timeout: 5))
    let disclosures = [
      "Local signing key",
      "This removes only this device’s signing key.",
      "Drafts, photos, settings, signed requests and receipts remain on this device.",
      "This does not erase local data.",
      "Remote deletion requests",
      "Published copies may remain with relays and other people.",
      "Key removal does not retract them.",
      "To request retraction, use Retract on each post first, then select its saved request below.",
      "Linked revisions must finish in Drafts & outbox.",
      "Saved requests could not be checked. Cancel and retry before removing the key.",
      "Before removal",
      "Selected requests are signed and saved before removal; delivery is not guaranteed.",
      "The app stops before removing the key.",
      "To open this account’s retained data or resume delivery later, you must import the same key from your own backup.",
      "Unselected unsigned work cannot be signed without that key.",
    ]
    for disclosure in disclosures {
      assertVisibleText(disclosure, in: app)
    }
    let consent = app.switches["tera.keyRemoval.consent"]
    TeraAccessibilityNavigation.scroll(app, to: consent, test: self)
    XCTAssertEqual(consent.value as? String, "0")
    let confirm = app.buttons["tera.keyRemoval.confirm"]
    TeraAccessibilityNavigation.scroll(app, to: confirm, requiresHit: false, test: self)
    XCTAssertFalse(confirm.isEnabled)
    attachScreen(app, as: "Signing-key review before consent")
    let cancel = review.buttons["Cancel"]
    XCTAssertTrue(cancel.isHittable)
    cancel.tap()
    XCTAssertTrue(review.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
  }

  func testDeniedCameraKeepsPhotoLibraryAndEditingAvailable() {
    let app = launchAdd(scenario: "denied-camera", form: "Photo update")
    assertVisibleText("Photos are uploaded to a separate public photo service.", in: app)
    assertVisibleText("Prepared photos have embedded location and camera metadata removed.", in: app)
    enter("Carrots for neighbors.", in: app.textViews["What should neighbors know?"], on: app)
    let camera = app.buttons["Camera"]
    TeraAccessibilityNavigation.scroll(app, to: camera, requiresHit: false, test: self)
    XCTAssertFalse(camera.isEnabled)
    let library = app.buttons["Photo Library"]
    TeraAccessibilityNavigation.scroll(app, to: library, up: false, test: self)
    XCTAssertTrue(library.isEnabled)
    assertVisibleText("Camera access is off. You can enable it in Settings, then check access again.", in: app)
    let settings = app.buttons["Open camera settings"]
    TeraAccessibilityNavigation.scroll(app, to: settings, test: self)
    XCTAssertTrue(settings.isEnabled)
    let recheck = app.buttons["Check camera access again"]
    TeraAccessibilityNavigation.scroll(app, to: recheck, test: self)
    recheck.tap()
    TeraAccessibilityNavigation.scroll(app, to: camera, up: false, requiresHit: false, test: self)
    XCTAssertFalse(camera.isEnabled)
    attachScreen(app, as: "Denied camera and available photo library")
  }

  func testEventLocationExplainsItsPublicScopeAndAcceptsManualText() {
    let app = launchAdd(scenario: "forms", form: "Event")
    assertVisibleText("Location text you enter is public when you submit.", in: app)
    assertVisibleText("Tera does not request your device location.", in: app)
    enter("Community garden", in: app.textFields["Public location (optional)"], on: app)
    attachScreen(app, as: "Manually entered public location")
  }

  func testReplyContinuationRemainsReachableAndUpdatesThePage() {
    let app = TeraAccessibilityTestApplication.launch(scenario: "thread-continuation", restoring: self)
    assertVisibleText("First synthetic reply", in: app)
    let more = app.buttons["tera.thread.next"]
    TeraAccessibilityNavigation.scroll(app, to: more, test: self)
    XCTAssertEqual(more.label, "More replies")
    XCTAssertGreaterThanOrEqual(more.frame.height, 44)
    more.tap()
    let nextReply = app.staticTexts["Next synthetic reply"]
    TeraAccessibilityNavigation.scroll(app, to: nextReply, up: false, requiresHit: false, test: self)
    XCTAssertEqual(nextReply.label, "Next synthetic reply")
    XCTAssertFalse(app.staticTexts["First synthetic reply"].exists)
    XCTAssertFalse(more.exists)
    attachScreen(app, as: "Final typed reply page")
  }

  private func launchAdd(scenario: String, form: String) -> XCUIApplication {
    let app = TeraAccessibilityTestApplication.launch(scenario: scenario, form: form, restoring: self)
    let add = app.tabBars.buttons["Add"]
    XCTAssertTrue(add.waitForExistence(timeout: 15))
    add.tap()
    return app
  }

  private func assertVisibleText(_ label: String, in app: XCUIApplication) {
    let text = app.staticTexts[label]
    TeraAccessibilityNavigation.scroll(app, to: text, requiresHit: false, test: self)
    XCTAssertEqual(text.label, label)
  }

  private func enter(_ value: String, in field: XCUIElement, on app: XCUIApplication) {
    TeraAccessibilityNavigation.scroll(app, to: field, test: self)
    field.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    field.typeText(value)
    app.buttons["Done"].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, value)
  }

  private func attachScreen(_ app: XCUIApplication, as name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
