import XCTest

@MainActor
extension XCTestCase {
    /// The same instance reuses its own library on relaunch. A new test always starts empty.
    func isolatedApp(blockedVault: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["IDEALOOM_UI_TEST_ID"] = UUID().uuidString
        if blockedVault { app.launchEnvironment["IDEALOOM_BLOCKED_VAULT"] = "1" }
        addTeardownBlock { [weak self] in
            guard let self, (self.testRun?.totalFailureCount ?? 0) > 0 else { return }
            let state = app.state
            // Querying the accessibility tree of an app that never launched
            // can introduce another XCTest failure and bury the launch issue.
            let snapshot = state == .runningForeground ? app.debugDescription : "App state: \(state)"
            let attachment = XCTAttachment(string: snapshot)
            attachment.name = "App state and accessibility hierarchy"
            attachment.lifetime = .keepAlways
            self.add(attachment)
        }
        return app
    }
}

@MainActor
final class IdeatorUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), "Missing \(element)", file: file, line: line)
        element.tap()
    }

    // Use only for visible controls. Normal taps auto-scroll offscreen rows.
    private func tapWhenHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // SwiftUI menus publish their accessibility elements before the
        // opening transition has a valid activation point on slower runners.
        guard element.waitForExistence(timeout: 30),
              element.wait(for: \.isHittable, toEqual: true, timeout: 30) else {
            XCTFail("Control never became tappable: \(element)", file: file, line: line)
            return
        }
        element.tap()
    }

    // UIKit occasionally drops SwiftUI tab identifiers after a relaunch.
    private func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let query = NSPredicate(format: "identifier == %@ OR label == %@", "tab.\(title.lowercased())", title)
        return app.tabBars.buttons.matching(query).firstMatch
    }

    private func enterIdea(_ text: String, into input: XCUIElement) {
        tap(input)
        input.typeText(text)
        // A busy simulator may still be delivering keystrokes when typeText returns.
        let entered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: input)
        wait(for: [entered], timeout: 15)
        XCTAssertEqual(input.value as? String, text)
    }

    private func addIdea(_ text: String, in app: XCUIApplication) {
        enterIdea(text, into: app.textFields["editor.input"])
        tap(app.buttons["editor.add"])
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 10))
    }

    private func launchToHome(_ app: XCUIApplication) {
        XCTContext.runActivity(named: "Launch the app and wait for the library") { _ in
            app.launch()
            XCTAssertTrue(app.buttons["home.dailyPrompt"].waitForExistence(timeout: 30),
                          "App launched but Home never became ready")
        }
    }

    func testLandscapeIdeaEntryKeepsAddButtonAboveKeyboard() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = isolatedApp()
        app.launch()
        tap(app.buttons["home.dailyPrompt"])
        addIdea("Landscape thought", in: app)
    }

    func testWidgetColdLaunchOpensDailyPrompt() throws {
        let app = isolatedApp()
        app.open(try XCTUnwrap(URL(string: "idealoom://start")))
        XCTAssertTrue(app.textFields["editor.input"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["editor.complete"].isEnabled)
    }

    func testResumeDraftCompleteOnceAndPersistHistory() {
        XCUIDevice.shared.orientation = .portrait
        let app = isolatedApp()
        launchToHome(app)
        tap(app.buttons["home.dailyPrompt"])
        addIdea("First thought", in: app)
        tap(app.buttons["editor.options"])
        tapWhenHittable(app.buttons["editor.saveDraft"])
        XCTAssertTrue(app.textFields["editor.input"].waitForNonExistence(timeout: 15),
                      "Save Draft did not dismiss the editor")

        let drafts = tab("Drafts", in: app)
        XCTAssertTrue(drafts.waitForExistence(timeout: 15), "Drafts tab missing after saving")
        // UIKit localizes the badge as "1 item" on some releases.
        XCTAssertEqual((drafts.value as? String)?.filter(\.isNumber), "1", "Draft badge after save")
        openDraftsTab(drafts, in: app)
        tap(app.buttons["drafts.row"])
        let first = app.staticTexts["editor.idea.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.label, "First thought")

        // A widget tap must not replace an editor with unsaved input.
        let input = app.textFields["editor.input"]
        enterIdea("Second thought", into: input)
        // XCUIApplication.open relaunches the app, so deliver the same URL in process.
        tap(app.buttons["editor.options"])
        tapWhenHittable(app.buttons["editor.testWidget"])
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertEqual(input.value as? String, "Second thought")
        XCTAssertEqual(first.label, "First thought")
        tap(app.buttons["editor.add"])
        tap(app.buttons["editor.complete"])
        tap(app.buttons["export.done"])
        XCTAssertTrue(app.staticTexts["drafts.empty"].waitForExistence(timeout: 15))
        XCTAssertTrue((drafts.value as? String ?? "").isEmpty)

        app.terminate()
        launchToHome(app)
        openDraftsTab(drafts, in: app)
        XCTAssertTrue(app.staticTexts["drafts.empty"].waitForExistence(timeout: 10))
        XCTAssertTrue((drafts.value as? String ?? "").isEmpty)
        tap(tab("History", in: app))
        let rows = app.buttons.matching(identifier: "history.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("First thought"))
        XCTAssertTrue(rows.firstMatch.label.contains("Second thought"))
    }

    private func openDraftsTab(_ drafts: XCUIElement, in app: XCUIApplication) {
        tapWhenHittable(drafts)
        XCTAssertTrue(app.navigationBars["Drafts"].waitForExistence(timeout: 15),
                      "Drafts tab was tapped but the Drafts screen did not open")
    }

    private func openSyncSettings(in app: XCUIApplication) -> XCUIElement {
        // The launch configuration tests can leave the device in landscape.
        XCUIDevice.shared.orientation = .portrait
        launchToHome(app)
        tapWhenHittable(tab("Settings", in: app))
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 30))
        let match = NSPredicate(format: "identifier == %@ OR label == %@", "settings.obsidian", "Obsidian Sync")
        let row = app.buttons.matching(match).firstMatch
        tapWhenHittable(row)
        let destination = app.navigationBars["Obsidian Sync"]
        // A tap during the initial Settings transition can leave the root visible.
        if !destination.waitForExistence(timeout: 10), app.navigationBars["Settings"].exists, row.isHittable {
            row.tap()
        }
        XCTAssertTrue(destination.waitForExistence(timeout: 30), "Obsidian Sync did not open")
        let switchMatch = NSPredicate(format: "identifier == %@ OR label == %@", "sync.toggle", "Sync to Obsidian Vault")
        let toggle = app.switches.matching(switchMatch).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 30), "No sync switch on the Obsidian Sync screen")
        // SwiftUI exposes the whole form row as a switch on some iOS versions.
        // Target the actual UISwitch when it is a separate accessibility child.
        let control = toggle.switches.firstMatch
        return control.exists ? control : toggle
    }

    func testCancellingFolderSelectionLeavesSyncOff() {
        let app = isolatedApp()
        let toggle = openSyncSettings(in: app)
        toggle.tap()
        tap(app.buttons["sync.cancelPicker"])
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.buttons["sync.now"].exists)
    }

    func testFailedSyncShowsWarningAndCanBeDisabled() {
        let app = isolatedApp(blockedVault: true)
        let toggle = openSyncSettings(in: app)
        tap(app.buttons["sync.now"])
        let result = app.alerts.firstMatch
        tapWhenHittable(result.buttons["OK"])
        // The warning is visible behind the result alert before dismissal finishes.
        XCTAssertTrue(result.waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["sync.warning"].waitForExistence(timeout: 10))
        tapWhenHittable(toggle)
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 20))
        // Match exactly so the destructive "Turn Off & Delete…" cannot be selected.
        let disable = NSPredicate(format: "identifier == %@ OR label == %@", "sync.disable", "Turn Off")
        tapWhenHittable(confirmation.buttons.matching(disable).firstMatch)
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.buttons["sync.now"].waitForNonExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()
        let reopened = openSyncSettings(in: app)
        XCTAssertEqual(reopened.value as? String, "0")
    }

    func testLaunchPerformance() {
        let app = isolatedApp()
        if let raw = ProcessInfo.processInfo.environment["IDEALOOM_LAUNCH_SIZE"], let size = Int(raw) {
            XCTAssertTrue([100, 1000, 10000].contains(size))
            app.launchEnvironment["IDEALOOM_FIXTURE_SIZE"] = raw
            app.launch()
            let drafts = tab("Drafts", in: app)
            XCTAssertTrue(drafts.waitForExistence(timeout: 60))
            XCTAssertEqual((drafts.value as? String)?.filter(\.isNumber), String(size / 2))
            app.launchEnvironment.removeValue(forKey: "IDEALOOM_FIXTURE_SIZE")
            print("Prepared \(size) lists for launch measurement")
        }
        // Launch signposts can be missing on a busy simulator. Time every
        // launch through the first usable Home control, excluding teardown.
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart]
        measure(metrics: [XCTClockMetric()], options: options) {
            app.terminate()
            startMeasuring()
            app.launch()
            XCTAssertTrue(app.buttons["home.dailyPrompt"].waitForExistence(timeout: 30))
        }
    }
}
