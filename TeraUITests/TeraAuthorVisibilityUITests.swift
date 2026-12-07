import XCTest

@MainActor
final class TeraAuthorVisibilityUITests: XCTestCase {
  func testAuthorVisibilitySettingsReflectMuteBlockAndExplicitRestore() {
    let app = TeraAccessibilityTestApplication.launch(scenario: "author-visibility", restoring: self)
    let menu = app.buttons["tera.visibility.author"]
    XCTAssertTrue(menu.waitForExistence(timeout: 15))
    let empty = app.staticTexts["No authors are hidden on this account."]
    XCTAssertTrue(empty.waitForExistence(timeout: 5))

    for (action, status) in [("Mute author on this account", "Muted"), ("Block author on this account", "Blocked")] {
      menu.tap()
      let choice = app.buttons[action]
      XCTAssertTrue(choice.waitForExistence(timeout: 5))
      choice.tap()
      let recorded = app.staticTexts[status]
      TeraAccessibilityNavigation.scroll(app, to: recorded, requiresHit: false, test: self)
      XCTAssertEqual(recorded.label, status)
      XCTAssertFalse(empty.exists)
    }

    let restore = app.buttons["Restore author to local results"]
    TeraAccessibilityNavigation.scroll(app, to: restore, test: self)
    XCTAssertTrue(restore.isEnabled)
    restore.tap()
    TeraAccessibilityNavigation.scroll(app, to: empty, up: false, requiresHit: false, test: self)

    let reload = app.buttons["Reload visibility preferences"]
    TeraAccessibilityNavigation.scroll(app, to: reload, test: self)
    let restored = app.staticTexts["Author restored to local results."]
    XCTAssertTrue(restored.exists)
    reload.tap()
    XCTAssertTrue(restored.waitForNonExistence(timeout: 5))
    TeraAccessibilityNavigation.scroll(app, to: empty, up: false, requiresHit: false, test: self)
    XCTAssertFalse(app.buttons["Restore author to local results"].exists)
  }
}
