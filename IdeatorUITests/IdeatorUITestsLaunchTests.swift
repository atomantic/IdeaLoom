//
//  IdeatorUITestsLaunchTests.swift
//  IdeatorUITests
//
//  Created by Adam Eivy on 8/11/25.
//

import XCTest

final class IdeatorUITestsLaunchTests: XCTestCase {

    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunch() throws {
        let app = XCUIApplication.isolated()
        app.launch()

        XCTAssertTrue(app.buttons["home.dailyPrompt"].waitForExistence(timeout: 15))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
