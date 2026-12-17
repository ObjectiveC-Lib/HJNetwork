//
//  ExtensionUITests.swift
//  HJNetworkDemoUITests
//
//  Runs every extension and checks the result on the screen. Both examples use this file. Needs no internet access.
//

import XCTest

final class ExtensionUITests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws {
        continueAfterFailure = false
        await MainActor.run {
            app = XCUIApplication()
            open()
        }
    }

    @MainActor
    private func open() {
        app.launch()
        guard !app.buttons["自定义扩展"].waitForExistence(timeout: 3) else { return }
        // The Swift example has a page for it, at the end of the list
        let page = app.buttons["自定义扩展、操作扩展、小组件、通知扩展"]
        for _ in 0..<5 where !page.exists || !page.isHittable { app.swipeUp() }
        page.tap()
        XCTAssertTrue(app.buttons["自定义扩展"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func expect(_ text: String, seconds: Double = 60) {
        // The log is a text view in one example. In the other it is a list, which has only the lines on the screen.
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
        let limit = Date.now.addingTimeInterval(seconds)
        while !line.waitForExistence(timeout: 2), Date.now < limit { app.swipeUp() }
        XCTAssertTrue(line.exists, "Missing: \(text) In: \(app.debugDescription)")
    }

    @MainActor
    private func expectResults(of name: String) {
        expect("\(name)读到 App 的缓存：是")
        expect("\(name)重试成功：第 3 次")
        expect("\(name)上传成功：4 片")
        expect("App 读到\(name)更新的缓存：是")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testCustomExtension() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Needs iOS 26") }
        app.buttons["自定义扩展"].tap()
        expectResults(of: "自定义扩展")
    }

    @MainActor
    func testAction() {
        let action = app.descendants(matching: .any)["HJNetwork 扩展"].firstMatch
        app.buttons["操作扩展"].tap()
        for _ in 0..<3 where !action.waitForExistence(timeout: 10) {
            // An iPhone can hide the actions until the sheet is expanded
            let more = app.staticTexts.matching(NSPredicate(format: "label IN {'查看更多', 'View More'}")).firstMatch
            if more.exists {
                more.tap()
                continue
            }
            // In a simulator the sheet stays empty at times
            app.otherElements["PopoverDismissRegion"].firstMatch.tap()
            app.buttons["操作扩展"].tap()
        }
        XCTAssertTrue(action.exists, app.debugDescription)
        for _ in 0..<5 where !action.isHittable { app.swipeUp() }
        action.tap()
        expectResults(of: "操作扩展")
    }

    @MainActor
    func testWidget() {
        app.buttons["小组件"].tap()
        let missing = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '请先把小组件放到主屏幕' OR value CONTAINS '请先把小组件放到主屏幕'")).firstMatch
        if missing.waitForExistence(timeout: 10) {
            addWidget()
            open()
            app.buttons["小组件"].tap()
        }
        expectResults(of: "小组件")
    }

    @MainActor
    private func addWidget() {
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.press(forDuration: 2)
        tapInSpringboard("编辑", "Edit")
        tapInSpringboard("添加小组件", "Add Widget")
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), springboard.debugDescription)
        search.tap()
        search.typeText("HJNetwork")
        // In the gallery, not the icon of the app behind it
        let result = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType != %d AND label CONTAINS 'HJNetworkDemo'", XCUIElement.ElementType.icon.rawValue)).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), springboard.debugDescription)
        result.tap()
        tapInSpringboard("添加小组件", " 添加小组件", "Add Widget", " Add Widget")
        tapInSpringboard("完成", "Done")
    }

    /// The first of these buttons, which are named in the language of the device.
    @MainActor
    private func tapInSpringboard(_ names: String...) {
        let button = springboard.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), springboard.debugDescription)
        button.tap()
    }

    /// Only in a simulator, where the app runs the code of the extension. On a device it takes a push.
    @MainActor
    func testNotification() throws {
        #if targetEnvironment(simulator)
        app.buttons["通知扩展"].tap()
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'允许', 'Allow'}")).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        expectResults(of: "通知扩展")
        #else
        throw XCTSkip("Needs a push")
        #endif
    }
}
