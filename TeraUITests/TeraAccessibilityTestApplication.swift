import XCTest

@MainActor
enum TeraAccessibilityTestApplication {
  static func launch(scenario: String, form: String = "Update", restoring test: XCTestCase) -> XCUIApplication {
    test.continueAfterFailure = false
    _ = TeraAccessibilitySettings.setSystemReduceMotion(true, restoring: test)
    let app = XCUIApplication()
    app.launchEnvironment["TERA_IOS_UI_TEST_SHELL"] = "1"
    app.launchEnvironment["TERA_IOS_UI_TEST_ACCESSIBILITY"] = scenario
    app.launchEnvironment["TERA_IOS_UI_TEST_FORM"] = form
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    app.launch()
    let root = app.otherElements["tera.test.accessibility.root"]
    XCTAssertTrue(root.waitForExistence(timeout: 5))
    let environment = XCTAttachment(string: "Observed presentation environment: \(root.value ?? "missing")")
    environment.lifetime = .keepAlways
    test.add(environment)
    XCTAssertEqual(root.value as? String, "text=accessibility5; reduceMotion=true")
    return app
  }
}
