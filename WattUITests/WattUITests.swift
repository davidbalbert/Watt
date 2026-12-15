//
//  WattUITests.swift
//  WattUITests
//
//  Created by David Albert on 4/29/23.
//

import AppKit
import XCTest

final class WattUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testTabsSplitAndCloseThroughMenusAndKeyboard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertEqual(window.radioButtons.count, 1)
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(window.radioButtons.count, 2)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertEqual(window.radioButtons.firstMatch.value as? Int, 1)
        app.typeKey("]", modifierFlags: [.command, .shift])
        let second = window.radioButtons.element(boundBy: 1)
        XCTAssertEqual(second.value as? Int, 1)
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).rightClick()
        XCTAssertTrue(second.menuItems["Split Right"].waitForExistence(timeout: 2))
        second.menuItems["Split Right"].click()
        XCTAssertEqual(window.radioButtons.count, 3)
        XCTAssertEqual(app.windows.count, 1)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(window.radioButtons.count, 2)
        XCTAssertEqual(window.sheets.count, 0)
        let firstName = window.radioButtons.firstMatch.label
        for _ in 0..<8 { app.typeKey("t", modifierFlags: .command) }
        let overflow = window.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "All Tabs")).firstMatch
        XCTAssertTrue(overflow.exists)
        overflow.click()
        app.menuItems[firstName].click()
        let selected = window.radioButtons[firstName]
        XCTAssertEqual(selected.value as? Int, 1)
        XCTAssertTrue(selected.isHittable)
        for _ in 0..<9 { app.typeKey("w", modifierFlags: .command) }
        XCTAssertEqual(window.radioButtons.count, 1)
        XCTAssertTrue(overflow.exists)
        app.typeKey("w", modifierFlags: [.command, .shift])
        XCTAssertFalse(window.exists)
    }

    @MainActor
    func testEditedDocumentPromptsOnlyForLastViewAndCanCancel() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        app.typeText("An unsaved document\n")
        let tab = window.radioButtons.firstMatch
        tab.rightClick()
        tab.menuItems["Split Down"].click()
        XCTAssertEqual(window.radioButtons.count, 2)
        app.typeText("Both splits share this edit\n")
        window.radioButtons.firstMatch.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Both splits share this edit\nAn unsaved document\n")
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeText("An edit from the original pane\n")
        window.radioButtons.element(boundBy: 1).click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Both splits share this edit\nAn unsaved document\nAn edit from the original pane\n")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(window.radioButtons.count, 1)
        XCTAssertEqual(window.sheets.count, 0)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.sheets.firstMatch.waitForExistence(timeout: 3))
        window.sheets.buttons["Cancel"].click()
        XCTAssertEqual(window.radioButtons.count, 1)
        app.typeKey("w", modifierFlags: [.command, .shift])
        XCTAssertTrue(window.sheets.firstMatch.waitForExistence(timeout: 3))
        window.sheets.buttons["Delete"].click()
        XCTAssertFalse(window.exists)
    }

    @MainActor
    func testLeadingCloseControlClosesHoveredTab() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let firstName = window.radioButtons.firstMatch.label
        app.typeKey("t", modifierFlags: .command)
        let first = window.radioButtons[firstName]
        let second = window.radioButtons.element(boundBy: 1)
        XCTAssertLessThan(first.frame.midX, second.frame.midX)
        first.hover()
        let close = first.buttons["Close Tab"]
        XCTAssertTrue(close.waitForExistence(timeout: 2))
        XCTAssertLessThan(close.frame.midX, first.frame.midX)
        close.click()
        XCTAssertEqual(window.radioButtons.count, 1)
        app.typeKey("w", modifierFlags: [.command, .shift])
        app.terminate()
    }

    @MainActor
    func testTabStripMirrorsInRightToLeftApplication() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(ar)",
                               "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let tabs = window.radioButtons
        let first = tabs[tabs.firstMatch.label]
        for _ in 0..<2 { app.typeKey("t", modifierFlags: .command) }
        let second = tabs[tabs.element(boundBy: 1).label]
        let third = tabs[tabs.element(boundBy: 2).label]
        let overflow = window.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "All Tabs")).firstMatch
        XCTAssertGreaterThan(first.frame.midX, second.frame.midX)
        XCTAssertGreaterThan(second.frame.midX, third.frame.midX)
        XCTAssertLessThan(overflow.frame.midX, window.frame.midX)
        first.hover()
        let close = first.buttons["Close Tab"]
        XCTAssertTrue(close.waitForExistence(timeout: 2))
        XCTAssertGreaterThan(close.frame.midX, first.frame.midX)

        for _ in 0..<12 { app.typeKey("t", modifierFlags: .command) }
        XCTAssertFalse(first.isHittable)
        overflow.click()
        app.menuItems[first.label].click()
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(first.value as? Int, 1)
        // Keep the pointer fixed after the leading tab scrolls out of view.
        let scrollPoint = window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: first.frame.midX - window.frame.minX, dy: first.frame.midY - window.frame.minY))
        scrollPoint.scroll(byDeltaX: 60, deltaY: 0)
        XCTAssertFalse(first.isHittable)
        scrollPoint.scroll(byDeltaX: -60, deltaY: 0)
        XCTAssertTrue(first.isHittable)

        first.hover()
        first.buttons["Close Tab"].click()
        XCTAssertFalse(first.exists)
        app.terminate()
    }

    @MainActor
    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}
