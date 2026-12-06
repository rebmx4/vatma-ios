import XCTest
import UIKit

final class BrowserSmokeTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // Keep the Russian desktop separate from the unit-test host's saved regional layout.
        app.launchArguments = ["-atma.ui.loopback.port", "28917", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "--atma-ui-diagnostics"]
        app.launch()
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func testDesktopQuickAccessExpandsWithoutDismissingKeyboard() {
        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        address.tap()

        let keyboard = app.keyboards.firstMatch
        let expand = button(["Развернуть", "Show more"])
        let collapse = button(["Свернуть", "Show less"])
        let secondRow = button(["Открыть ВКонтакте", "Open VK", "Open ВКонтакте"])
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(secondRow.isHittable)

        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5))
        XCTAssertTrue(secondRow.isHittable)
        XCTAssertTrue(keyboard.exists)

        collapse.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
    }

    @MainActor
    func testHomeSettingsBlankTabWebsiteAndRelaunch() async throws {
        let websiteName = "Тестовый сайт ATMA"
        let headingText = "Страница сохранённого сайта"
        let document = """
        <!doctype html><html lang="ru"><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(websiteName)</title><meta property="og:site_name" content="\(websiteName)">
        </head><body><h1>\(headingText)</h1></body></html>
        """
        let server = try BrowserRenderingFixtureServer(resources: ["/": Data(document.utf8)])
        defer { server.stop() }
        let root = try await server.start()
        let siteNames = [websiteName, try XCTUnwrap(root.host)]
        try checkBrowser(websiteURL: root.absoluteString, siteNames: siteNames, headingText: headingText)
    }

    private func checkBrowser(websiteURL: String, siteNames: [String], headingText: String) throws {
        let home = button(["Рабочий стол", "Home"])
        let desktopMenu = button(["Меню браузера", "Browser menu"])
        let startupBeginning = Date()
        let homeReadyWithinDeadline = desktopMenu.waitForExistence(timeout: 20)
        if !homeReadyWithinDeadline {
            screenshot("startup-at-20-seconds")
            let initialHierarchy = XCTAttachment(string: app.debugDescription)
            initialHierarchy.name = "startup-at-20-seconds-hierarchy"
            initialHierarchy.lifetime = .keepAlways
            add(initialHierarchy)
            let remainingObservation = max(0, 60 - Date().timeIntervalSince(startupBeginning))
            let appearedDuringObservation = desktopMenu.waitForExistence(timeout: remainingObservation)
            print("Startup diagnostic: initial20s=false, appearedLater=\(appearedDuringObservation), elapsed=\(Date().timeIntervalSince(startupBeginning))")
            screenshot("startup-late-observation")
            let finalHierarchy = XCTAttachment(string: app.debugDescription)
            finalHierarchy.name = "startup-late-observation-hierarchy"
            finalHierarchy.lifetime = .keepAlways
            add(finalHierarchy)
        }
        XCTAssertTrue(homeReadyWithinDeadline, "Bundled native browser UI must load within 20 seconds")
        let desktopShortcut = button(["Открыть ВКонтакте", "Open ВКонтакте"])
        XCTAssertTrue(desktopShortcut.waitForExistence(timeout: 10), "First launch must show the saved website desktop")
        XCTAssertTrue(desktopShortcut.isHittable)
        screenshot("home")
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "home-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        XCTAssertTrue(desktopMenu.isHittable, "Home controls must be visible and usable")
        XCTAssertTrue(app.webViews.matching(identifier: "atma.ui").firstMatch.exists)
        XCTAssertEqual(siteRenderers.count, 0, "First home launch must not allocate a site renderer")

        let settings = button(["Настройки", "Settings"])
        desktopMenu.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let close = button(["Закрыть", "Close"])
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Settings panel must open")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Настройки", "Settings"])).firstMatch.exists)
        screenshot("settings")
        close.tap()

        let newTab = button(["Новая вкладка", "New tab"])
        desktopMenu.tap()
        XCTAssertTrue(newTab.waitForExistence(timeout: 5))
        newTab.tap()
        var address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        let value = address.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == address.placeholderValue, "A new tab must have an empty address")
        XCTAssertEqual(siteRenderers.count, 0, "A blank tab must not allocate a site renderer")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Opening a blank tab keeps the keyboard closed")
        XCTAssertTrue(button(["Рабочий стол", "Home"]).isHittable)
        screenshot("blank-tab")

        var go = button(["Перейти", "Go"])
        try focusAddressIfNeeded()
        assertAddressControlsAboveKeyboard()
        rotate(.landscapeLeft, landscape: true)
        try focusAddressIfNeeded()
        assertAddressControlsAboveKeyboard()
        screenshot("blank-tab-landscape-keyboard")
        rotate(.portrait, landscape: false)
        address = app.textFields.firstMatch
        go = button(["Перейти", "Go"])
        try focusAddressIfNeeded()
        assertAddressControlsAboveKeyboard()
        address.typeText(websiteURL)
        var observedAddress: String?
        let enteredAddress = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? self.app.snapshot() else { return false }
            observedAddress = self.snapshots(in: snapshot).first { $0.elementType == .textField }?.value as? String
            return observedAddress == websiteURL
        }, object: nil)
        let entryResult = XCTWaiter.wait(for: [enteredAddress], timeout: 20)
        if entryResult != .completed {
            print("Address input mismatch: expected=\(websiteURL), observed=\(String(describing: observedAddress))")
            screenshot("typed-address-mismatch")
        }
        XCTAssertEqual(entryResult, .completed,
                       "Typing must produce the exact website URL; observed: \(String(describing: observedAddress))")
        go = button(["Перейти", "Go"])
        go.tap()
        assertKeyboardDismissed()
        let site = siteRenderers.firstMatch
        XCTAssertTrue(site.waitForExistence(timeout: 5), "Navigation must create an identified site renderer")
        let originalSiteID = site.identifier
        let heading = site.staticTexts[headingText]
        XCTAssertTrue(heading.waitForExistence(timeout: 20), "The independent site renderer must load the test page")
        screenshot("website")
        assertReducedToolbarGeometry()
        XCTAssertTrue(address.isHittable, "The compact browser must retain its address field")
        XCTAssertFalse(button(["Выбрать устройство"]).exists)

        address.tap()
        assertAddressControlsAboveKeyboard()
        screenshot("website-keyboard")
        go.tap()
        assertKeyboardDismissed()
        XCTAssertTrue(heading.waitForExistence(timeout: 60))

        let pin = button(siteNames.map { "Добавить \($0) на рабочий стол" })
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        let pinReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in pin.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [pinReady], timeout: 10), .completed, "Quick-add waits for the current document to finish loading")
        pin.tap()
        XCTAssertTrue(button(siteNames.map { "\($0) уже на рабочем столе" }).waitForExistence(timeout: 20))
        home.tap()
        let shortcut = button(siteNames.map { "Открыть \($0)" })
        let shortcutReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in shortcut.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shortcutReady], timeout: 10), .completed)
        shortcut.tap()
        let compactReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.textFields.firstMatch.isHittable && home.isHittable
                && !self.button(["Выбрать устройство"]).isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [compactReady], timeout: 10), .completed,
                       "Tapping a saved app must enter its compact website view")
        address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertTrue(address.isHittable, "Saved apps always retain their compact address bar")
        XCTAssertTrue(home.isHittable)
        XCTAssertFalse(button(["Выбрать устройство"]).isHittable)
        XCTAssertFalse(button(["Развернуть панель приложения", "Свернуть панель приложения"]).exists)
        let shortcutSite = siteRenderers.matching(NSPredicate(format: "identifier != %@", originalSiteID)).firstMatch
        let shortcutOpened = shortcutSite.waitForExistence(timeout: 10)
        let shortcutHeading = shortcutSite.staticTexts[headingText]
        let shortcutLoaded = shortcutOpened && shortcutHeading.waitForExistence(timeout: 20)
        if !shortcutLoaded {
            screenshot("shortcut-page-load-failure")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "shortcut-page-load-failure-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(shortcutOpened, "A saved shortcut must have its own site renderer")
        XCTAssertTrue(shortcutLoaded, "The shortcut's renderer must load the saved page")
        XCTAssertTrue(shortcutHeading.isHittable, "The shortcut's page must be visible")
        assertChromeAtPhysicalBottom()
        screenshot("web-app-compact")
        address.tap()
        assertAddressControlsAboveKeyboard()
        button(["Перейти", "Go"]).tap()
        assertKeyboardDismissed()
        XCTAssertTrue(address.isHittable)
        XCTAssertTrue(home.isHittable)
        home.tap()

        app.terminate()
        app.launchArguments.removeAll { $0 == "--atma-ui-diagnostics" }
        app.launch()
        XCTAssertTrue(desktopMenu.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts[headingText].exists, "Relaunch must return to the desktop")
        XCTAssertEqual(siteRenderers.count, 0, "Restored tabs must remain lazy on home launch")
        screenshot("relaunched-home")
    }

    private var siteRenderers: XCUIElementQuery {
        app.webViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "atma.site."))
    }

    private func assertReducedToolbarGeometry() {
        var observedHeight: CGFloat = 0
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? self.app.snapshot(),
                  let ui = self.snapshots(in: snapshot).first(where: { $0.elementType == .webView && $0.identifier == "atma.ui" }) else { return false }
            observedHeight = ui.frame.height
            return abs(observedHeight - 128) < 2 || abs(observedHeight - 140) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                       "The standard toolbar must use 128pt plus any transparent animation overhang; observed: \(observedHeight)")
    }

    private func assertAddressControlsAboveKeyboard() {
        var lastObservation = "Not evaluated"
        let visible = NSPredicate { _, _ in
            do {
                // Read bundled WebKit frames from one accessibility snapshot. Separate
                // firstMatch attribute requests returned zero frames after iPad
                // rotation while the full hierarchy and recording were correct.
                let snapshot = try self.app.snapshot()
                let elements = self.snapshots(in: snapshot)
                guard let windowBounds = self.mainWindowBounds(in: elements) else {
                    lastObservation = "Main window absent from snapshot"
                    return false
                }
                let keyboard = self.app.keyboards.firstMatch
                guard keyboard.exists,
                      let ui = elements.first(where: { $0.elementType == .webView && $0.identifier == "atma.ui" }) else {
                    lastObservation = "Keyboard or bundled UI absent from snapshot"
                    return false
                }
                let controls = self.snapshots(in: ui)
                guard let address = controls.first(where: { $0.elementType == .textField }),
                      let go = controls.first(where: { $0.elementType == .button && ["Перейти", "Go"].contains($0.label) }) else {
                    lastObservation = "Address or Go absent from bundled UI snapshot"
                    return false
                }
                // System input windows can retain a differently oriented frame
                // in an application snapshot. Element queries normalize their
                // coordinates to the current interface orientation.
                let keyboardFrame = keyboard.frame
                guard self.hasVisibleFrame(keyboardFrame, in: windowBounds) else {
                    lastObservation = "Visible keyboard frame unavailable: \(keyboardFrame)"
                    return false
                }
                let accessoryFrame = self.app.toolbars.matching(identifier: "Toolbar").allElementsBoundByIndex
                    .map(\.frame).first { self.hasVisibleFrame($0, in: windowBounds) }
                let bounds = ui.frame
                let keyboardTop = min(keyboardFrame.minY, accessoryFrame?.minY ?? keyboardFrame.minY)
                let bottom = min(bounds.maxY, keyboardTop)
                let frames = [address.frame, go.frame]
                let hittable = [self.app.textFields.firstMatch.isHittable, self.button(["Перейти", "Go"]).isHittable]
                let gap = bottom - address.frame.maxY
                let homeVisible = controls.contains {
                    $0.elementType == .button && ($0.label == "Home" || $0.label.hasPrefix("Рабочий стол"))
                        && $0.frame.width > 0 && $0.frame.height > 0
                }
                lastObservation = "UI=\(bounds), keyboard=\(keyboardFrame), accessory=\(String(describing: accessoryFrame)), keyboardTop=\(keyboardTop), frames=\(frames), gap=\(gap), homeVisible=\(homeVisible), hittable=\(hittable)"
                return frames.allSatisfy { frame in
                    frame.width > 0 && frame.height > 0 && frame.minY >= bounds.minY && frame.maxY <= bottom
                        && frame.minX >= bounds.minX && frame.maxX <= bounds.maxX
                } && gap >= 0 && gap <= 24 && !homeVisible && hittable.allSatisfy { $0 }
            } catch {
                lastObservation = "Accessibility snapshot failed: \(error)"
                return false
            }
        }
        let ready = XCTNSPredicateExpectation(predicate: visible, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 20)
        if result != .completed {
            print("Address/keyboard check failed: \(lastObservation)")
            screenshot("address-keyboard-failure")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "address-keyboard-failure-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(result, .completed,
                       "Address input must sit immediately above the keyboard without browser navigation: \(lastObservation)")
    }

    private func focusAddressIfNeeded() throws {
        let snapshot = try app.snapshot()
        let elements = snapshots(in: snapshot)
        let windowBounds = try XCTUnwrap(mainWindowBounds(in: elements), "Application must have a visible main window")
        let focused = elements.first { $0.elementType == .textField }?.hasFocus == true
        let keyboardVisible = elements.contains { $0.elementType == .keyboard && hasVisibleFrame($0.frame, in: windowBounds) }
        // Tapping an already focused WebKit input opens the system edit menu,
        // which blocks hit testing. Rotation needs a tap only if focus was lost.
        if !focused || !keyboardVisible { app.textFields.firstMatch.tap() }
    }

    private func mainWindowBounds(in elements: [any XCUIElementSnapshot]) -> CGRect? {
        // The application snapshot itself may have no frame. Its main window
        // supplies screen-space bounds for the keyboard and accessory windows.
        elements.first { $0.elementType == .window && $0.frame.width > 0 && $0.frame.height > 0 }?.frame
    }

    private func hasVisibleFrame(_ frame: CGRect, in bounds: CGRect) -> Bool {
        frame.width > 0 && frame.height > 0 && frame.intersects(bounds)
    }

    private func snapshots(in root: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [root] + root.children.flatMap { snapshots(in: $0) }
    }

    private func rotate(_ orientation: UIDeviceOrientation, landscape: Bool) {
        XCUIDevice.shared.orientation = orientation
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            landscape ? self.app.frame.width > self.app.frame.height : self.app.frame.height > self.app.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed, "The app must support this device orientation")
    }

    private func assertChromeAtPhysicalBottom() {
        var observation = "Not evaluated"
        let atBottom = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let snapshot = try? self.app.snapshot() else { return false }
            let elements = self.snapshots(in: snapshot)
            guard let window = self.mainWindowBounds(in: elements),
                  let ui = elements.first(where: { $0.elementType == .webView && $0.identifier == "atma.ui" }) else { return false }
            let controls = self.snapshots(in: ui)
            guard let bottomButton = controls.first(where: { $0.elementType == .button && ["Рабочий стол", "Home", "Развернуть панель приложения"].contains($0.label) && $0.frame.width > 0 && $0.frame.height > 0 }) else { return false }
            let distance = window.maxY - bottomButton.frame.midY
            observation = "window=\(window), ui=\(ui.frame), bottomButton=\(bottomButton.frame), distance=\(distance)"
            return abs(window.maxY - ui.frame.maxY) < 2 && distance > 0 && distance < 80
        }, object: nil)
        let result = XCTWaiter.wait(for: [atBottom], timeout: 5)
        if result != .completed {
            print("Closed-keyboard chrome is raised: \(observation)")
            screenshot("closed-keyboard-bottom-failure")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "closed-keyboard-bottom-hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        }
        XCTAssertEqual(result, .completed, "Closed-keyboard chrome must reach the physical window bottom: \(observation)")
    }

    private func assertKeyboardDismissed() {
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed,
                       "Submitting an address must dismiss the keyboard")
        assertChromeAtPhysicalBottom()
    }

    private func button(_ labels: [String]) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
