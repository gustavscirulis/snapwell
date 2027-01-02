import XCTest
#if os(iOS)
import UIKit
#endif

@MainActor
final class SnapwellUITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        #if os(macOS)
        // Other workspaces can have builds with the same automation bundle ID.
        // Use the target application configured by this test run.
        app = XCUIApplication()
        #else
        app = XCUIApplication(bundleIdentifier: "co.snapwell.automation")
        #endif
    }

    @MainActor override func tearDown() async throws {
        #if os(macOS)
        let window = app.windows.firstMatch
        let screenshot = window.exists ? window.screenshot() : app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        #else
        let attachment = XCTAttachment(screenshot: app.screenshot())
        #endif
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if testRun?.hasSucceeded == false {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Accessibility hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        app.terminate()
    }

    private func launch(_ fixture: String, extraArguments: [String] = []) {
        app.launchArguments = ["--snapwell-test-id", UUID().uuidString, "--snapwell-fixture", fixture]
        if fixture == "shuffle" { app.launchArguments += ["--snapwell-shuffle-seed", "1"] }
        app.launchArguments += extraArguments
        app.launch()
        app.activate()
        #if os(macOS)
        // Open a fresh scene explicitly instead of relying on automatic launch
        // or saved windows from the preceding app process.
        let fileMenu = app.menuBars.menuBarItems["File"]
        XCTAssertTrue(fileMenu.waitForExistence(timeout: 30))
        fileMenu.click()
        let openLibrary = app.menuItems["Open Test Library"]
        XCTAssertTrue(openLibrary.waitForExistence(timeout: 30), "The configured Automation build must provide its library command")
        openLibrary.click()
        #endif
        XCTAssertTrue(app.staticTexts["automation-count"].waitForExistence(timeout: 30), "Library must mount")
    }

    private func media(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "media-" + id).firstMatch
    }

    private func waitForCount(_ count: Int) {
        waitForText(String(count), identifier: "automation-count")
    }

    private func waitForAnalysis(_ count: Int) {
        waitForText(String(count), identifier: "automation-analyzed")
    }

    private func waitForText(_ text: String, identifier: String) {
        let element = app.staticTexts[identifier]
        #if os(macOS)
        let predicate = NSPredicate(format: "value == %@", text)
        #else
        let predicate = NSPredicate(format: "label == %@", text)
        #endif
        let expected = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 30), .completed, "Expected \(identifier) to equal \(text)")
    }

    private func waitForLabel(_ label: String, element: XCUIElement) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expected = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 30), .completed, "Expected label to become \(label)")
    }

    #if os(macOS)
    private func rightClickCenter(of element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 30))
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    }
    #endif

    func testEmptyLibraryCanImportImage() {
        launch("empty")
        waitForCount(0)
        #if os(macOS)
        app.buttons["automation-import"].click()
        #else
        app.buttons["automation-import"].tap()
        #endif
        waitForCount(1)
        waitForAnalysis(1)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'media-'")).firstMatch.waitForExistence(timeout: 30))
    }

    func testAddingAnImageAgainOffersToRemoveTheNewOne() {
        launch("empty")
        waitForCount(0)
        let add = app.buttons["automation-import"]
        let removeNew = app.buttons["duplicate-remove-new"]
        #if os(macOS)
        add.click()
        waitForCount(1)
        add.click()
        waitForCount(2)
        XCTAssertTrue(removeNew.waitForExistence(timeout: 30))
        removeNew.click()
        #else
        add.tap()
        waitForCount(1)
        add.tap()
        waitForCount(2)
        XCTAssertTrue(removeNew.waitForExistence(timeout: 30))
        removeNew.tap()
        #endif
        waitForCount(1)
        XCTAssertFalse(removeNew.exists)
    }

    #if os(iOS)
    func testMissingLibraryShowsRecoveryAndRetriesAfterFolderReturns() {
        launch("library", extraArguments: ["--snapwell-test-library-recovery", "1"])
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        waitForCount(2)

        let moveFolder = app.buttons["automation-move-library"]
        moveFolder.tap()
        XCUIDevice.shared.press(.home)
        app.activate()

        let unavailable = app.staticTexts["Snapwell can’t access your library"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 30))
        waitForCount(2)
        let retry = app.buttons["Try Again"]
        retry.tap()
        XCTAssertTrue(unavailable.exists)

        moveFolder.tap()
        retry.tap()
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        XCTAssertFalse(unavailable.exists)
        waitForCount(2)
    }
    #endif

    func testEmptyLibraryCanImportVideo() {
        launch("empty")
        waitForCount(0)
        #if os(macOS)
        app.buttons["automation-import-video"].click()
        #else
        app.buttons["automation-import-video"].tap()
        #endif
        waitForCount(1)
        waitForAnalysis(1)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'media-'")).firstMatch.waitForExistence(timeout: 30))
    }

    func testExistingGIFPlayback() throws {
        launch("gif")
        let card = media("fixture-orange")
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        #if os(macOS)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        try assertGIFPlays(in: card)
        media("fixture-blue").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertEqual(try hasOrangeCenter(card), true)
        #else
        card.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 30))
        try assertGIFPlays(in: app)
        #endif
    }

    private func assertGIFPlays(in element: XCUIElement) throws {
        let deadline = Date().addingTimeInterval(8)
        var sawBlue = false
        repeat {
            if let orange = try hasOrangeCenter(element) {
                if sawBlue && orange { return }
                if !orange { sawBlue = true }
            }
        } while Date() < deadline
        XCTFail("Expected the orange poster to turn blue and loop back to orange")
    }

    private func hasOrangeCenter(_ element: XCUIElement) throws -> Bool? {
        let screenshot = element.screenshot().image
        #if os(macOS)
        let image = try XCTUnwrap(screenshot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let image = try XCTUnwrap(screenshot.cgImage)
        #endif
        let center = CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cropping(to: center))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        if rgb[0] > 200 && rgb[2] < 80 { return true }
        if rgb[2] > 200 && rgb[0] < 80 { return false }
        return nil
    }

    func testThumbnailOpensAndClosesDetail() {
        launch("library")
        let thumbnail = media("fixture-orange")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        #if os(macOS)
        clickMacMedia(thumbnail)
        let close = app.buttons["Back"]
        #else
        thumbnail.tap()
        let close = app.buttons["Close"]
        #endif
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        #if os(macOS)
        close.click()
        #else
        close.tap()
        #endif
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        #if os(macOS)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 30), .completed)
        clickMacMedia(thumbnail)
        XCTAssertTrue(close.waitForExistence(timeout: 30), "The grid must remain usable after closing detail")
        close.click()
        #else
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: thumbnail)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 30), .completed)
        #endif
    }

    #if os(macOS)
    func testFullscreenMetadataRemainsUsableWhenBrowsingAndReopening() {
        launch("library")
        clickMacMedia(media("fixture-orange"))
        let close = app.buttons["Back"]
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        assertMacMetadataIsBelowViewport()
        scrollToMacMetadata(expectedTitle: "Orange inspiration")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Dimensions")).firstMatch.isHittable)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "PNG")).firstMatch.isHittable)
        attachMacWindow("Metadata after scrolling")

        // Returning to the panel must leave all content available.
        app.scrollViews["detail-scroll"].scroll(byDeltaX: 0, deltaY: 900)
        scrollToMacMetadata(expectedTitle: "Orange inspiration")

        // Browse in either direction: fixture ordering is not part of this test.
        // The title changes after the navigation animation, so an immediate read
        // can still return Orange and send a second key during the transition.
        app.typeKey(.rightArrow, modifierFlags: [])
        if !waitForMacMetadataTitle("Blue architecture", timeout: 2) {
            app.typeKey(.leftArrow, modifierFlags: [])
        }
        XCTAssertTrue(waitForMacMetadataTitle("Blue architecture", timeout: 30),
                      "Destination metadata must mount before scrolling")
        scrollToMacMetadata(expectedTitle: "Blue architecture")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Dimensions")).firstMatch.isHittable)
        attachMacWindow("Metadata after browsing")
        close.click()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 30), .completed)

        clickMacMedia(media("fixture-orange"))
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        assertMacMetadataIsBelowViewport()
        scrollToMacMetadata(expectedTitle: "Orange inspiration")
        let pattern = app.buttons["Pattern: Fixture"]
        XCTAssertTrue(pattern.isHittable)
        pattern.click()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: close
        )], timeout: 30), .completed)
        XCTAssertEqual((app.searchFields.firstMatch.value as? String), "Fixture")
    }

    private func assertMacMetadataIsBelowViewport() {
        let scroll = app.scrollViews["detail-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 30))
        let title = app.staticTexts["detail-metadata-title"]
        XCTAssertTrue(title.exists)
        XCTAssertGreaterThanOrEqual(title.frame.minY, scroll.frame.maxY)
    }

    private func waitForMacMetadataTitle(_ expectedTitle: String, timeout: TimeInterval) -> Bool {
        let title = app.staticTexts["detail-metadata-title"]
        let matching = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            title.exists && (title.value as? String)?.hasPrefix(expectedTitle) == true
        }, object: nil)
        return XCTWaiter.wait(for: [matching], timeout: timeout) == .completed
    }

    private func scrollToMacMetadata(expectedTitle: String, file: StaticString = #filePath, line: UInt = #line) {
        let scroll = app.scrollViews["detail-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 30), file: file, line: line)
        scroll.scroll(byDeltaX: 0, deltaY: -650)
        let title = app.staticTexts["detail-metadata-title"]
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            title.exists && title.isHittable && (title.value as? String)?.hasPrefix(expectedTitle) == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 30), .completed, file: file, line: line)
        XCTAssertTrue(app.buttons["Pattern: Fixture"].isHittable, file: file, line: line)
    }

    private func attachMacWindow(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    #endif

    func testSearchFindsMatchingMedia() {
        launch("library")
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        #if os(macOS)
        app.typeKey("f", modifierFlags: .command)
        #else
        if #available(iOS 26, *) { selectTab("Search") }
        #endif
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        search.typeText("Orange")
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: media("fixture-blue"))
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 30), .completed)
    }

    func testTrashAndRestoreWhereSupported() {
        launch("library")
        let thumbnail = media("fixture-orange")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        #if os(macOS)
        clickMacMedia(thumbnail, rightClick: true)
        clickVisibleMenuItem("Delete")
        #else
        thumbnail.press(forDuration: 1)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 30))
        delete.tap()
        let confirmation = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 30))
        confirmation.tap()
        #endif
        waitForCount(1)
        #if os(macOS)
        app.typeKey("z", modifierFlags: .command)
        #else
        app.buttons["undo-delete"].tap()
        #endif
        waitForCount(2)
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
    }

    #if os(macOS)
    func testUndoWhileTypingLeavesTheLibraryAlone() {
        launch("library")
        let thumbnail = media("fixture-orange")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        clickMacMedia(thumbnail, rightClick: true)
        clickVisibleMenuItem("Delete")
        waitForCount(1)

        app.typeKey("f", modifierFlags: .command)
        app.typeText("blue")
        app.typeKey("z", modifierFlags: .command)
        app.typeKey(.delete, modifierFlags: .command)
        // An undone deletion would show up well within this time.
        Thread.sleep(forTimeInterval: 2)
        waitForCount(1)
    }

    func testSidebarClickClosesAnOpenItem() {
        launch("library")
        // The sidebar starts hidden, and a new Space shows it.
        createAutomationSpace()
        let back = app.buttons["Back"]
        let all = app.descendants(matching: .any).matching(identifier: "sidebar-all").firstMatch
        let space = app.descendants(matching: .any).matching(identifier: "space-row-fixture-space").firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 30), "The sidebar must show All")
        XCTAssertTrue(space.waitForExistence(timeout: 30), "The sidebar must show the Space")
        clickCenter(of: all)
        XCTAssertTrue(app.windows["All media"].waitForExistence(timeout: 30))

        // All is already selected, then another Space, then that Space again, then All.
        for (row, title) in [(all, "All media"), (space, "Inspiration"), (space, "Inspiration"), (all, "All media")] {
            clickMacMedia(media("fixture-orange"))
            XCTAssertTrue(back.waitForExistence(timeout: 30))
            XCTAssertTrue(app.windows["Orange inspiration"].waitForExistence(timeout: 30))
            clickCenter(of: row)
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: back)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 30), .completed, "Clicking \(title) must close the item")
            XCTAssertTrue(app.windows[title].waitForExistence(timeout: 30))
        }
    }

    private func clickCenter(of element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    func testFindFocusesSearchFromAnOpenItem() {
        launch("library")
        let thumbnail = media("fixture-orange")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        clickMacMedia(thumbnail)
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 30))
        assertFindTypesIntoSearch("blue")
    }

    func testFindFocusesSearchAgainAfterOpeningAResult() {
        launch("library")
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        assertFindTypesIntoSearch("orange")
        clickMacMedia(media("fixture-orange"))
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 30))
        // Find selects the previous search, so typing replaces it.
        assertFindTypesIntoSearch("blue")
    }

    private func assertFindTypesIntoSearch(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        app.typeKey("f", modifierFlags: .command)
        app.typeText(text)
        let search = app.searchFields.firstMatch
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            search.value as? String == text
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 10), .completed,
                       "Search contains \(String(describing: search.value))", file: file, line: line)
    }
    #endif

    func testSpaceCanBeCreated() {
        launch("library")
        createAutomationSpace()
    }

    #if os(macOS)
    func testSpaceIconCanBeSuggestedAndManuallyChanged() {
        launch("library")
        app.typeKey("n", modifierFlags: .command)
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Travel")
        field.typeText("\r")

        let travel = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Travel"))
            .firstMatch
        XCTAssertTrue(travel.waitForExistence(timeout: 30))

        rightClickCenter(of: travel)
        clickVisibleMenuItem("Change Icon…")
        let currentIcon = app.descendants(matching: .any)
            .matching(identifier: "current-space-icon")
            .firstMatch
        XCTAssertTrue(currentIcon.waitForExistence(timeout: 30))
        waitForLabel("Current icon: airplane", element: currentIcon)
        let star = app.buttons["space-icon-star"]
        XCTAssertTrue(star.waitForExistence(timeout: 30))
        star.click()

        rightClickCenter(of: travel)
        clickVisibleMenuItem("Change Icon…")
        XCTAssertTrue(currentIcon.waitForExistence(timeout: 30))
        waitForLabel("Current icon: star", element: currentIcon)
        let search = app.textFields["space-icon-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.click()
        search.typeText("bolt")
        let useExact = app.buttons["use-exact-space-icon"]
        XCTAssertTrue(useExact.waitForExistence(timeout: 30))
        useExact.click()

        rightClickCenter(of: travel)
        clickVisibleMenuItem("Change Icon…")
        XCTAssertTrue(currentIcon.waitForExistence(timeout: 30))
        waitForLabel("Current icon: bolt", element: currentIcon)
        app.typeKey(.escape, modifierFlags: [])

        rightClickCenter(of: travel)
        clickVisibleMenuItem("Rename")
        let rename = app.textFields.firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 30))
        rename.click()
        rename.typeKey("a", modifierFlags: .command)
        rename.typeText("Work")
        rename.typeText("\r")
        let work = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Work"))
            .firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 30))
        rightClickCenter(of: work)
        clickVisibleMenuItem("Change Icon…")
        XCTAssertTrue(currentIcon.waitForExistence(timeout: 30))
        waitForLabel("Current icon: bolt", element: currentIcon)
    }
    #endif

    private func configureFourColumnGrid() -> CGFloat {
        launch("grid")
        waitForCount(18)
        openGridSettings()
        chooseGridColumns(2)
        captureGridScreenshot("Grid settings — two columns selected")
        closeGridSettings()
        let wide = firstMediaWidth()
        XCTAssertGreaterThan(wide, 0)

        openGridSettings()
        chooseGridColumns(4)
        captureGridScreenshot("Grid settings — four columns selected")
        closeGridSettings()
        waitForMediaWidth(lessThan: wide * 0.75)
        #if os(macOS)
        let spacing: CGFloat = 16
        #else
        let spacing: CGFloat = 8
        #endif
        let narrow = (wide - spacing) / 2
        waitForMediaWidth(approximately: narrow)
        captureGridScreenshot("Four-column library")
        return narrow
    }

    func testGridColumnsApplyToLibraryAndSearch() {
        let narrow = configureFourColumnGrid()
        #if os(macOS)
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields.firstMatch
        #else
        if #available(iOS 26, *) { selectTab("Search") }
        let search = app.searchFields.firstMatch
        #endif
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        search.typeText("image")
        waitForMediaWidth(approximately: narrow)
        captureGridScreenshot("Four-column search")
    }

    func testAppearanceModesApplyAndPersistInSettings() {
        launch("library")
        waitForCount(2)
        openGridSettings()
        assertAppearanceSelected("auto")

        chooseAppearance("light")
        captureGridScreenshot("Light appearance Settings")
        closeGridSettings()
        captureGridScreenshot("Light appearance library")

        openGridSettings()
        assertAppearanceSelected("light")
        chooseAppearance("dark")
        captureGridScreenshot("Dark appearance Settings")
        closeGridSettings()
        captureGridScreenshot("Dark appearance library")

        openGridSettings()
        assertAppearanceSelected("dark")
        chooseAppearance("auto")
        closeGridSettings()
    }

    private let chronologicalIDs = ["fixture-video", "fixture-green", "fixture-orange", "fixture-blue"]
    private let shuffledIDs = ["fixture-orange", "fixture-video", "fixture-blue", "fixture-green"]

    func testShuffleAppliesToLibrarySpacesAndDetailAndRestoresDateOrder() {
        launch("shuffle")
        waitForCount(4)
        waitForMediaOrder(chronologicalIDs)
        openGridSettings()
        assertShuffleEnabled(false)
        setShuffleEnabled(true)
        assertShuffleEnabled(true)
        captureGridScreenshot("Shuffle enabled in Settings")
        closeGridSettings()
        waitForMediaOrder(shuffledIDs)
        captureGridScreenshot("Shuffled library")

        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("Spaces")
        app.staticTexts["Inspiration"].tap()
        #endif
        waitForMediaOrder(shuffledIDs)
        captureGridScreenshot("Shuffled Space")
        let blue = media("fixture-blue")
        #if os(macOS)
        clickMacMedia(blue)
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.windows["Blue architecture"].waitForExistence(timeout: 30))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(app.windows["Green inspiration"].waitForExistence(timeout: 30))
        app.buttons["Back"].click()
        #else
        blue.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.navigationBars["Blue architecture"].waitForExistence(timeout: 30))
        app.swipeLeft()
        XCTAssertTrue(app.navigationBars["Green inspiration"].waitForExistence(timeout: 30))
        app.buttons["Close"].tap()
        #endif

        #if os(macOS)
        app.typeKey("1", modifierFlags: .command)
        #else
        selectTab("All")
        #endif
        waitForMediaOrder(shuffledIDs)
        openGridSettings()
        assertShuffleEnabled(true)
        setShuffleEnabled(false)
        assertShuffleEnabled(false)
        closeGridSettings()
        waitForMediaOrder(chronologicalIDs)
        captureGridScreenshot("Newest-first library restored")

        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("Spaces")
        #endif
        waitForMediaOrder(chronologicalIDs)
    }

    func testShufflePreservesSearchOrder() {
        launch("shuffle")
        openGridSettings()
        setShuffleEnabled(true)
        closeGridSettings()
        waitForMediaOrder(shuffledIDs)
        #if os(macOS)
        app.typeKey("f", modifierFlags: .command)
        #else
        if #available(iOS 26, *) {
            selectTab("Search")
            // The empty dedicated search view retains chronological order.
            waitForMediaOrder(chronologicalIDs)
        }
        #endif
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        search.typeText("image")
        waitForMediaOrder(["fixture-green", "fixture-orange", "fixture-blue"])
        XCTAssertFalse(media("fixture-video").exists)
        captureGridScreenshot("Search retains date order with shuffle enabled")
        #if os(macOS)
        search.typeKey("a", modifierFlags: .command)
        search.typeText("video")
        #else
        if let clear = search.buttons.allElementsBoundByIndex.first { clear.tap() }
        else { search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5)) }
        search.typeText("video")
        #endif
        waitForMediaOrder(["fixture-video"])
        XCTAssertFalse(media("fixture-orange").exists)
    }

    #if os(macOS)
    func testShuffleChangeKeepsOpenDetailSelected() {
        launch("shuffle")
        openGridSettings()
        setShuffleEnabled(true)
        closeGridSettings()
        waitForMediaOrder(shuffledIDs)
        clickMacMedia(media("fixture-blue"))
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.windows["Blue architecture"].waitForExistence(timeout: 30))
        openGridSettings()
        setShuffleEnabled(false)
        closeGridSettings()
        XCTAssertTrue(app.windows["Blue architecture"].waitForExistence(timeout: 30))
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(app.windows["Orange inspiration"].waitForExistence(timeout: 30))
    }
    #endif

    private var shuffleToggle: XCUIElement {
        #if os(macOS)
        app.descendants(matching: .any).matching(identifier: "library-shuffle-toggle").firstMatch
        #else
        app.switches["library-shuffle-toggle"]
        #endif
    }

    private func assertShuffleEnabled(_ enabled: Bool) {
        let toggle = shuffleToggle
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if let value = toggle.value as? NSNumber { return value.boolValue == enabled }
            return (toggle.value as? String) == (enabled ? "1" : "0")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
    }

    private func setShuffleEnabled(_ enabled: Bool) {
        assertShuffleEnabled(!enabled)
        #if os(iOS)
        // SwiftUI exposes the full row as a switch with a nested switch for
        // the actual track. The row's center can fall in the noninteractive gap.
        let track = shuffleToggle.descendants(matching: .switch).firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 30))
        track.tap()
        #else
        app.activate()
        shuffleToggle.click()
        #endif
        assertShuffleEnabled(enabled)
    }

    private func waitForMediaOrder(_ ids: [String]) {
        for id in ids { XCTAssertTrue(media(id).waitForExistence(timeout: 30)) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            let frames = ids.map { (id: $0, frame: media($0).frame) }
            guard frames.allSatisfy({ $0.frame.width > 0 && $0.frame.height > 0 }) else { return false }
            let visibleOrder = frames.sorted { a, b in
                abs(a.frame.minY - b.frame.minY) > 4 ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX
            }.map(\.id)
            return visibleOrder == ids
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed, "Expected media order: \(ids)")
    }

    func testGridColumnsApplyToSpaces() {
        let narrow = configureFourColumnGrid()
        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("Spaces")
        app.staticTexts["Inspiration"].tap()
        #endif
        waitForMediaWidth(approximately: narrow)
        captureGridScreenshot("Four-column Space")
    }

    #if os(iOS)
    func testOneColumnSettingUsesFullContentWidth() {
        launch("grid")
        openGridSettings()
        chooseGridColumns(2)
        closeGridSettings()
        let twoColumnWidth = firstMediaWidth()
        openGridSettings()
        chooseGridColumns(1)
        captureGridScreenshot("Grid settings — one column selected")
        closeGridSettings()
        waitForMediaWidth(approximately: twoColumnWidth * 2 + 8)
        openGridSettings()
        assertGridColumnsSelected(1)
        closeGridSettings()
    }

    func testGridPreferenceSurvivesRotation() {
        launch("grid")
        openGridSettings()
        chooseGridColumns(4)
        closeGridSettings()
        let portraitWidth = firstMediaWidth()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        waitForMediaWidth(differentFrom: portraitWidth)
        openGridSettings()
        assertGridColumnsSelected(4)
        captureGridScreenshot("Grid settings — landscape")
        closeGridSettings()
        XCUIDevice.shared.orientation = .portrait
        waitForMediaWidth(approximately: portraitWidth)
    }
    #endif

    #if os(macOS)
    func testSpaceCanvasMovesResizesAndRestoresItems() {
        launch("library")
        app.typeKey("2", modifierFlags: .command)
        let canvasButton = app.toolbars.radioButtons["Canvas"]
        XCTAssertTrue(canvasButton.waitForExistence(timeout: 30))
        canvasButton.click()
        XCTAssertTrue(app.descendants(matching: .any)["space-canvas"].waitForExistence(timeout: 30))

        let card = media("fixture-orange")
        waitForStillFrame(card)
        let start = card.frame
        attachMacWindow("Canvas")

        let center = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.click(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 90, dy: 130)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        let moved = card.frame
        XCTAssertGreaterThan(moved.minX, start.minX + 50)
        XCTAssertGreaterThan(moved.minY, start.minY + 90)
        attachMacWindow("Canvas after moving")

        // The corner grabber shows while the pointer is on the picture.
        let corner = card.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        corner.hover()
        attachMacWindow("Canvas with the pointer on a corner")
        corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: -120, dy: -90)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        XCTAssertLessThan(card.frame.width, moved.width - 60)
        attachMacWindow("Canvas after resizing")

        app.typeKey("z", modifierFlags: .command)
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.width, moved.width, accuracy: 3)
        app.typeKey("z", modifierFlags: .command)
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.minX, start.minX, accuracy: 3)
        XCTAssertEqual(card.frame.minY, start.minY, accuracy: 3)

        app.toolbars.buttons["Tidy Up"].click()
        waitForStillFrame(card)
        attachMacWindow("Canvas after Tidy Up")

        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 30))
        back.click()

        let gridButton = app.toolbars.radioButtons["Grid"]
        XCTAssertTrue(gridButton.waitForExistence(timeout: 30))
        gridButton.click()
        let left = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: app.descendants(matching: .any)["space-canvas"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [left], timeout: 30), .completed)
        XCTAssertTrue(card.waitForExistence(timeout: 30))
    }

    #endif

    #if os(iOS)
    func testSpaceCanvasMovesResizesAndRestoresItems() {
        launch("library")
        selectTab("Spaces")
        app.staticTexts["Inspiration"].tap()
        let canvasButton = app.navigationBars.buttons["Canvas"]
        XCTAssertTrue(canvasButton.waitForExistence(timeout: 30))
        canvasButton.tap()

        let card = media("fixture-orange")
        waitForStillFrame(card)
        captureGridScreenshot("Canvas")

        // One finger moves the canvas, also when it starts on a picture.
        let other = media("fixture-blue")
        let distance = card.frame.minY - other.frame.minY
        let beforePanning = card.frame
        let center = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -60)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        XCTAssertLessThan(card.frame.minY, beforePanning.minY - 40)
        XCTAssertEqual(card.frame.minY - other.frame.minY, distance, accuracy: 1)
        XCTAssertFalse(app.buttons["Undo"].exists)

        // Held first, the picture moves.
        let start = card.frame
        center.press(forDuration: 1.2, thenDragTo: center.withOffset(CGVector(dx: -20, dy: 110)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        let moved = card.frame
        XCTAssertGreaterThan(moved.minY, start.minY + 60)
        captureGridScreenshot("Canvas after moving")

        // The moved picture stays selected, so its corner can be dragged.
        let corner = card.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: 6, dy: 6))
        corner.press(forDuration: 0.05, thenDragTo: corner.withOffset(CGVector(dx: -60, dy: -60)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        XCTAssertLessThan(card.frame.width, moved.width - 25)
        captureGridScreenshot("Canvas after resizing")

        app.buttons["Undo"].tap()
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.width, moved.width, accuracy: 3)
        app.buttons["Undo"].tap()
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.minY, start.minY, accuracy: 3)
        app.buttons["Redo"].tap()
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.minY, moved.minY, accuracy: 3)

        // A selected picture moves without holding it.
        let beforeDragging = card.frame, otherBeforeDragging = other.frame
        center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -50)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForStillFrame(card)
        XCTAssertLessThan(card.frame.minY, beforeDragging.minY - 30)
        XCTAssertEqual(other.frame.minY, otherBeforeDragging.minY, accuracy: 1)

        app.buttons["Tidy Up"].tap()
        waitForStillFrame(card)
        captureGridScreenshot("Canvas after Tidy Up")

        // The first tap selects, and the second opens.
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        captureGridScreenshot("Canvas with a selected picture")

        // Held and let go without moving, the picture shows its menu and stays in place.
        let beforeHolding = card.frame
        card.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Redo Analysis"].waitForExistence(timeout: 10))
        captureGridScreenshot("Canvas with a menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["Redo Analysis"].waitForNonExistence(timeout: 10))
        waitForStillFrame(card)
        XCTAssertEqual(card.frame.minX, beforeHolding.minX, accuracy: 1)
        XCTAssertEqual(card.frame.minY, beforeHolding.minY, accuracy: 1)

        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        close.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 30), .completed)

        // Swiping right moves the canvas, and doesn't go back.
        for start in [0.01, 0.4] {
            let finger = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.75))
            finger.press(forDuration: 0.05, thenDragTo: finger.withOffset(CGVector(dx: 220, dy: 0)),
                         withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(app.navigationBars.buttons["Grid"].isHittable)
        }
        captureGridScreenshot("Canvas after swiping right")

        app.navigationBars.buttons["Grid"].tap()
        XCTAssertTrue(app.navigationBars.buttons["Canvas"].waitForExistence(timeout: 30))
        waitForStillFrame(card)
        captureGridScreenshot("Back in the grid")

        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.75))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 300, dy: 0)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.navigationBars.buttons["Canvas"].waitForNonExistence(timeout: 10))
    }
    #endif

    /// Waits until springs have come to rest.
    private func waitForStillFrame(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 30))
        var previous = CGRect.null
        for _ in 0..<40 {
            let frame = element.frame
            if frame == previous { return }
            previous = frame
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Expected \(element.identifier) to come to rest")
    }

    #if os(macOS)
    func testMacZoomUpdatesTheSettingsSelection() {
        launch("grid")
        openGridSettings()
        chooseGridColumns(4)
        app.typeKey("+", modifierFlags: .command)
        assertGridColumnsSelected(3)
        app.typeKey("-", modifierFlags: .command)
        assertGridColumnsSelected(4)
        chooseGridColumns(2)
        app.typeKey("+", modifierFlags: .command)
        assertGridColumnsSelected(2)
        chooseGridColumns(8)
        app.typeKey("-", modifierFlags: .command)
        assertGridColumnsSelected(8)
        closeGridSettings()
    }
    #endif

    private func waitForMediaWidth(differentFrom width: CGFloat) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            firstGridMedia.exists && firstGridMedia.frame.width > 0 && abs(firstGridMedia.frame.width - width) > 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
    }

    private var firstGridMedia: XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'media-'")).firstMatch
    }

    private func firstMediaWidth() -> CGFloat {
        XCTAssertTrue(firstGridMedia.waitForExistence(timeout: 30))
        return firstGridMedia.frame.width
    }

    private func waitForMediaWidth(lessThan width: CGFloat) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            firstGridMedia.exists && firstGridMedia.frame.width > 0 && firstGridMedia.frame.width < width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
    }

    private func waitForMediaWidth(approximately width: CGFloat) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            firstGridMedia.exists && abs(firstGridMedia.frame.width - width) < 2
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 30)
        XCTAssertEqual(
            result, .completed,
            "Expected width \(width), found \(firstGridMedia.exists ? firstGridMedia.frame.width : 0)"
        )
    }

    private func openGridSettings() {
        #if os(macOS)
        app.activate()
        app.typeKey(",", modifierFlags: .command)
        let general = app.buttons["General"]
        if general.waitForExistence(timeout: 3) { general.click() }
        #else
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        #endif
        XCTAssertTrue(app.sliders["grid-columns-slider"].waitForExistence(timeout: 30))
    }

    private func appearanceOption(_ rawValue: String) -> XCUIElement {
        app.descendants(matching: .any)["appearance-mode-\(rawValue)"]
    }

    private func chooseAppearance(_ rawValue: String) {
        #if os(macOS)
        let option = appearanceOption(rawValue)
        XCTAssertTrue(option.waitForExistence(timeout: 30))
        app.activate()
        option.click()
        #else
        let picker = app.descendants(matching: .any)["appearance-mode-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        picker.tap()
        let label = appearanceLabel(rawValue)
        let option = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 30))
        option.tap()
        #endif
        assertAppearanceSelected(rawValue)
    }

    private func assertAppearanceSelected(_ rawValue: String) {
        #if os(macOS)
        let option = appearanceOption(rawValue)
        XCTAssertTrue(option.waitForExistence(timeout: 30))
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in option.isSelected },
            object: nil
        )
        #else
        let picker = app.descendants(matching: .any)["appearance-mode-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        let label = appearanceLabel(rawValue)
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in picker.value as? String == label },
            object: nil
        )
        #endif
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 30), .completed)
    }

    private func appearanceLabel(_ rawValue: String) -> String {
        switch rawValue {
        case "light": "Light"
        case "dark": "Dark"
        default: "System"
        }
    }

    private func chooseGridColumns(_ count: Int) {
        let slider = app.sliders["grid-columns-slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 30))
        #if os(macOS)
        let minimum = 2
        let maximum = 8
        #else
        let minimum = 1
        let maximum = UIDevice.current.userInterfaceIdiom == .pad ? 8 : 4
        #endif
        // Adjusting is best effort: on a busy machine the drag can stop a step short.
        for _ in 0..<3 {
            slider.adjust(toNormalizedSliderPosition: CGFloat(count - minimum) / CGFloat(maximum - minimum))
            if waitForGridColumns(count, timeout: 4) { break }
        }
        assertGridColumnsSelected(count)
        #if os(macOS)
        app.activate()
        #endif
    }

    private func assertGridColumnsSelected(_ count: Int) {
        XCTAssertTrue(waitForGridColumns(count, timeout: 30), "Expected \(count) grid columns")
    }

    private func waitForGridColumns(_ count: Int, timeout: TimeInterval) -> Bool {
        let slider = app.sliders["grid-columns-slider"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // NSSlider exposes its numeric AX value; iOS exposes the spoken description.
            if let value = slider.value as? NSNumber { return value.doubleValue == Double(count) }
            guard let value = slider.value as? String else { return false }
            return Double(value) == Double(count) || value == (count == 1 ? "1 column" : "\(count) columns")
        }, object: nil)
        return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
    }

    private func closeGridSettings() {
        #if os(macOS)
        app.activate()
        app.typeKey("w", modifierFlags: .command)
        #else
        app.buttons["Done"].tap()
        #endif
    }

    private func captureGridScreenshot(_ title: String) {
        #if os(macOS)
        let screenshot = app.windows.firstMatch.screenshot()
        #else
        let screenshot = app.screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func createAutomationSpace() {
        #if os(macOS)
        app.typeKey("n", modifierFlags: .command)
        #else
        selectTab("Spaces")
        let create = app.buttons["create-space"]
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        create.tap()
        #endif
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        #endif
        field.typeText("Automation space")
        #if os(macOS)
        field.typeText("\r")
        #else
        app.alerts.buttons["Create"].tap()
        #endif
        XCTAssertTrue(app.staticTexts["Automation space"].waitForExistence(timeout: 30))
    }

    func testSpaceAssignmentFiltersTheSpaceLibrary() {
        launch("library")
        createAutomationSpace()
        #if os(macOS)
        app.typeKey("1", modifierFlags: .command)
        #else
        selectTab("All")
        #endif
        let thumbnail = media("fixture-orange")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
        #if os(macOS)
        clickMacMedia(thumbnail, rightClick: true)
        clickVisibleMenuItem("Update Spaces")
        clickVisibleMenuItem("Automation space")
        app.typeKey("3", modifierFlags: .command)
        #else
        // The All tab's grid can exist before its transition accepts gestures.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: thumbnail)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        thumbnail.press(forDuration: 1)
        // Find the submenu by its accessible label without assuming a button type.
        let update = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "Update Spaces", "Update Spaces"))
            .firstMatch
        XCTAssertTrue(update.waitForExistence(timeout: 30))
        update.tap()
        let space = app.buttons["Automation space"]
        XCTAssertTrue(space.waitForExistence(timeout: 30))
        space.tap()
        selectTab("Spaces")
        app.staticTexts["Automation space"].tap()
        #endif
        XCTAssertTrue(media("fixture-orange").waitForExistence(timeout: 30))
        let excluded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: media("fixture-blue"))
        XCTAssertEqual(XCTWaiter.wait(for: [excluded], timeout: 30), .completed)
    }

    #if os(iOS)
    private func selectTab(_ title: String) {
        let button = app.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 30), "Expected the \(title) tab button")
        button.tap()
    }
    #else
    private func clickMacMedia(_ item: XCUIElement, rightClick: Bool = false) {
        XCTAssertTrue(item.waitForExistence(timeout: 30))
        let frame = item.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertGreaterThan(frame.height, 0)
        XCTAssertTrue(window.contains(frame), "Media must be fully inside the app window before clicking: \(frame)")
        let attachment = XCTAttachment(string: "Media: \(item.identifier)\nFrame: \(frame)\nClick: \(center)\nWindow: \(window)")
        attachment.name = "Media click target"
        attachment.lifetime = .keepAlways
        add(attachment)
        // These cards contain an AppKit drag overlay and can lack an XCTest AX hit point.
        // Send a real mouse event to the visible card's center and assert its outcome.
        let point = item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if rightClick { point.rightClick() } else { point.click() }
    }

    private func clickVisibleMenuItem(_ title: String) {
        let matches = app.menuItems.matching(identifier: title)
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            matches.allElementsBoundByIndex.contains(where: \.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 30), .completed, "Expected a visible \(title) menu item")
        let item = matches.allElementsBoundByIndex.first(where: \.isHittable)
        XCTAssertNotNil(item)
        item?.click()
    }
    #endif

}
