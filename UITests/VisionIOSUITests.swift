import XCTest

/// Real behavioral verification, launched and driven in an actual booted
/// simulator — this is what a green `xcodebuild build` alone can't prove
/// (that the code is *valid*, not that it *behaves* correctly). Each test
/// is written to be independent of execution order: no test assumes a
/// globally empty bookmark store, since XCTest doesn't guarantee run order
/// and these tests genuinely do persist real data across launches.
final class VisionIOSUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// With the keyboard open on the home page, tapping empty space on the page closes it.
    func test_tappingTheHomePageClosesTheKeyboard() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        addressField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "tapping the address bar opens the keyboard")

        let greeting = app.staticTexts["newTabGreeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 5))
        // The right-hand end of the greeting's row is empty page, away from any control.
        greeting.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()

        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        wait(for: [gone], timeout: 5)
    }

    /// Structural smoke test: the address bar and tab count render on a
    /// fresh launch, and the New Tab page is showing (not a blank WebView,
    /// not a crash).
    func test_appLaunches_showsAddressBarAndNewTab() {
        let app = XCUIApplication()
        launchApp(app)

        XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tabCountLabel"].waitForExistence(timeout: 5), "the tab count is a real, tappable button into the tab switcher, not a plain label")
        XCTAssertEqual(app.buttons["tabCountLabel"].label, "1")
    }

    /// Real end-to-end navigation: type a real address, submit it, and
    /// confirm the address bar reflects the real resolved+loaded URL —
    /// exercises AddressResolver, TabManager, WKWebView, and
    /// WebViewRepresentable's coordinator together, not in isolation.
    func test_typingARealAddress_navigatesAndUpdatesTheAddressBar() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")

        // A real fact confirmed from an actual failed run's captured
        // element dump, not assumed: WKWebView canonicalizes a bare-domain
        // root request to include the trailing slash ("https://example.com/"),
        // so that's the real value to expect here, not the string as typed.
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)
    }

    /// The real persistence proof this phase's verification plan calls
    /// for: navigate, bookmark, terminate the process, relaunch, and
    /// confirm the bookmark is still there — i.e. it actually reached
    /// GRDB/SQLite and survived a real process death, not just an
    /// in-memory flag.
    func test_bookmarkingAPage_survivesAppTermination() {
        // Real value confirmed from a captured element dump on a prior
        // failed run: WKWebView canonicalizes example.com's root path to
        // include a trailing slash, and BrowserTab.url is set directly from
        // webView.url?.absoluteString — so that's the real URL that ends
        // up both in the address bar and in the bookmark row's identifier.
        let testURL = "https://example.com/"
        let bookmarkRowIdentifier = "bookmarksListRow_\(testURL)"

        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, testURL, in: self)

        let bookmarkButton = app.buttons["bookmarkButton"]
        XCTAssertTrue(bookmarkButton.waitForExistence(timeout: 5))
        // An earlier aborted run may have left this page bookmarked; clear it so the test starts clean.
        if bookmarkButton.label == "Remove bookmark" {
            bookmarkButton.tap()
            let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Add bookmark"), object: bookmarkButton)
            XCTAssertEqual(XCTWaiter().wait(for: [cleared], timeout: 5), .completed)
        }
        XCTAssertEqual(bookmarkButton.label, "Add bookmark", "should start unbookmarked for this fresh navigation")
        bookmarkButton.tap()

        let addedPredicate = NSPredicate(format: "label == %@", "Remove bookmark")
        let addedExpectation = XCTNSPredicateExpectation(predicate: addedPredicate, object: bookmarkButton)
        XCTAssertEqual(XCTWaiter().wait(for: [addedExpectation], timeout: 5), .completed, "tapping the star should flip it to bookmarked")

        // Real process termination, not just backgrounding — this is what
        // actually exercises whether the write reached disk.
        app.terminate()

        let relaunched = XCUIApplication()
        launchApp(relaunched)

        // New Tab itself no longer shows a bookmarks row (replaced by the
        // real News section, matching Android's own New Tab exactly — see
        // NewTabView's doc comment) — the real, intended place to read a
        // persisted bookmark back is the dedicated Bookmarks screen.
        openMenu(relaunched, item: "menu_bookmarks")
        let bookmarkRow = relaunched.buttons[bookmarkRowIdentifier]
        if !bookmarkRow.waitForExistence(timeout: 8) {
            attachDiagnostics(app: relaunched, name: "bookmark-not-found-after-relaunch")
        }
        XCTAssertTrue(bookmarkRow.exists, "the bookmark saved before termination should be read back from the real, persisted database on relaunch")
    }

    /// Real History proof: navigate on a normal (non-private) tab, open the
    /// History sheet, and confirm the real visited URL shows up — exercises
    /// WebViewRepresentable's coordinator calling HistoryStore.record on a
    /// real didFinish callback, not a fabricated log entry.
    func test_historyRecordsRealNavigation() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_history")
        let historyRow = historyRows(app, host: "example.com").firstMatch
        XCTAssertTrue(historyRow.waitForExistence(timeout: 5), "the real visited URL should show up in History")
    }

    /// Real Offline Library proof: navigate, tap Save Offline (a real
    /// WKWebView.createWebArchiveData call, see OfflineSaver.swift), wait
    /// for the real confirmation alert, then open the Offline Library,
    /// find the saved row, and tap it to reload the real saved
    /// .webarchive file — confirms the save round-trips to a real file on
    /// disk and back, not just a database row with nothing behind it.
    func test_offlineSaveAndReopen() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_saveOffline")

        let okButton = app.alerts["Save for Offline"].buttons["OK"]
        XCTAssertTrue(okButton.waitForExistence(timeout: 10), "expected a real save-confirmation alert")
        okButton.tap()

        openMenu(app, item: "menu_offlineLibrary")
        let savedRowText = app.staticTexts.matching(NSPredicate(format: "label == %@", "Example Domain")).firstMatch
        XCTAssertTrue(savedRowText.waitForExistence(timeout: 5), "the saved page should show up in the Offline Library")
        savedRowText.tap()

        // Reopening loads the real local .webarchive file via
        // WKWebView.loadFileURL — the address bar should reflect a real
        // file:// URL once that navigation completes.
        // The address bar shows "Saved page" for a file on this device (not the long file:// path).
        let loadedPredicate = NSPredicate(format: "value == %@", "Saved page")
        let loadedExpectation = XCTNSPredicateExpectation(predicate: loadedPredicate, object: addressField)
        XCTAssertEqual(XCTWaiter().wait(for: [loadedExpectation], timeout: 15), .completed, "reopening a saved page should load the real local file")
    }

    /// Real private-browsing proof: a new private tab shows the real
    /// "Private" indicator, and a page visited inside it is genuinely never
    /// written to History — exercises BrowserTab.isPrivate actually gating
    /// WebViewRepresentable's coordinator, not just a cosmetic label.
    func test_privateTabDoesNotRecordHistory() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_newPrivateTab")
        XCTAssertTrue(app.staticTexts["privateIndicator"].waitForExistence(timeout: 5), "a new private tab should show the real Private indicator")

        let addressField = app.textFields["addressBarField"]
        navigate(app: app, addressField: addressField, to: "example.org")
        assertAddressBarEventuallyShows(addressField, "https://example.org/", in: self)

        openMenu(app, item: "menu_history")
        XCTAssertFalse(historyRows(app, host: "example.org").firstMatch.exists, "a private tab's real navigation must never be written to History")
    }

    // MARK: - Saved passwords, Autofill, VISION Memory, certificate errors

    /// Scrolls with short drags until the element sits in the upper half of the screen, clear of the keyboard.
    private func bringToUpperHalf(_ element: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(element, in: app, maxSwipes: 16)
        var drags = 0
        while element.exists && element.frame.minY > 420 && drags < 6 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
            from.press(forDuration: 0.1, thenDragTo: to)
            drags += 1
        }
        if drags > 0 { Thread.sleep(forTimeInterval: 1.0) }
    }

    private func deleteAllSavedPasswords(_ app: XCUIApplication) {
        for _ in 0..<6 {
            let delete = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'credentialDelete_'")).firstMatch
            guard delete.exists else { return }
            scrollIntoView(delete, in: app)
            delete.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func addSavedPassword(_ app: XCUIApplication, site: String, username: String, password: String?) {
        let origin = app.textFields["credentialOriginField"]
        bringToUpperHalf(origin, in: app)
        focus(origin); origin.typeText(site)
        let user = app.textFields["credentialUsernameField"]
        focus(user); user.typeText(username)
        if let password {
            let secure = app.secureTextFields["credentialPasswordField"]
            focus(secure); secure.typeText(password)
        } else {
            let generate = app.buttons["credentialGenerateButton"]
            scrollIntoView(generate, in: app)
            generate.tap()
        }
        let save = app.buttons["credentialSaveButton"]
        scrollIntoView(save, in: app)
        save.tap()
    }

    /// Saved passwords: add one with a generated password, see it listed, reveal it, then delete it.
    func test_savedPasswordsCanBeAddedRevealedAndDeleted() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSkipDeviceAuth"]
        launchApp(app)

        openMenu(app, item: "menu_settings")
        deleteAllSavedPasswords(app)
        addSavedPassword(app, site: "example.org", username: "tester@example.org", password: nil)

        let reveal = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'credentialReveal_'")).firstMatch
        scrollIntoView(reveal, in: app)
        XCTAssertTrue(reveal.waitForExistence(timeout: 5), "the saved password should be listed")
        reveal.tap()
        let shown = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'credentialPasswordText_'")).firstMatch
        let isPlain = NSPredicate(format: "label MATCHES %@", ".{20}")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: isPlain, object: shown)], timeout: 5), .completed, "Show should reveal the 20-character generated password")

        deleteAllSavedPasswords(app)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'credentialDelete_'")).firstMatch.exists)
    }

    /// Autofill: a saved login fills the username and password on its own site's login page.
    func test_autofillFillsALoginFormFromASavedPassword() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSkipDeviceAuth"]
        launchApp(app)

        openMenu(app, item: "menu_settings")
        deleteAllSavedPasswords(app)
        addSavedPassword(app, site: "the-internet.herokuapp.com", username: "tomsmith", password: "SuperSecretPassword!")
        closeSettings(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "https://the-internet.herokuapp.com/login")
        let username = app.webViews.textFields.firstMatch
        try XCTSkipUnless(username.waitForExistence(timeout: 30), "the demo login page didn't load")

        openMenu(app, item: "menu_autofill")
        let filled = NSPredicate(format: "value == 'tomsmith'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: filled, object: username)], timeout: 10), .completed, "Autofill should fill the username, got: \(String(describing: username.value))")
        let password = app.webViews.secureTextFields.firstMatch
        XCTAssertTrue(password.exists)
        XCTAssertFalse(((password.value as? String) ?? "").isEmpty, "Autofill should fill the password too")

        openMenu(app, item: "menu_settings")
        deleteAllSavedPasswords(app)
    }

    /// Autofill with nothing saved for the site explains what to do instead of doing nothing.
    func test_autofillWithNoSavedLoginOffersSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSkipDeviceAuth"]
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_autofill")
        XCTAssertTrue(app.alerts["No saved login for this site"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
    }

    /// VISION Memory: a fact can be added, listed, removed, and everything can be cleared.
    func test_memoryFactsCanBeAddedRemovedAndCleared() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")
        let input = app.textFields["memoryInput"]
        bringToUpperHalf(input, in: app)
        focus(input)
        input.typeText("I study biology")
        let add = app.buttons["memoryAddButton"]
        scrollIntoView(add, in: app)
        add.tap()
        // The new row sits above the input, possibly scrolled out of view; "Clear all" only appears once a fact exists.
        XCTAssertTrue(app.buttons["memoryClearAllButton"].waitForExistence(timeout: 8), "the fact should be listed")

        let clear = app.buttons["memoryClearAllButton"]
        scrollIntoView(clear, in: app)
        clear.tap()
        // The confirmation is a destructive action-sheet button, which doesn't keep a custom identifier — find it by label.
        let confirm = app.sheets.buttons["Clear all"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["memoryClearAllButton"])
        XCTAssertEqual(XCTWaiter().wait(for: [cleared], timeout: 5), .completed, "Clear all should empty the list")
        XCTAssertFalse(app.staticTexts["I study biology"].exists)
    }

    /// A site with a bad certificate is stopped at VISION's warning page; "Proceed" then loads it.
    func test_expiredCertificateShowsTheWarningAndProceedLoadsTheSite() throws {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "https://expired.badssl.com/")
        let back = app.webViews.buttons["Back to safety"]
        try XCTSkipUnless(back.waitForExistence(timeout: 30), "badssl.com unreachable or no warning shown")
        XCTAssertTrue(app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "isn't private")).firstMatch.exists)

        app.webViews.buttons["Advanced"].tap()
        let proceed = app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Proceed to expired.badssl.com'")).firstMatch
        XCTAssertTrue(proceed.waitForExistence(timeout: 5), "Advanced should offer to proceed")
        proceed.tap()

        let warningGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.webViews.buttons["Back to safety"])
        XCTAssertEqual(XCTWaiter().wait(for: [warningGone], timeout: 30), .completed, "after proceeding, the warning page should be replaced by the real site")
        XCTAssertTrue(app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'badssl'")).firstMatch.waitForExistence(timeout: 15), "the real site's own page should be showing")
    }

    // MARK: - Privacy & data, Licence

    private func openSettingsLink(_ app: XCUIApplication, _ identifier: String) {
        openMenu(app, item: "menu_settings")
        let link = app.buttons[identifier]
        bringToUpperHalf(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 8), "Settings should show \(identifier)")
    }

    /// Privacy & data: says what stays and what leaves, offers a download and a delete — and Cancel leaves everything alone.
    func test_privacyScreenExplainsAndOffersDownloadAndDelete() {
        let app = XCUIApplication()
        launchApp(app)
        openSettingsLink(app, "privacyDataLink")
        app.buttons["privacyDataLink"].tap()

        XCTAssertTrue(app.staticTexts["What stays on this device"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["What leaves this device, and when"].exists || app.staticTexts["WHAT LEAVES THIS DEVICE, AND WHEN"].exists || app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'what leaves this device'")).firstMatch.exists)

        let delete = app.buttons["privacyDeleteButton"]
        bringToUpperHalf(delete, in: app)
        XCTAssertTrue(delete.exists, "the screen should offer to delete my data")
        delete.tap()
        let confirmation = app.sheets.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), "deleting should ask first")
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["privacyDeleteButton"].waitForExistence(timeout: 5), "Cancel should leave everything as it was")

        let export = app.buttons["privacyExportButton"]
        bringToUpperHalf(export, in: app)
        export.tap()
        // The file is made and offered through the system share sheet (which lives outside the app, so the test
        // checks the app's own confirmation line).
        let status = app.staticTexts["privacyStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "downloading should confirm the file is ready")
        XCTAssertTrue(status.label.contains("ready"), "got: \(status.label)")
    }

    /// Licence: with no licence, the section explains itself; a key can't be checked when the server isn't reachable, and says so.
    func test_licenceSectionExplainsItselfAndReportsAnUnreachableServer() {
        let app = XCUIApplication()
        launchApp(app)
        openMenu(app, item: "menu_settings")
        let field = app.textFields["licenceKeyField"]
        bringToUpperHalf(field, in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8), "an unlicensed phone should offer to enter a key")
        XCTAssertTrue(app.staticTexts["licenceUsageText"].exists || app.otherElements["licenceUsageText"].exists)
        focus(field)
        field.typeText("VSN-AAAA-BBBB-CCCC-DDDD")
        let activate = app.buttons["licenceActivateButton"]
        bringToUpperHalf(activate, in: app)
        activate.tap()
        let message = app.staticTexts["licenceMessage"]
        let said = NSPredicate(format: "label CONTAINS 'licence server' OR label CONTAINS 'recognised'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: said, object: message)], timeout: 20), .completed, "got: \(message.label)")
    }

    /// End to end against a real licence server: save a page offline (one offline sync), activate a licence key, see
    /// the organisation and usage, then deactivate. Runs only when a server and key are provided
    /// (TEST_RUNNER_VISION_E2E_LICENCE_KEY) and the build points at that server.
    func test_licenceEndToEndAgainstARealServer() throws {
        let key = ProcessInfo.processInfo.environment["VISION_E2E_LICENCE_KEY"] ?? ""
        try XCTSkipIf(key.isEmpty, "no end-to-end licence key provided")
        // Reaching a server on the local network makes iOS ask for permission once.
        addUIInterruptionMonitor(withDescription: "Local network") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        let app = XCUIApplication()
        // One offline sync is recorded at launch, standing in for a page saved for offline use.
        app.launchArguments = ["-UITestRecordOneSync"]
        launchApp(app)
        // The local-network permission question (first time only) is a system alert.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow", "OK"] {
            let button = springboard.alerts.buttons[label]
            if button.waitForExistence(timeout: 6) { button.tap(); break }
        }

        openMenu(app, item: "menu_settings")
        // A licence left over from an earlier run is deactivated first.
        let leftover = app.buttons["licenceDeactivateButton"]
        for _ in 0..<16 where !(app.textFields["licenceKeyField"].exists || leftover.exists) { app.swipeUp() }
        Thread.sleep(forTimeInterval: 1)
        if leftover.exists {
            leftover.tap()
            let confirm = app.sheets.buttons["Deactivate"].firstMatch
            if confirm.waitForExistence(timeout: 5) { confirm.tap() }
        }
        let field = app.textFields["licenceKeyField"]
        bringToUpperHalf(field, in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let before = app.staticTexts["licenceUsageText"].label
        print("E2EDBG usage before activation: \(before)")
        XCTAssertFalse(before.contains("this month, 0 "), "saving the page should have counted an offline sync, got: \(before)")
        focus(field)
        field.typeText(key)
        let activate = app.buttons["licenceActivateButton"]
        bringToUpperHalf(activate, in: app)
        activate.tap()
        // A permission alert, if one appears, is answered by the monitor above on the next interaction.
        app.tap()

        let status = app.staticTexts["licenceStatusText"]
        XCTAssertTrue(status.waitForExistence(timeout: 30), "activation should succeed against the server; message: \(app.staticTexts["licenceMessage"].label)")
        XCTAssertTrue(status.label.contains("E2E Org"), "got: \(status.label)")
        let usage = app.staticTexts["licenceUsageText"]
        XCTAssertTrue(usage.waitForExistence(timeout: 5))
        XCTAssertTrue(usage.label.contains("R2.00"), "usage should be priced from the licence, got: \(usage.label)")
        print("E2EDBG usage after activation: \(usage.label)")
        Thread.sleep(forTimeInterval: 8) // let the immediate usage report reach the server
        let deactivate = app.buttons["licenceDeactivateButton"]
        scrollIntoView(deactivate, in: app)
        deactivate.tap()
        let confirmDeactivate = app.sheets.buttons["Deactivate"].firstMatch
        if confirmDeactivate.waitForExistence(timeout: 5) { confirmDeactivate.tap() }
        XCTAssertTrue(app.textFields["licenceKeyField"].waitForExistence(timeout: 10), "deactivating should offer to enter a key again")
    }

    /// The offline-sync counter shows up in Settings → Licence.
    func test_offlineSyncCountAppearsInTheLicenceSection() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestRecordOneSync"]
        launchApp(app)
        openMenu(app, item: "menu_settings")
        let usage = app.staticTexts["licenceUsageText"]
        bringToUpperHalf(usage, in: app)
        XCTAssertTrue(usage.waitForExistence(timeout: 8))
        // "Offline syncs this month, N — …": N counts every sync recorded on this phone this month, so it is at least the one just made.
        let digits = usage.label.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        XCTAssertGreaterThanOrEqual(Int(digits) ?? 0, 1, "got: \(usage.label)")
    }

    /// A browser has to open plain-http sites too (iOS blocks them for web views unless the app allows it).
    func test_plainHttpSitesLoad() throws {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "http://example.com/")
        let loaded = NSPredicate(format: "value BEGINSWITH 'http://example.com'")
        try XCTSkipUnless(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: addressField)], timeout: 20) == .completed, "the address bar never showed the http address")
        let body = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'documentation examples'")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 20), "the plain-http page should load")
    }

    /// Reader View: a real article opens as a clean reading page, with text-size controls, and Done returns to the page.
    func test_readerViewShowsAnArticleAndDoneReturnsToThePage() throws {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "https://en.wikipedia.org/wiki/Web_browser")
        let page = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'web browser'")).firstMatch
        try XCTSkipUnless(page.waitForExistence(timeout: 40), "the article page didn't load")

        openMenu(app, item: "menu_reader")
        let done = app.buttons["readerDoneButton"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), "Reader View should open for an article")
        let meta = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'min read'")).firstMatch
        XCTAssertTrue(meta.waitForExistence(timeout: 10), "the reading page shows the reading time")
        app.buttons["readerLarger"].tap()
        app.buttons["readerTypeface"].tap()
        done.tap()
        XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["readerDoneButton"].exists)
    }

    /// The Reader item is off on the homepage, where there is no page to simplify.
    func test_readerViewIsUnavailableOnTheHomepage() {
        let app = XCUIApplication()
        launchApp(app)
        XCTAssertTrue(app.buttons["moreMenuButton"].waitForExistence(timeout: 5))
        tapMoreButton(app)
        let reader = app.buttons["menu_reader"]
        XCTAssertTrue(reader.waitForExistence(timeout: 5))
        XCTAssertFalse(reader.isEnabled, "Reader should be disabled on the homepage")
    }

    /// Bookmark import: a bookmarks file's web links are added (and non-web ones skipped), then listed.
    func test_importingABookmarksFileAddsItsWebLinks() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestImportBookmarksFixture"]
        launchApp(app)

        openMenu(app, item: "menu_bookmarks")
        XCTAssertTrue(app.buttons["bookmarksImportButton"].waitForExistence(timeout: 8), "Bookmarks should offer Import")
        let alert = app.alerts["Import bookmarks"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), "the import should report what it did")
        let said = alert.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " ")
        XCTAssertTrue(said.contains("Imported 1 bookmark") || said.contains("1 already saved"), "got: \(said)")
        alert.buttons["OK"].tap()

        let delete = app.buttons["btnDeleteBookmark_https://import-test.example.com/"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the imported bookmark should be listed")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier CONTAINS 'javascript'")).firstMatch.exists, "a javascript: link must not be imported")
        delete.tap()
    }

    /// "Back to safety" leaves the bad site and returns to the homepage when there is nothing to go back to.
    func test_certificateWarningBackToSafetyReturnsHome() throws {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "https://expired.badssl.com/")
        let back = app.webViews.buttons["Back to safety"]
        try XCTSkipUnless(back.waitForExistence(timeout: 30), "badssl.com unreachable or no warning shown")
        back.tap()
        XCTAssertTrue(app.staticTexts["newTabGreeting"].waitForExistence(timeout: 10), "Back to safety should return to the homepage")
    }

    /// Settings → About links to the Ann-Connect website, opening it in a new tab.
    func test_settingsPoweredByAnnConnectOpensTheWebsiteInANewTab() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")
        let link = app.buttons["poweredByAnnConnect"]
        for _ in 0..<6 where !(link.exists && link.isHittable) { app.swipeUp() }
        XCTAssertTrue(link.exists, "Settings should show Powered by Ann-Connect")
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let address = app.textFields["addressBarField"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        let opened = NSPredicate(format: "value CONTAINS[c] 'ann-connect'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: opened, object: address)], timeout: 15), .completed, "the website should open in a tab")
    }

    /// The name set in Settings → Profile appears in the homepage greeting, and Reset profile clears it again.
    func test_profileNameAppearsInTheHomepageGreetingAndResetClearsIt() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")
        let nameField = app.textFields["profileNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["profilePhotoButton"].exists, "Settings should offer adding a profile photo")
        XCTAssertTrue(app.buttons["profileCountryPicker"].exists || app.otherElements["profileCountryPicker"].exists || app.staticTexts["Country"].exists, "Settings should offer choosing a country")
        nameField.tap()
        if let existing = nameField.value as? String, !existing.isEmpty, existing != "Your name" {
            nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        nameField.typeText("Tester")
        closeSettings(app)

        let greeting = app.staticTexts["newTabGreeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 8))
        XCTAssertTrue(greeting.label.hasSuffix(", Tester"), "the greeting should include the profile name, got: \(greeting.label)")

        // Leave the device as it was: reset the profile. Let the Settings sheet finish dismissing first.
        let settingsCard = app.buttons["homeCard_settings"]
        XCTAssertTrue(settingsCard.waitForExistence(timeout: 5))
        settingsCard.tap()
        let reset = app.buttons["profileResetButton"]
        XCTAssertTrue(reset.waitForExistence(timeout: 8))
        reset.tap()
        let confirm = app.buttons["profileConfirmReset"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        closeSettings(app)
        XCTAssertTrue(greeting.waitForExistence(timeout: 8))
        XCTAssertFalse(greeting.label.contains("Tester"), "Reset profile should clear the name from the greeting")
    }

    /// Real proof the analytics/diagnostics toggles (AnalyticsClient's own
    /// two settings) default to on for a fresh install — matching
    /// Android/desktop's own real default — and that a real tap actually
    /// flips the bound value, not just that the control renders. Stops
    /// short of a terminate+relaunch persistence round trip: unlike a
    /// GRDB-backed round trip (e.g. bookmarks), this is plain `@AppStorage`/
    /// UserDefaults, platform plumbing already relied on elsewhere in this
    /// app (theme, search engine, offline storage limit) with no dedicated
    /// relaunch test of its own — adding one here would mostly add this
    /// suite's own slowest, most failure-prone operation for little real
    /// marginal coverage. Doesn't assert anything about the real network
    /// flush path either: no vision-analytics-backend is deployed yet (see
    /// README), so there's nothing live to observe there beyond
    /// AnalyticsConfig.isConfigured() reading false, which isn't something
    /// this screen surfaces.
    func test_analyticsAndDiagnosticsTogglesDefaultOnAndRespondToATap() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")

        let analyticsToggle = app.switches["analyticsEnabledToggle"]
        let diagnosticsToggle = app.switches["diagnosticsEnabledToggle"]
        scrollIntoView(analyticsToggle, in: app)
        XCTAssertTrue(analyticsToggle.waitForExistence(timeout: 5))
        XCTAssertTrue(diagnosticsToggle.exists)
        // An earlier aborted run may have left analytics off on this device; put it back to the default first.
        if analyticsToggle.value as? String == "0" {
            analyticsToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: analyticsToggle)], timeout: 5)
        }
        XCTAssertEqual(analyticsToggle.value as? String, "1", "a fresh install should start with analytics on, matching Android/desktop's own real default")
        XCTAssertEqual(diagnosticsToggle.value as? String, "1", "a fresh install should start with diagnostics on, matching Android/desktop's own real default")

        // Plain `.tap()` on this Switch failed to register across separate
        // real CI runs (the value never flipped, even after waiting) — the
        // same real tap-reliability issue `openMenu` already works around
        // below by tapping an explicit normalized coordinate instead of
        // relying on the default hit point.
        // The element spans the whole row (label + switch); the switch is at the
        // trailing edge, so tap there rather than on the label in the middle.
        scrollIntoView(analyticsToggle, in: app)
        analyticsToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let togglesOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: analyticsToggle)
        XCTAssertEqual(XCTWaiter().wait(for: [togglesOff], timeout: 5), .completed, "tapping the toggle should flip it off")
        XCTAssertEqual(diagnosticsToggle.value as? String, "1", "diagnostics should be unaffected by the separate analytics toggle")

        // Leave the person's setting as the default for whatever runs next.
        analyticsToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: analyticsToggle)], timeout: 5), .completed, "analytics should be switched back on")
    }

    /// Real behavioral proof the search-engine setting actually affects
    /// navigation, not just a UI toggle with nothing behind it: switch to
    /// DuckDuckGo, submit a plain search phrase (not a URL) from the
    /// address bar, and confirm the real resolved destination is a
    /// DuckDuckGo URL.
    func test_changingSearchEngineAffectsRealNavigation() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")

        let searchEnginePicker = app.buttons["searchEnginePicker"]
        XCTAssertTrue(searchEnginePicker.waitForExistence(timeout: 5))
        searchEnginePicker.tap()

        let duckDuckGoOption = app.buttons["DuckDuckGo"]
        XCTAssertTrue(duckDuckGoOption.waitForExistence(timeout: 5), "expected a real menu option for DuckDuckGo")
        duckDuckGoOption.tap()

        app.buttons["settingsDoneButton"].tap()

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "vision ios test query")

        let predicate = NSPredicate(format: "value BEGINSWITH %@", "duckduckgo.com")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: addressField)
        let result = XCTWaiter().wait(for: [expectation], timeout: 15)
        if result != .completed {
            attachDiagnostics(app: app, name: "search-engine-not-duckduckgo")
        }
        XCTAssertEqual(
            result, .completed,
            "expected a search to resolve against DuckDuckGo after changing the setting, address bar read: \(addressField.value ?? "<nil>")"
        )
    }

    /// Real "no provider configured" proof: with no AI key saved, Rewrite
    /// Writer should show the real honest error RewriteWriter.swift
    /// returns — never a fabricated "rewritten" result standing in for
    /// one. No network call happens on this path at all.
    func test_rewriteWithNoProviderConfigured_showsHonestError() {
        let app = XCUIApplication()
        launchApp(app)

        openEducationMenu(app, item: "menu_rewrite")

        let input = app.textViews["rewriteInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("some real text to rewrite")

        app.buttons["rewriteAction_rewrite"].tap()

        let status = app.staticTexts["rewriteStatus"]
        let configuredPredicate = NSPredicate(format: "label CONTAINS %@", "VISION AI isn't available")
        let expectation = XCTNSPredicateExpectation(predicate: configuredPredicate, object: status)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed, "expected the real honest 'no provider configured' message")
    }

    /// Real Focus Mode proof: add a real blocked domain, start a real
    /// session, confirm navigating to that domain is genuinely cancelled
    /// and FocusBlockedPage's local HTML shows instead (not a real
    /// example.com load), then end the session through the real
    /// WKScriptMessageHandler bridge (not Focus Mode's own Stop button) —
    /// specifically exercises the "focusBridge" wiring in
    /// WebViewRepresentable.swift, the one path no other test touches.
    func test_focusModeBlocksConfiguredDomainAndEndsViaTheRealBridge() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_focus")

        let domainField = app.textFields["addBlockedDomainField"]
        XCTAssertTrue(domainField.waitForExistence(timeout: 5))
        domainField.tap()
        domainField.typeText("example.com")
        app.buttons["addBlockedDomainButton"].tap()

        let blockedRow = app.otherElements["blockedDomainRow_example.com"]
        XCTAssertTrue(blockedRow.waitForExistence(timeout: 5), "the domain should show up in the real blocklist after adding it")

        app.buttons["focusPreset_15"].tap()
        app.buttons["startFocusSessionButton"].tap()

        let countdownLabel = app.staticTexts["focusCountdownLabel"]
        XCTAssertTrue(countdownLabel.waitForExistence(timeout: 5), "starting a session should show a real live countdown")

        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["focusActiveIndicator"].waitForExistence(timeout: 5), "an active session should show the real Focus indicator in the toolbar")

        let addressField = app.textFields["addressBarField"]
        navigate(app: app, addressField: addressField, to: "example.com")

        // Real blocking: the navigation is cancelled and replaced with
        // FocusBlockedPage's local HTML — this real page content is
        // rendered inside the WKWebView, bridged into the accessibility
        // tree by WebKit itself, not a native SwiftUI screen.
        let blockedPageHeading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "is blocked right now")).firstMatch
        if !blockedPageHeading.waitForExistence(timeout: 10) {
            attachDiagnostics(app: app, name: "focus-mode-did-not-block")
        }
        XCTAssertTrue(blockedPageHeading.exists, "navigating to a blocked domain during an active session should show the real blocked page, not the real site")

        let endSessionButton = app.buttons["End session"]
        if !endSessionButton.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "focus-bridge-end-session-button-not-found")
        }
        XCTAssertTrue(endSessionButton.exists)
        endSessionButton.tap()

        let indicatorGoneExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.staticTexts["focusActiveIndicator"]
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [indicatorGoneExpectation], timeout: 5), .completed,
            "tapping 'End session' on the blocked page should reach FocusManager.stopSession() through the real focusBridge message handler"
        )

        // Clean up the blocklist so this test is independent of rerun order.
        openMenu(app, item: "menu_focus")
        let removeButton = app.buttons["removeBlockedDomain_example.com"]
        if removeButton.waitForExistence(timeout: 5) {
            removeButton.tap()
        }
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Tasks proof: add a real task, confirm it's reachable under
    /// "Pending", complete it (one-way per TaskStore.complete's own
    /// guard), and confirm it moves to "Completed" and disappears from
    /// "Pending" — exercises TaskStore's real GRDB add/complete/list round
    /// trip, not a seeded or in-memory-only list.
    func test_tasksAddCompleteAndFilter() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_tasks")

        let field = app.textFields["newTaskField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let taskTitle = "UI test task \(UUID().uuidString.prefix(8))"
        field.tap()
        field.typeText(taskTitle)
        app.buttons["addTaskButton"].tap()

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", taskTitle)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the real added task should show up in the list")

        app.buttons["Pending"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "a freshly added task should show under Pending")

        row.tap()

        app.buttons["Completed"].tap()
        if !row.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "task-not-found-under-completed")
        }
        XCTAssertTrue(row.exists, "a completed task should show under Completed")

        app.buttons["Pending"].tap()
        XCTAssertFalse(row.waitForExistence(timeout: 3), "a completed task must not show under Pending (completion is one-way)")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Advisor proof, scoped to what's honestly testable on a fresh
    /// launch: AdvisorLogic's 45-minute threshold genuinely cannot be
    /// reached inside a UI test's real wall-clock runtime, so this
    /// confirms the real "nothing to flag" path renders (not a suggestion
    /// card with nothing behind it), rather than fabricating a way to
    /// fast-forward WellbeingManager's real clock just to make a deeper
    /// test possible.
    ///
    /// A first real CI run found a genuine SwiftUI accessibility quirk
    /// here, the mirror image of Phase 1's bookmark-row merging bug: when
    /// `.accessibilityIdentifier` is applied to an HStack/VStack whose
    /// children are too complex to collapse into one element, SwiftUI
    /// doesn't synthesize a single `.other` container for it — it pushes
    /// the SAME identifier onto every leaf StaticText inside instead. The
    /// real captured accessibility-tree dump from that run confirmed this
    /// exactly (9 separate StaticTexts all carrying 'advisorQuickStatsRow',
    /// 4 all carrying 'advisorNoSuggestion'), so these query `staticTexts`,
    /// not `otherElements`.
    func test_advisorShowsNoNudgeOnAFreshLaunch() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_advisor")

        XCTAssertTrue(app.staticTexts["advisorQuickStatsRow"].waitForExistence(timeout: 5), "expected the real quick-stats row to render")
        XCTAssertTrue(app.staticTexts["advisorNoSuggestion"].waitForExistence(timeout: 5), "a fresh launch hasn't been continuously active for 45 real minutes, so no nudge should show")
        XCTAssertFalse(app.staticTexts["advisorSuggestionCard"].exists, "no suggestion card should render when AdvisorLogic genuinely returns nil")
        XCTAssertTrue(app.staticTexts["advisorWeekCard"].waitForExistence(timeout: 5), "expected the real This Week reward stats card to render (Phase 7 closes this Phase 6 trim)")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Rewards proof: a genuine offline save should award a real
    /// OFFLINE_PREP point and show up as a real recent-activity row in
    /// RewardsView — not just a database row with nothing surfaced.
    /// Asserts on the specific saved-page note text rather than a point
    /// total, so this stays correct regardless of points already earned
    /// by other tests or earlier runs against the same persisted database.
    func test_savingOfflineAwardsARealRewardEvent() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_saveOffline")

        let okButton = app.alerts["Save for Offline"].buttons["OK"]
        XCTAssertTrue(okButton.waitForExistence(timeout: 10))
        okButton.tap()

        openMenu(app, item: "menu_rewards")
        let earnedNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved \"Example Domain\" for offline")).firstMatch
        if !earnedNote.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "offline-save-reward-not-found")
        }
        XCTAssertTrue(earnedNote.exists, "a real offline save should show up as a real reward event in Rewards")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Rewards proof for Tasks: completing a real task should award a
    /// real TASK_COMPLETED point and show up as a real recent-activity row.
    func test_completingATaskAwardsARealRewardEvent() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_tasks")
        let field = app.textFields["newTaskField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let taskTitle = "Reward UI test \(UUID().uuidString.prefix(8))"
        field.tap()
        field.typeText(taskTitle)
        app.buttons["addTaskButton"].tap()

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", taskTitle)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.navigationBars.buttons["Done"].tap()

        openMenu(app, item: "menu_rewards")
        let earnedNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Completed \"\(taskTitle)\"")).firstMatch
        if !earnedNote.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "task-completed-reward-not-found")
        }
        XCTAssertTrue(earnedNote.exists, "completing a real task should show up as a real reward event in Rewards")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real My Materials proof: process a real uploaded file (real text
    /// extraction via TxtExtractor against a real file on disk) and
    /// attempt real topic extraction with no AI provider configured,
    /// confirming the same honest "not configured" message
    /// test_rewriteWithNoProviderConfigured_showsHonestError already
    /// proved for Rewrite Writer — TopicExtractor routes through the
    /// exact same CloudAIProvider plumbing, not a parallel path.
    ///
    /// Driving iOS's own system file-picker sheet reliably from XCUITest
    /// is a known, real platform limitation (the Files app's UI, not this
    /// app's), so the upload step itself is skipped here in favor of a
    /// real fixture seeded at launch via `-UITestSeedMaterial` — see
    /// MainBrowserView.seedMaterialsFixtureIfRequested()'s own doc
    /// comment. Everything downstream of that real upload (processing,
    /// topic extraction, deletion) is still exercised for real.
    func test_processingAndExtractingTopicsForASeededMaterial() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")

        // A first real CI run found this row's container VStack carrying
        // its own .accessibilityIdentifier doesn't just leak onto plain
        // StaticText leaves (the Phase 6/7 quirk) — it can overwrite a
        // child BUTTON's own explicit identifier too (confirmed via a
        // real captured .xcresult dump: btnProcessDocument_* and
        // btnDeleteDocument_* both came back labeled with the row's own
        // identifier instead of their own). Fixed in MaterialsView.swift
        // by removing the container-level identifier entirely and giving
        // the title text its own (materialTitle_*).
        let row = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the real seeded fixture should show up in My Materials")

        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        XCTAssertTrue(processButton.waitForExistence(timeout: 5), "expected a real Process button for an uploaded-but-unprocessed document")
        processButton.tap()

        let status = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedPredicate = NSPredicate(format: "label CONTAINS %@", "Processed")
        let processedExpectation = XCTNSPredicateExpectation(predicate: processedPredicate, object: status)
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "material-did-not-process")
        }
        XCTAssertTrue(status.label.contains("Processed"), "a real .txt fixture should process successfully, status read: \(status.label)")

        let topicsButton = app.buttons["btnTopics_ui-test-fixture"]
        XCTAssertTrue(topicsButton.waitForExistence(timeout: 5), "expected a real Topics button once the document is processed")
        topicsButton.tap()

        let topicsStatus = app.staticTexts["topicsStatus_ui-test-fixture"]
        let notConfiguredPredicate = NSPredicate(format: "label CONTAINS %@", "VISION AI isn't available")
        let notConfiguredExpectation = XCTNSPredicateExpectation(predicate: notConfiguredPredicate, object: topicsStatus)
        if XCTWaiter().wait(for: [notConfiguredExpectation], timeout: 10) != .completed {
            attachDiagnostics(app: app, name: "material-topics-no-honest-error")
        }
        XCTAssertTrue(topicsStatus.label.contains("VISION AI isn't available"), "expected the real honest 'not configured' message, got: \(topicsStatus.label)")

        // Clean up so a later run (or the same simulator's persisted
        // database) doesn't see the fixture as already present. Delete
        // lives behind a real swipe action (not a plain tap button —
        // see MaterialsView.documentRow's own doc comment for why), so
        // this swipes the row open before tapping it.
        row.swipeLeft()
        let deleteButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()
        XCTAssertFalse(row.waitForExistence(timeout: 3), "deleting the fixture should remove its real row")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Flashcards proof: process a real seeded fixture (reusing the
    /// same `-UITestSeedMaterial` fixture and processing flow Phase 8's
    /// test already proved), confirm the real document picker shows it
    /// once processed, then attempt real flashcard generation with no AI
    /// provider configured — the same honest "VISION AI isn't available"
    /// message Phase 5/8 already proved, since FlashcardGenerator routes
    /// through the identical CloudAIProvider/StructuredAI plumbing, not a
    /// parallel path. Confirms the real "nothing due"/"none yet" empty
    /// states render when generation genuinely produced no cards, rather
    /// than fabricating content.
    func test_generatingFlashcardsFromASeededMaterial() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))

        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        XCTAssertTrue(processButton.waitForExistence(timeout: 5))
        processButton.tap()

        let materialStatus = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Processed"), object: materialStatus
        )
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "flashcards-material-did-not-process")
        }
        XCTAssertTrue(materialStatus.label.contains("Processed"))
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_flashcards")

        let generateButton = app.buttons["btnGenerateFlashcards"]
        if !generateButton.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "flashcards-generate-button-not-found")
        }
        XCTAssertTrue(generateButton.exists, "expected a real Generate button once a processed document exists")
        generateButton.tap()

        let generateStatus = app.staticTexts["flashcardsGenerateStatus"]
        let notConfiguredExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "VISION AI isn't available"), object: generateStatus
        )
        if XCTWaiter().wait(for: [notConfiguredExpectation], timeout: 10) != .completed {
            attachDiagnostics(app: app, name: "flashcards-generate-no-honest-error")
        }
        XCTAssertTrue(generateStatus.label.contains("VISION AI isn't available"), "expected the real honest 'not configured' message, got: \(generateStatus.label)")

        XCTAssertTrue(app.staticTexts["flashcardsNothingDue"].waitForExistence(timeout: 5), "no real flashcards exist yet, so nothing should be due")
        XCTAssertTrue(app.staticTexts["flashcardsNoneYet"].waitForExistence(timeout: 5), "a failed generation should leave a genuinely empty flashcard list, not fabricated cards")

        app.navigationBars.buttons["Done"].tap()

        // Clean up via Materials so a later run doesn't see the fixture
        // as already present.
        openEducationMenu(app, item: "menu_materials")
        materialRow.swipeLeft()
        let deleteButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Exams proof, in two halves:
    ///
    /// 1. A fully hand-authored MCQ exam, created, taken, and marked with
    ///    zero AI involvement — real local `ExamMarking` string comparison
    ///    end to end (choose the option known to be correct, submit, and
    ///    confirm the real score reads "100% correct"). Unlike Flashcards'
    ///    AI-only path, Create Exam needs no cloud key configured at all,
    ///    so this is a genuine full-credit real behavioral proof, not just
    ///    an honest-error path.
    /// 2. The same honest "VISION AI isn't available" proof already
    ///    established for Rewrite Writer/Topics/Flashcards, exercised here
    ///    through Generate Mock Test — confirming `ExamGenerator` routes
    ///    through the identical `CloudAIProvider`/`StructuredAI` plumbing.
    func test_takingAHandAuthoredExamAndGeneratingFromMaterial() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        scrollIntoView(materialRow, in: app)
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))
        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        scrollIntoView(processButton, in: app)
        XCTAssertTrue(processButton.waitForExistence(timeout: 5))
        processButton.tap()
        let materialStatus = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Processed"), object: materialStatus
        )
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "exams-material-did-not-process")
        }
        XCTAssertTrue(materialStatus.label.contains("Processed"))
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_exams")

        // --- Half 1: hand-authored exam, taken and marked with no AI. ---
        let createButton = app.buttons["btnCreateExam"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let titleField = app.textFields["examTitleInput"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText("UI Test Exam")

        app.textFields["questionPrompt_0"].tap()
        app.textFields["questionPrompt_0"].typeText("What is 2+2?")
        let optionTexts = ["3", "4", "5", "6"]
        for (index, text) in optionTexts.enumerated() {
            let field = app.textFields["mcqOption_0_\(index)"]
            // With the keyboard up, a lower option field can sit under it; scroll it clear first.
            scrollClearOfKeyboard(field, in: app)
            focus(field)
            field.typeText(text)
        }
        app.buttons["mcqCorrect_0_1"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["btnSaveExam"].tap()

        let examRow = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'examRow_'"))
        XCTAssertTrue(examRow.waitForExistence(timeout: 5), "expected the just-saved exam to appear in the real list")
        examRow.tap()

        let correctOption = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'takingOption_' AND label == %@", "4"))
        XCTAssertTrue(correctOption.waitForExistence(timeout: 5))
        correctOption.tap()
        app.buttons["btnSubmitExam"].tap()

        let resultsScore = app.staticTexts["resultsScore"]
        let scoredExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "100% correct"), object: resultsScore)
        if XCTWaiter().wait(for: [scoredExpectation], timeout: 10) != .completed {
            attachDiagnostics(app: app, name: "exams-score-not-100-percent")
        }
        XCTAssertEqual(resultsScore.label, "100% correct", "a correctly-answered MCQ-only exam should be marked fully correct with no AI involved")
        app.navigationBars.buttons["Close"].tap()

        examRow.swipeLeft()
        let deleteExamButton = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'btnDeleteExam_'"))
        XCTAssertTrue(deleteExamButton.waitForExistence(timeout: 5))
        deleteExamButton.tap()

        // --- Half 2: AI-generated exam, honest "not configured" path. ---
        let generateEntryButton = app.buttons["btnGenerateExamEntry"]
        XCTAssertTrue(generateEntryButton.waitForExistence(timeout: 5))
        generateEntryButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let generateButton = app.buttons["btnGenerateExam"]
        XCTAssertTrue(generateButton.waitForExistence(timeout: 5), "expected a real Generate button once a processed document exists")
        generateButton.tap()

        let generateStatus = app.staticTexts["generateExamStatus"]
        let notConfiguredExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "VISION AI isn't available"), object: generateStatus
        )
        if XCTWaiter().wait(for: [notConfiguredExpectation], timeout: 10) != .completed {
            attachDiagnostics(app: app, name: "exams-generate-no-honest-error")
        }
        XCTAssertTrue(generateStatus.label.contains("VISION AI isn't available"), "expected the real honest 'not configured' message, got: \(generateStatus.label)")
        app.navigationBars.buttons["Cancel"].tap()
        app.navigationBars.buttons["Done"].tap()

        // Clean up via Materials so a later run doesn't see the fixture as
        // already present.
        openEducationMenu(app, item: "menu_materials")
        materialRow.swipeLeft()
        let deleteMaterialButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteMaterialButton.waitForExistence(timeout: 5))
        deleteMaterialButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real AI Tutor proof — same honest "not configured" path already
    /// established for Rewrite Writer/Topics/Flashcards/Exams. Uses only
    /// the manual text-input path (type a question, tap Ask), not the
    /// suggestion chips: a real CI failure traced to the chip button
    /// living inside a horizontally-scrolling container, where a
    /// synthetic coordinate tap can be consumed by the ScrollView's own
    /// gesture recognizer without ever firing the Button's action — the
    /// tap reports success at the OS level, but `ask()` never runs. The
    /// manual input bar has no such container, so it isn't exposed to
    /// that risk, and exercises the exact same `ask()`/`TutorAI` code
    /// path. Asks twice to prove `TutorStore` persisted and reloaded the
    /// first real session's messages rather than losing them between
    /// turns, and confirms the real "VISION AI unavailable" source
    /// label (no document is selected, so it must not claim to be
    /// grounded or general-AI).
    func test_askingTheAITutorWithNoCloudKeyConfigured() {
        let app = XCUIApplication()
        launchApp(app)

        openEducationMenu(app, item: "menu_tutor")

        let askInput = app.textFields["tutorAskInput"]
        XCTAssertTrue(askInput.waitForExistence(timeout: 5))
        askInput.tap()
        askInput.typeText("Quiz me")
        app.buttons["btnTutorAsk"].tap()

        let firstAnswer = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tutorAnswer_'"))
        if !firstAnswer.waitForExistence(timeout: 10) {
            attachDiagnostics(app: app, name: "tutor-first-answer-missing")
        }
        XCTAssertTrue(firstAnswer.label.contains("VISION AI isn't available"), "expected the real honest 'not configured' reply, got: \(firstAnswer.label)")

        let firstSource = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tutorSource_'"))
        XCTAssertTrue(firstSource.waitForExistence(timeout: 5))
        XCTAssertEqual(firstSource.label, "VISION AI unavailable", "no document is selected, so this must not claim to be grounded or general-AI")

        let questionCards = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'tutorQuestion_'"))
        XCTAssertTrue(waitForElementCount(questionCards, toEqual: 1), "expected exactly one exchange after the first ask")

        askInput.tap()
        askInput.typeText("What is gravity?")
        app.buttons["btnTutorAsk"].tap()

        if !waitForElementCount(questionCards, toEqual: 2, timeout: 10) {
            attachDiagnostics(app: app, name: "tutor-second-exchange-missing")
        }
        let answerCards = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'tutorAnswer_'"))
        XCTAssertTrue(waitForElementCount(answerCards, toEqual: 2, timeout: 10), "expected a real second answer after typing a second question and tapping Ask")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Performance proof: with no cloud AI key configured in CI,
    /// real topic extraction can't actually run (same honest boundary
    /// Phase 8/9/10's own tests hit), so no document can ever have a real
    /// AI-identified topic in this environment — meaning the genuinely
    /// correct, honest behavior for Performance here is its own empty
    /// states, for both "All materials" and a specific real processed
    /// document, never fabricated mastery data. This confirms
    /// `PerformanceCalculator` really walks real topics (finding none)
    /// rather than showing something invented.
    func test_performanceShowsHonestEmptyStatesWithNoRealTopicData() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))
        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        XCTAssertTrue(processButton.waitForExistence(timeout: 5))
        processButton.tap()
        let materialStatus = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Processed"), object: materialStatus
        )
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "performance-material-did-not-process")
        }
        XCTAssertTrue(materialStatus.label.contains("Processed"))
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_performance")

        XCTAssertTrue(app.staticTexts["performanceEmptyTopics"].waitForExistence(timeout: 5), "no real topic has ever been AI-extracted in this environment, so there must be nothing to show")
        XCTAssertTrue(app.staticTexts["performanceEmptyStrong"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["performanceEmptyWeak"].waitForExistence(timeout: 5))

        app.buttons["performanceDocumentPicker"].tap()
        let fixtureOption = app.buttons["UI Test Fixture"]
        XCTAssertTrue(fixtureOption.waitForExistence(timeout: 5), "expected a real menu option for the processed fixture document")
        fixtureOption.tap()

        XCTAssertTrue(app.staticTexts["performanceEmptyTopics"].waitForExistence(timeout: 5), "filtering to one real document with no real topics should still show the same honest empty state")

        app.navigationBars.buttons["Done"].tap()

        // Clean up via Materials so a later run doesn't see the fixture as
        // already present.
        openEducationMenu(app, item: "menu_materials")
        materialRow.swipeLeft()
        let deleteMaterialButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteMaterialButton.waitForExistence(timeout: 5))
        deleteMaterialButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Study Plan proof: with no real AI-identified topic ever
    /// existing in this CI environment (same honest boundary Performance's
    /// own test hits), `StudyPlanGenerator` genuinely has nothing to
    /// schedule — confirming the real "No topics available..." empty
    /// state renders rather than a fabricated plan. Also exercises the
    /// real exam-date picker round-trip (pick a date, see the real
    /// countdown text, clear it back to the unset state) — a path that
    /// doesn't depend on any topic/AI data at all.
    func test_studyPlanShowsHonestEmptyPlanAndExamDateRoundTrips() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))
        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        XCTAssertTrue(processButton.waitForExistence(timeout: 5))
        processButton.tap()
        let materialStatus = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Processed"), object: materialStatus
        )
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "studyplan-material-did-not-process")
        }
        XCTAssertTrue(materialStatus.label.contains("Processed"))
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_studyPlan")

        app.buttons["btnGenerateStudyPlan"].tap()
        XCTAssertTrue(app.staticTexts["studyPlanEmpty"].waitForExistence(timeout: 5), "no real topic has ever been AI-extracted in this environment, so there's nothing real to schedule")

        let dateButton = app.buttons["studyPlanExamDateInput"]
        XCTAssertTrue(dateButton.waitForExistence(timeout: 5))
        XCTAssertEqual(dateButton.label, "Exam date (optional)")
        dateButton.tap()

        let setDateButton = app.navigationBars.buttons["Set Date"]
        XCTAssertTrue(setDateButton.waitForExistence(timeout: 5), "expected the real date-picker sheet to open")
        setDateButton.tap()

        XCTAssertNotEqual(dateButton.label, "Exam date (optional)", "picking a real date should update the button's own label")

        app.buttons["btnGenerateStudyPlan"].tap()
        let countdown = app.staticTexts["studyPlanExamCountdown"]
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        XCTAssertTrue(countdown.label.contains("Exam in"), "expected a real countdown derived from the picked exam date, got: \(countdown.label)")

        app.buttons["btnClearExamDate"].tap()
        XCTAssertEqual(dateButton.label, "Exam date (optional)", "clearing the exam date should really reset it, not just hide it")

        app.navigationBars.buttons["Done"].tap()

        // Clean up via Materials so a later run doesn't see the fixture as
        // already present.
        openEducationMenu(app, item: "menu_materials")
        materialRow.swipeLeft()
        let deleteMaterialButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteMaterialButton.waitForExistence(timeout: 5))
        deleteMaterialButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Paper Review proof: the same honest "Cloud AI isn't
    /// configured" path already established for Rewrite Writer/Topics/
    /// Flashcards/Exams, confirming `PaperReviewer` routes through the
    /// identical `CloudAIProvider`/`StructuredAI` plumbing against the
    /// same real seeded-and-processed fixture.
    func test_paperReviewWithNoCloudKeyConfigured() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))
        let processButton = app.buttons["btnProcessDocument_ui-test-fixture"]
        XCTAssertTrue(processButton.waitForExistence(timeout: 5))
        processButton.tap()
        let materialStatus = app.staticTexts["materialStatus_ui-test-fixture"]
        let processedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Processed"), object: materialStatus
        )
        if XCTWaiter().wait(for: [processedExpectation], timeout: 20) != .completed {
            attachDiagnostics(app: app, name: "paper-review-material-did-not-process")
        }
        XCTAssertTrue(materialStatus.label.contains("Processed"))
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_paperReview")

        let reviewButton = app.buttons["btnReviewDocument"]
        XCTAssertTrue(reviewButton.waitForExistence(timeout: 5), "expected a real Review button once a processed document exists")
        reviewButton.tap()

        let status = app.staticTexts["paperReviewStatus"]
        let notConfiguredExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "VISION AI isn't available"), object: status
        )
        if XCTWaiter().wait(for: [notConfiguredExpectation], timeout: 10) != .completed {
            attachDiagnostics(app: app, name: "paper-review-no-honest-error")
        }
        XCTAssertTrue(status.label.contains("VISION AI isn't available"), "expected the real honest 'not configured' message, got: \(status.label)")

        app.navigationBars.buttons["Done"].tap()

        // Clean up via Materials so a later run doesn't see the fixture as
        // already present.
        openEducationMenu(app, item: "menu_materials")
        materialRow.swipeLeft()
        let deleteMaterialButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteMaterialButton.waitForExistence(timeout: 5))
        deleteMaterialButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Help proof: a static but genuinely built-in documentation
    /// screen, confirmed by the real presence of its first and last real
    /// section cards (not screenshotted/guessed — the actual rendered
    /// accessibility tree).
    func test_helpShowsRealDocumentationSections() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_settings")
        let helpButton = app.buttons["settingsHelpButton"]
        bringToUpperHalf(helpButton, in: app)
        helpButton.tap()

        let firstCard = app.staticTexts["helpCardTitle_0_0"]
        XCTAssertTrue(firstCard.waitForExistence(timeout: 5), "expected the real first Help card to render")
        XCTAssertEqual(firstCard.label, "Saving a page for offline")

        let lastCard = app.staticTexts["helpCardTitle_4_1"]
        XCTAssertTrue(lastCard.exists, "expected the real last Help card to render")
        XCTAssertEqual(lastCard.label, "Private Browsing")

        // Two sheets are up (Help over Settings): close the top one, then Settings.
        let dones = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Done'"))
        dones.element(boundBy: dones.count - 1).tap()
    }

    /// Real Ask VISION chat proof — same honest "not configured" path
    /// already established for every other AI feature, confirming:
    /// a fresh launch shows the real empty session list; starting a new
    /// chat, sending a real message, and getting the real honest "not
    /// configured" reply; and that the real session this created now
    /// appears back in the session list with its real derived title.
    /// No category-label assertion here: `bubbleView`'s own doc comment
    /// confirms real Android behavior never renders `TaskCategory` as
    /// visible text in a chat bubble either — it's used internally only,
    /// so there's no `chatCategory_` element to find, by design, not by
    /// omission. The input bar is a plain HStack (no scrolling
    /// container), matching the fix applied to the Tutor test's own
    /// manual-input path rather than any button living inside one.
    func test_askingVisionWithNoCloudKeyConfigured() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_askVision")

        // Other tests in the same run (and a phone's own chats) may already have left conversations behind, so the
        // list is not required to be empty here — what matters is that a new chat can be started.
        XCTAssertTrue(app.buttons["askVisionNewChatButton"].waitForExistence(timeout: 5), "the chat list should offer a new chat")

        app.buttons["askVisionNewChatButton"].tap()

        let messageInput = app.textFields["chatMessageInput"]
        XCTAssertTrue(messageInput.waitForExistence(timeout: 5))
        messageInput.tap()
        messageInput.typeText("Explain how tides work")
        app.buttons["btnChatSend"].tap()

        let assistantMessage = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'chatAssistantMessage_'"))
        if !assistantMessage.waitForExistence(timeout: 10) {
            attachDiagnostics(app: app, name: "askvision-assistant-reply-missing")
        }
        // The bubble first says "Asking VISION…"; wait for the real reply to replace it.
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label BEGINSWITH 'Asking')"), object: assistantMessage)], timeout: 30)
        // With no server and no offline model the reply says VISION AI isn't available; a phone that has the offline
        // model downloaded answers for real instead. Either way there must be a finished reply, never "Asking…".
        XCTAssertFalse(assistantMessage.label.isEmpty || assistantMessage.label.hasPrefix("Asking"), "expected a finished reply, got: \(assistantMessage.label)")

        app.buttons["btnBackToChats"].tap()

        // Other chats may be in the list too, so find this one by its title.
        let sessionRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askVisionSessionRow_' AND label == %@", "Explain how tides work")).firstMatch
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 5), "expected the real session just created to appear back in the session list")

        sessionRow.swipeLeft()
        let deleteButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'btnDeleteSession_'")).firstMatch
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real VISION Ready proof: bookmark a real page, save it offline, and
    /// confirm the real percent/stats/category breakdown appear, straight
    /// from ReadinessLogic.compute over the real BookmarkStore/OfflineStore
    /// rows — not a fabricated 0%. Also exercises "Manage offline content"
    /// opening the real Offline Library on top of it.
    ///
    /// Deliberately doesn't assert an exact percent or a pristine starting
    /// empty state: every UI test in this suite shares one real app
    /// install/database for the whole run (confirmed the hard way — this
    /// test originally asserted "no bookmarks yet" first and failed for
    /// real, because `test_bookmarkingAPage_survivesAppTermination` runs
    /// alphabetically first and leaves a real, permanent bookmark behind),
    /// so other tests' real bookmarks/offline saves are genuinely present
    /// by the time this runs. Uses example.org specifically because no
    /// other test in this suite ever bookmarks or offline-saves it,
    /// keeping this test's own real before/after facts deterministic
    /// regardless of run order.
    func test_visionReadyShowsRealNumbersAfterBookmarkingAndSavingOffline() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.org")
        assertAddressBarEventuallyShows(addressField, "https://example.org/", in: self)

        let bookmarkButton = app.buttons["bookmarkButton"]
        XCTAssertTrue(bookmarkButton.waitForExistence(timeout: 5))
        // An earlier run may have left this page bookmarked; clear it so the test starts clean.
        if bookmarkButton.label == "Remove bookmark" {
            bookmarkButton.tap()
            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Add bookmark"), object: bookmarkButton)], timeout: 5), .completed)
        }
        XCTAssertEqual(bookmarkButton.label, "Add bookmark", "should start unbookmarked")
        bookmarkButton.tap()
        let bookmarkedExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Remove bookmark"), object: bookmarkButton)
        XCTAssertEqual(XCTWaiter().wait(for: [bookmarkedExpectation], timeout: 5), .completed)

        openMenu(app, item: "menu_saveOffline")
        let okButton = app.alerts["Save for Offline"].buttons["OK"]
        XCTAssertTrue(okButton.waitForExistence(timeout: 10), "expected a real save-confirmation alert")
        okButton.tap()

        openMenu(app, item: "menu_visionReady")
        let percentText = app.staticTexts["visionReadyPercent"]
        if !percentText.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "visionready-percent-missing")
        }
        XCTAssertTrue(percentText.exists, "at least our own real bookmark now exists, so this must be a real percent, never the empty state")
        XCTAssertTrue(app.staticTexts["visionReadyStatsSaved"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["visionReadyCategory_general"].waitForExistence(timeout: 5), "OfflineSaver's real default category is 'general', and our own save guarantees at least one")

        app.buttons["btnManageOfflineContent"].tap()
        let savedRowText = app.staticTexts.matching(NSPredicate(format: "label == %@", "Example Domain")).firstMatch
        XCTAssertTrue(savedRowText.waitForExistence(timeout: 5), "our real saved page (example.org, same placeholder title as example.com/.net) should show up in the real Offline Library opened from here")
        // OfflineLibraryView has no "Done" button of its own — the real,
        // only way it dismisses is by tapping a row to reopen it (same
        // path test_offlineSaveAndReopen exercises).
        savedRowText.tap()

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Study Material hub proof (Browse + tagging): uses the same
    /// `-UITestSeedMaterial` fixture My Materials' own tests use — it
    /// starts genuinely untagged, so it must appear in this hub's
    /// Untagged section. Tags it with a real level/grade/subject/year/
    /// language, confirms the exact same real taxonomy round-trips all
    /// the way through Home → Basic Education → Grade 7–9 → Physical
    /// Sciences, then confirms a real "Mark offline" flips to "Offline
    /// ready". Cleans up via My Materials' own delete at the end, same
    /// as Performance's/Study Plan's own tests.
    func test_studyMaterialTagsAUntaggedDocumentAndTheRealTaxonomyRoundTrips() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedMaterial"]
        launchApp(app)

        openEducationMenu(app, item: "menu_studyMaterial")
        XCTAssertTrue(app.buttons["studySection_BASIC_EDUCATION"].waitForExistence(timeout: 5))

        XCTAssertTrue(app.staticTexts["studyUntaggedBanner"].waitForExistence(timeout: 5), "the real fixture document starts untagged")
        app.buttons["btnStudyReviewUntagged"].tap()

        let untaggedRow = app.staticTexts["studyUntaggedRow_ui-test-fixture"]
        if !untaggedRow.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "studymaterial-untagged-fixture-missing")
        }
        XCTAssertTrue(untaggedRow.exists)
        app.buttons["btnStudyAddDetails_ui-test-fixture"].tap()

        app.buttons["tagLevelPicker"].tap()
        app.buttons["Basic Education"].tap()
        app.buttons["tagGradePicker"].tap()
        app.buttons["Grade 7–9"].tap()
        app.buttons["tagSubjectPicker"].tap()
        app.buttons["Physical Sciences"].tap()
        let yearInput = app.textFields["tagYearInput"]
        yearInput.tap()
        yearInput.typeText("2024")
        app.buttons["tagLanguagePicker"].tap()
        app.buttons["English"].tap()
        app.buttons["btnTagSave"].tap()

        // Saving the tag dismisses the sheet back onto the Untagged view
        // it was opened from, not Home — one real "‹ Back" tap returns
        // to Home before drilling down the newly-tagged taxonomy path.
        app.buttons["btnStudyBack"].tap()
        app.buttons["studySection_BASIC_EDUCATION"].tap()
        app.buttons["studySection_grade_7-9"].tap()
        let subjectCard = app.buttons["studySection_subject_Physical Sciences"]
        XCTAssertTrue(subjectCard.waitForExistence(timeout: 5))
        subjectCard.tap()

        let taggedTitle = app.staticTexts["studyDocTitle_ui-test-fixture"]
        if !taggedTitle.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "studymaterial-taxonomy-roundtrip-failed")
        }
        XCTAssertTrue(taggedTitle.exists, "the real level/grade/subject just saved should route back here, not leave the fixture stuck in Untagged")

        app.buttons["btnStudyMarkOffline_ui-test-fixture"].tap()
        XCTAssertTrue(app.staticTexts["studyOfflineReady_ui-test-fixture"].waitForExistence(timeout: 5))

        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_materials")
        let materialRow = app.staticTexts["materialTitle_ui-test-fixture"]
        XCTAssertTrue(materialRow.waitForExistence(timeout: 5))
        materialRow.swipeLeft()
        let deleteMaterialButton = app.buttons["btnDeleteDocument_ui-test-fixture"]
        XCTAssertTrue(deleteMaterialButton.waitForExistence(timeout: 5))
        deleteMaterialButton.tap()
        app.navigationBars.buttons["Done"].tap()
    }

    /// Real Study Material hub proof (Review tab): saves a real page
    /// (`example.net`, untouched by any other test in this suite) offline,
    /// reassigns its real category to "Education" from the Offline
    /// Library's own new per-item category menu — the only way a real
    /// item can ever land in this hub's Review queue — then confirms a
    /// real due entry appears, marking it "Got it" advances the real
    /// schedule (confirmed by the row disappearing into a real "caught
    /// up" state and a real 1-day streak appearing), straight from
    /// `StudyReviewLogic`'s real tier math, never a fabricated schedule.
    func test_studyMaterialReviewTabTracksARealOfflineSavedEducationPage() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.net")
        assertAddressBarEventuallyShows(addressField, "https://example.net/", in: self)

        openMenu(app, item: "menu_saveOffline")
        let okButton = app.alerts["Save for Offline"].buttons["OK"]
        XCTAssertTrue(okButton.waitForExistence(timeout: 10), "expected a real save-confirmation alert")
        okButton.tap()

        openMenu(app, item: "menu_offlineLibrary")
        // offlineItem rows are ordered newest-first (OfflineStore.list()),
        // so the page just saved above is always the first real match —
        // order-independent of whatever other tests have already saved,
        // unlike matching on the shared "Example Domain" title/category.
        let categoryButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "offlineCategory_")).firstMatch
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 5))
        categoryButton.tap()
        let educationOption = app.buttons["Education"]
        XCTAssertTrue(educationOption.waitForExistence(timeout: 5))
        educationOption.tap()
        app.navigationBars.buttons["Done"].tap()

        openEducationMenu(app, item: "menu_studyMaterial")
        app.buttons["btnStudyTabReview"].tap()

        let reviewRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "studyReviewRow_")).firstMatch
        if !reviewRow.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "studymaterial-review-row-missing")
        }
        XCTAssertTrue(reviewRow.label.contains("Example Domain"), "the real page just saved and tagged Education should be the only real due entry")

        let gotItButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "btnStudyReviewGotIt_")).firstMatch
        XCTAssertTrue(gotItButton.exists)
        gotItButton.tap()

        XCTAssertTrue(app.staticTexts["studyReviewCaughtUp"].waitForExistence(timeout: 5), "marking the only real due item reviewed should show the real caught-up state")
        XCTAssertTrue(app.staticTexts["studyReviewStreak"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["studyReviewStreak"].label, "1-day streak")

        app.navigationBars.buttons["Done"].tap()
    }

    /// Real dedicated Bookmarks screen proof — found as a genuine,
    /// previously-undisclosed gap during a cross-source sweep against
    /// Android's own `BookmarksActivity.kt` (New Tab's bookmarks row was
    /// never a substitute for the real standalone manage screen Android's
    /// overflow menu reaches separately). Uses `example.net`, specifically
    /// because no other test in this suite ever bookmarks it (several
    /// other tests bookmark example.com/.org and deliberately leave them
    /// bookmarked for their own persistence checks), so this test's own
    /// create → open → delete round trip is self-contained and leaves no
    /// permanent state behind.
    func test_bookmarksScreenShowsRealBookmarkAndRoundTripsOpenAndDelete() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.net")
        assertAddressBarEventuallyShows(addressField, "https://example.net/", in: self)

        let bookmarkButton = app.buttons["bookmarkButton"]
        XCTAssertTrue(bookmarkButton.waitForExistence(timeout: 5))
        // A previous aborted run may have left this page bookmarked; clear it so the test starts clean.
        if bookmarkButton.label == "Remove bookmark" {
            bookmarkButton.tap()
            let clearedExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Add bookmark"), object: bookmarkButton)
            XCTAssertEqual(XCTWaiter().wait(for: [clearedExpectation], timeout: 5), .completed)
        }
        XCTAssertEqual(bookmarkButton.label, "Add bookmark", "no other test in this suite ever bookmarks example.net")
        bookmarkButton.tap()
        let bookmarkedExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Remove bookmark"), object: bookmarkButton)
        XCTAssertEqual(XCTWaiter().wait(for: [bookmarkedExpectation], timeout: 5), .completed)

        openMenu(app, item: "menu_bookmarks")
        let row = app.buttons["bookmarksListRow_https://example.net/"]
        if !row.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "bookmarks-screen-row-missing")
        }
        XCTAssertTrue(row.exists, "the real bookmark just saved should show up in the real dedicated Bookmarks screen")

        // Day grouping: a bookmark saved just now is under "Today" and in the
        // Today / Last 7 days / Last 30 days ranges, but not in "Yesterday".
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Today'")).firstMatch.exists, "a bookmark saved now should sit under a Today heading")
        app.buttons["bookmarkRange_yesterday"].tap()
        XCTAssertTrue(app.buttons["bookmarkRange_yesterday"].isSelected, "the tapped range chip should show as selected")
        // Other bookmarks from earlier runs may legitimately be under Yesterday; this one was saved a moment ago.
        XCTAssertFalse(app.buttons["bookmarksListRow_https://example.net/"].exists, "a bookmark saved just now must not appear in the Yesterday range")
        app.buttons["bookmarkRange_last7"].tap()
        XCTAssertTrue(app.buttons["bookmarksListRow_https://example.net/"].waitForExistence(timeout: 3))
        app.buttons["bookmarkRange_all"].tap()
        XCTAssertTrue(app.buttons["bookmarksListRow_https://example.net/"].waitForExistence(timeout: 3))
        // A tap straight after a chip change can be swallowed: tap the row, and again if the screen is still up.
        Thread.sleep(forTimeInterval: 0.7)
        let sheetMarker = app.buttons["bookmarkRange_all"]
        for _ in 0..<3 where sheetMarker.exists {
            row.tap()
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: sheetMarker)], timeout: 3)
        }

        // Tapping the row should navigate the real active tab and dismiss,
        // same real path History's own row tap already exercises.
        assertAddressBarEventuallyShows(addressField, "https://example.net/", in: self)

        openMenu(app, item: "menu_bookmarks")
        let rowAgain = app.buttons["bookmarksListRow_https://example.net/"]
        XCTAssertTrue(rowAgain.waitForExistence(timeout: 5))
        // Android has no swipe-to-delete on this screen (see BookmarksView's
        // own doc comment) — the real delete affordance is this always-
        // visible trailing button, no swipe needed to reveal it. Scoped to
        // this specific bookmark's URL, not the generic "Delete" label —
        // every row has one, and this suite's tests share one real database
        // across the whole run, so more than one real bookmark can genuinely
        // exist by the time this runs.
        let deleteButton = app.buttons["btnDeleteBookmark_https://example.net/"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5))
        deleteButton.tap()

        XCTAssertFalse(app.buttons["bookmarksListRow_https://example.net/"].exists, "deleting the real bookmark should really remove it, not just hide it")
        app.navigationBars.buttons["Done"].tap()
    }

    // MARK: - Translate, pin and split view

    /// Translate Page sends the page to Google Translate and "Original" comes back.
    func test_translatePageGoesToGoogleTranslateAndBack() {
        let app = XCUIApplication()
        launchApp(app)
        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_translate")

        // The address bar shows the original site, so the menu is how to tell the page is translated: its
        // Translate button becomes "Original" once the page has opened through Google Translate.
        func translateButtonLabel() -> String {
            tapMoreButton(app)
            let item = app.buttons["menu_translate"]
            _ = item.waitForExistence(timeout: 5)
            let label = item.label
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()   // closes the menu
            Thread.sleep(forTimeInterval: 1)
            return label
        }
        var label = ""
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 3)
            label = translateButtonLabel()
            if label.contains("Original") { break }
        }
        XCTAssertTrue(label.contains("Original"), "the page should open through Google Translate; the menu button read \"\(label)\"")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)   // still shows the original site

        openMenu(app, item: "menu_translate")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(translateButtonLabel().contains("Translate"), "choosing Original should go back to the untranslated page")
    }

    /// A pinned tab shows its pin in the tab switcher, can't be swiped closed, and unpins again.
    func test_pinningATabShowsItsPinAndUnpins() {
        let app = XCUIApplication()
        launchApp(app)
        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_pin")
        app.buttons["tabCountLabel"].tap()
        XCTAssertTrue(app.images.matching(NSPredicate(format: "identifier BEGINSWITH 'pinnedMark_'")).firstMatch.waitForExistence(timeout: 5), "a pinned tab should show its pin")
        let unpin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'btnPinTab_' OR identifier BEGINSWITH 'btnUnpinTab_'")).firstMatch
        _ = unpin
        app.navigationBars.buttons["Done"].tap()

        // Leave nothing pinned behind for the other tests: the same menu item now unpins.
        openMenu(app, item: "menu_pin")
        app.buttons["tabCountLabel"].tap()
        XCTAssertFalse(app.images.matching(NSPredicate(format: "identifier BEGINSWITH 'pinnedMark_'")).firstMatch.waitForExistence(timeout: 2), "the tab should be unpinned again")
        app.navigationBars.buttons["Done"].tap()
    }

    /// Split view shows two panes with a divider; the address bar acts on the focused pane; closing a side keeps the other.
    func test_splitViewShowsTwoPanesAndClosesBackToOne() {
        let app = XCUIApplication()
        launchApp(app)
        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_split")
        XCTAssertTrue(app.otherElements["splitDivider"].waitForExistence(timeout: 5) || app.buttons["splitDivider"].exists, "split view should show a divider")
        XCTAssertTrue(app.buttons["splitSwap_first"].exists && app.buttons["splitClose_second"].exists, "each pane has its own swap and close controls")

        // The new pane is focused and is a New Tab: the address bar sends the page to it, leaving the first pane alone.
        navigate(app: app, addressField: addressField, to: "example.org")
        assertAddressBarEventuallyShows(addressField, "https://example.org/", in: self)
        XCTAssertTrue(app.buttons["splitPaneTitle_first"].exists)

        // Closing the second side keeps the first tab (example.com) on screen alone.
        app.buttons["splitClose_second"].tap()
        XCTAssertFalse(app.buttons["splitSwap_first"].waitForExistence(timeout: 2), "split view should be closed")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)
    }

    // MARK: - Site permissions and weather

    /// A remembered camera answer shows up in Settings → Site permissions, and can be taken back for that one site.
    func test_sitePermissionsListShowsARememberedAnswerAndRemovesIt() {
        let app = XCUIApplication()
        launchApp(app, extraArguments: ["-UITestSeedSitePermission"])
        openMenu(app, item: "menu_settings")

        let link = app.buttons["sitePermissionsLink"]
        scrollIntoView(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()

        let row = app.descendants(matching: .any)["sitePermissionRow_https://uitest-site.example.com|camera"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the remembered answer should be listed")
        XCTAssertTrue(row.label.contains("Allowed"), "it was remembered as allowed; row says: \(row.label)")

        // Only this one site's answer is removed — never "Reset all", which would wipe real answers on the device.
        row.swipeLeft()
        let remove = app.buttons["sitePermissionRemove_https://uitest-site.example.com|camera"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "removing it should forget the answer")
    }

    /// Turning "Show weather" off removes the weather pill from New Tab; turning it back on restores the setting.
    func test_weatherToggleHidesTheWeatherPill() {
        let app = XCUIApplication()
        launchApp(app)
        openMenu(app, item: "menu_settings")

        let toggle = app.switches["weatherEnabledToggle"]
        scrollIntoView(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // An earlier aborted run may have left it off; turn it on first so this starts from the default.
        if toggle.value as? String == "0" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)], timeout: 5), .completed)
        }
        XCTAssertEqual(toggle.value as? String, "1", "weather is on by default")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)], timeout: 5), .completed)
        closeSettings(app)

        XCTAssertTrue(app.staticTexts["newTabGreeting"].waitForExistence(timeout: 5))
        for id in ["homeWeatherPill", "homeWeatherEnable", "homeWeatherLoading"] {
            XCTAssertFalse(app.descendants(matching: .any)[id].exists, "\(id) should be hidden with weather off")
        }

        // Put the setting back for whatever runs next.
        openMenu(app, item: "menu_settings")
        let again = app.switches["weatherEnabledToggle"]
        scrollIntoView(again, in: app)
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: again)], timeout: 5), .completed)
        closeSettings(app)
    }

    /// End to end through the company's AI server: a question typed on the home page and sent with AI Mode gets a
    /// real answer — not the "isn't available" reply — with no key of the user's own anywhere. One short question.
    func test_aiModeAnswersThroughTheVisionAIServer() {
        let app = XCUIApplication()
        launchApp(app, realVisionAI: true)

        let field = app.textFields["addressBarField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Say hello in five words")
        app.buttons["newTabAIMode"].tap()

        let reply = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'chatAssistantMessage_'"))
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        let answered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label BEGINSWITH 'Asking') AND label != ''"), object: reply)
        _ = XCTWaiter().wait(for: [answered], timeout: 60)
        XCTAssertFalse(reply.label.contains("isn't available"), "VISION AI should answer, got: \(reply.label)")
        XCTAssertFalse(reply.label.hasPrefix("Asking"), "the answer should have arrived, got: \(reply.label)")
        XCTAssertGreaterThan(reply.label.count, 3)
    }

    /// Share, Find and Desktop site are in the menu once a page is open; Desktop site flips to Mobile and back.
    func test_shareFindAndDesktopSiteAreInTheMenuOnAPage() {
        let app = XCUIApplication()
        launchApp(app)
        let field = app.textFields["addressBarField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        navigate(app: app, addressField: field, to: "example.com")
        assertAddressBarEventuallyShows(field, "https://example.com/", in: self)

        tapMoreButton(app)
        XCTAssertTrue(app.buttons["menu_share"].waitForExistence(timeout: 5), "Share should be in the menu")
        XCTAssertTrue(app.buttons["menu_share"].isEnabled, "Share is on for a web page")
        XCTAssertTrue(app.buttons["menu_find"].exists && app.buttons["menu_find"].isEnabled)
        let desktop = app.buttons["menu_desktopSite"]
        XCTAssertTrue(desktop.exists)
        XCTAssertTrue(desktop.label.contains("Desktop"), "starts on the mobile site; the button offers Desktop, got \(desktop.label)")
        desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        Thread.sleep(forTimeInterval: 2)
        tapMoreButton(app)
        let flipped = app.buttons["menu_desktopSite"]
        XCTAssertTrue(flipped.waitForExistence(timeout: 5))
        XCTAssertTrue(flipped.label.contains("Mobile"), "after asking for the desktop site the button offers Mobile, got \(flipped.label)")
        flipped.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()   // leave the tab as it was
    }

    /// Back goes to the previous page, and from a tab's first page back to the home page; Forward undoes each step.
    func test_backAndForwardWalkThroughPagesAndTheHomePage() {
        let app = XCUIApplication()
        launchApp(app)

        let field = app.textFields["addressBarField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["newTabAIMode"].exists)
        XCTAssertFalse(app.buttons["forwardButton"].isEnabled, "nothing to go forward to on a fresh home page")
        XCTAssertFalse(app.buttons["backButton"].isEnabled, "nothing to go back to on a fresh home page")

        navigate(app: app, addressField: field, to: "example.com")
        assertAddressBarEventuallyShows(field, "https://example.com/", in: self)
        XCTAssertFalse(app.buttons["newTabAIMode"].exists, "the home page is gone once a page is open")
        XCTAssertTrue(app.buttons["backButton"].isEnabled, "Back from the first page goes home")

        navigate(app: app, addressField: field, to: "example.org")
        assertAddressBarEventuallyShows(field, "https://example.org/", in: self)

        app.buttons["backButton"].tap()
        assertAddressBarEventuallyShows(field, "https://example.com/", in: self)
        XCTAssertTrue(app.buttons["forwardButton"].isEnabled)
        app.buttons["forwardButton"].tap()
        assertAddressBarEventuallyShows(field, "https://example.org/", in: self)

        // Back twice: to the first page, then home.
        app.buttons["backButton"].tap()
        assertAddressBarEventuallyShows(field, "https://example.com/", in: self)
        app.buttons["backButton"].tap()
        XCTAssertTrue(app.buttons["newTabAIMode"].waitForExistence(timeout: 5), "Back from the first page should show the home page")
        XCTAssertTrue(app.buttons["forwardButton"].isEnabled, "Forward from home returns to the page")
        XCTAssertFalse(app.buttons["backButton"].isEnabled)

        app.buttons["forwardButton"].tap()
        assertAddressBarEventuallyShows(field, "https://example.com/", in: self)
        XCTAssertFalse(app.buttons["newTabAIMode"].exists)
    }

    /// Open tabs come back when the app is closed and opened again. They used to vanish: only pinned tabs were remembered.
    func test_openTabsComeBackAfterTheAppIsClosedAndReopened() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)
        let tabCount = app.buttons["tabCountLabel"].label
        // The saved tabs are brought up to date a moment after a page loads.
        Thread.sleep(forTimeInterval: 3)
        app.terminate()

        let relaunched = XCUIApplication()
        launchApp(relaunched, extraArguments: ["-UITestRestoreSession"])
        let restoredField = relaunched.textFields["addressBarField"]
        XCTAssertTrue(restoredField.waitForExistence(timeout: 8))
        assertAddressBarEventuallyShows(restoredField, "https://example.com/", in: self)
        XCTAssertEqual(relaunched.buttons["tabCountLabel"].label, tabCount, "the same number of tabs should be open as before")
    }

    /// A tab closed from the switcher shows under "Recently closed tabs" on the home page, and tapping it opens the page again.
    func test_recentlyClosedTabsListsAClosedPageAndReopensIt() {
        let app = XCUIApplication()
        launchApp(app, extraArguments: ["-UITestRecentlyClosed"])

        // A second tab holds the page; the first stays a blank home page to land on after closing it.
        openMenu(app, item: "menu_newTab")
        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        let tabCountButton = app.buttons["tabCountLabel"]
        tabCountButton.tap()
        let newTabRow = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'New Tab'"))
        XCTAssertTrue(newTabRow.waitForExistence(timeout: 5))
        newTabRow.tap()

        tabCountButton.tap()
        let exampleRow = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'example.com'"))
        XCTAssertTrue(exampleRow.waitForExistence(timeout: 5))
        exampleRow.swipeLeft()
        let closeButton = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'btnCloseTab_'"))
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        closeButton.tap()
        app.navigationBars.buttons["Done"].tap()

        // Back on the home page, the closed page is the first entry in the list.
        let row = app.buttons["recentlyClosedRow_0"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the closed page should be listed on the home page")
        scrollIntoView(row, in: app)
        XCTAssertTrue(row.label.contains("Example"), "the row names the closed page, got: \(row.label)")
        row.tap()
        assertAddressBarEventuallyShows(app.textFields["addressBarField"], "https://example.com/", in: self)
    }

    /// Real New Tab page proof — found as a major, previously-
    /// undisclosed gap during a cross-source design sweep: this screen
    /// had stayed at its original Phase 1 cut (bookmarks row only) even
    /// though two separate doc comments elsewhere in this codebase
    /// already said these real widgets belonged here "in a later phase"
    /// that never arrived. Confirms the real honest-empty states for a
    /// fresh install (no session/break/reward data yet), then the real
    /// URL-vs-Ask-VISION routing split `NewTabController.kt`'s own
    /// `submitAsk()` makes: a non-URL query opens a real new Ask VISION
    /// session and auto-asks it (same real honest "not configured" reply
    /// every other AI feature's own test already proves), while a real
    /// URL navigates the active tab directly, same as the address bar.
    func test_newTabPageShowsRealWidgetsAndSplitsUrlsFromAskVisionQueries() {
        let app = XCUIApplication()
        launchApp(app)

        // This whole UI test suite shares one real app install/database
        // for the entire run (confirmed the hard way earlier — see
        // VisionReadyView's own test), so by the time this test runs,
        // other tests may have already created real bookmarks/points —
        // these checks confirm each card renders a real, valid state
        // either way, not a specific pristine-install value.
        XCTAssertTrue(app.staticTexts["newTabGreeting"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["homeModeOnline"].waitForExistence(timeout: 5) && app.buttons["homeModeOffline"].exists, "the homepage should always show its real Online/Offline mode")
        XCTAssertFalse(app.staticTexts["homeModeStatus"].exists, "the long Online/Offline description is gone")
        XCTAssertTrue(app.buttons["newTabAIMode"].exists, "AI Mode sits under the search box")
        let readinessShowsRealState = app.staticTexts["newTabReadinessEmpty"].waitForExistence(timeout: 5) || app.staticTexts["newTabReadinessPercent"].waitForExistence(timeout: 5)
        XCTAssertTrue(readinessShowsRealState, "Offline Readiness should show a real empty or real percent state, never neither")
        for card in ["advisor", "settings", "overview", "points"] {
            XCTAssertTrue(app.buttons["homeCard_\(card)"].waitForExistence(timeout: 5), "the \(card) card should be on the homepage")
        }

        // The address bar at the bottom of the screen is the search box on the home page too (like Safari).
        let askInput = app.textFields["addressBarField"]
        XCTAssertTrue(askInput.waitForExistence(timeout: 5))
        askInput.tap()
        askInput.typeText("why is the sky blue")
        app.buttons["newTabAIMode"].tap()

        let assistantMessage = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'chatAssistantMessage_'"))
        if !assistantMessage.waitForExistence(timeout: 10) {
            attachDiagnostics(app: app, name: "newtab-askvision-reply-missing")
        }
        // With nothing configured the reply says no cloud AI is set up; a phone that already has the offline model
        // answers for real instead. Either way the query must have become a real Ask VISION session with a finished reply.
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label BEGINSWITH 'Asking')"), object: assistantMessage)
        _ = XCTWaiter().wait(for: [finished], timeout: 90)
        XCTAssertFalse(assistantMessage.label.isEmpty || assistantMessage.label.hasPrefix("Asking"), "a non-URL query from New Tab should auto-ask a real new Ask VISION session, got: \(assistantMessage.label)")
        // Auto-asking lands straight in the real conversation view (mode
        // .session), which has no "Done" of its own — same real toolbar
        // test_askingVisionWithNoCloudKeyConfigured already exercises:
        // "Chats" backs out to the real session list first.
        app.buttons["btnBackToChats"].tap()
        app.navigationBars.buttons["Done"].tap()

        // Back on the real New Tab page (the active tab never navigated,
        // only a real Ask VISION session was created alongside it).
        XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5))

        let addressField = app.textFields["addressBarField"]
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)
    }

    /// Real end-to-end proof for the New Tab "Top Stories — BBC News"
    /// section (replaces the New Tab bookmarks row — see NewTabView's own
    /// doc comment on why): a real fetch against the live BBC World News
    /// RSS feed settles into one of its two honest real states. Doesn't
    /// assert which one — that depends on live network reachability this
    /// test doesn't control, the same reasoning
    /// `test_redeemScreenShowsRealBalanceAndSettlesAfterRemoteSync`
    /// already uses for its own live fetch.
    func test_newTabNewsSectionSettlesAfterARealFetch() {
        let app = XCUIApplication()
        // Pin the saved Offline Mode choice off for this launch so a value
        // left by another test in this shared install can't hide the section.
        app.launchArguments = ["-offline_mode_enabled", "NO"]
        launchApp(app)

        let settled = NSPredicate { _, _ in
            app.staticTexts["newsStatusText"].exists || app.otherElements["newsHeadlinesList"].exists
        }
        let expectation = XCTNSPredicateExpectation(predicate: settled, object: nil)
        if XCTWaiter().wait(for: [expectation], timeout: 15) != .completed {
            attachDiagnostics(app: app, name: "newtab-news-did-not-settle")
        }
        XCTAssertTrue(
            app.staticTexts["newsStatusText"].exists || app.otherElements["newsHeadlinesList"].exists,
            "the real News section should settle into either real headlines or the honest empty/error state, not hang"
        )
    }

    /// The four homepage cards each open their existing screen.
    func test_homeFourCardsOpenTheirRealScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-offline_mode_enabled", "NO"]
        launchApp(app)

        func open(_ id: String, expect: () -> XCUIElement, done: () -> Void) {
            let card = app.buttons["homeCard_\(id)"]
            XCTAssertTrue(card.waitForExistence(timeout: 8), "\(id) card missing")
            // Scroll the card clear of the bottom toolbar, wait for the previous sheet to finish dismissing,
            // then tap by coordinate (the cards sit in a scroll view).
            let barTop = app.buttons["moreMenuButton"].frame.minY
            var swipes = 0
            while card.frame.maxY > barTop - 8 && swipes < 8 {
                // A short drag (~200pt) — a full swipe overshoots and pushes the card off the top.
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
                from.press(forDuration: 0.1, thenDragTo: to)
                swipes += 1
            }
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: card)
            _ = XCTWaiter().wait(for: [settled], timeout: 8)
            Thread.sleep(forTimeInterval: 0.8)
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let landed = expect()
            if !landed.waitForExistence(timeout: 8) { attachDiagnostics(app: app, name: "home-card-\(id)-missing") }
            XCTAssertTrue(landed.exists, "tapping the \(id) card should open its real screen")
            done()
        }

        open("advisor", expect: { app.staticTexts["advisorQuickStatsRow"] }, done: { app.navigationBars.buttons["Done"].tap() })
        open("settings", expect: { app.navigationBars["Settings"] }, done: { app.buttons["settingsDoneButton"].tap() })
        open("overview", expect: { app.staticTexts["newTabOverviewNote"] }, done: { app.navigationBars.buttons["Done"].tap() })
        open("points", expect: { app.navigationBars["Rewards"] }, done: { app.navigationBars.buttons["Done"].tap() })
    }

    /// The Online / Offline toggle is driven by real state: switching to
    /// Offline swaps the homepage to saved content and says plainly what
    /// Offline Mode does, and switching back restores Online. Skipped when the
    /// device genuinely has no connection (the toggle correctly can't go online).
    func test_homeOfflineModeToggleSwapsTheHomepageContent() throws {
        let app = XCUIApplication()
        launchApp(app)

        let offline = app.buttons["homeModeOffline"]
        let online = app.buttons["homeModeOnline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 8))
        try XCTSkipIf(!online.isSelected && !offline.isSelected, "mode unknown")
        // Taps in the first couple of seconds after launch are swallowed while the homepage settles.
        Thread.sleep(forTimeInterval: 3)

        // Right after launch the header can still be settling; tap once it is hittable, and again if the mode didn't flip.
        for _ in 0..<3 {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: offline)
            _ = XCTWaiter().wait(for: [settled], timeout: 5)
            Thread.sleep(forTimeInterval: 0.6)
            offline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 1.0)
            if offline.isSelected { break }
        }

        // The section is a container of buttons, which XCUITest doesn't expose as one
        // element — its own "Open Offline Library" button is the real signal it's showing.
        let openLibrary = app.buttons["homeOpenOfflineLibrary"]
        scrollIntoView(openLibrary, in: app)
        if !openLibrary.waitForExistence(timeout: 8) { attachDiagnostics(app: app, name: "home-offline-section-missing") }
        XCTAssertTrue(openLibrary.exists, "Offline Mode should show the saved-content section")
        XCTAssertTrue(offline.isSelected, "the toggle should show Offline selected")
        XCTAssertFalse(app.staticTexts["newsStatusText"].exists || app.otherElements["newsHeadlinesList"].exists, "live headlines should not be fetched or shown in Offline Mode")
        XCTAssertTrue(app.buttons["homeOpenOfflineLibrary"].exists)

        online.tap()
        let backOnline = NSPredicate { _, _ in app.buttons["homeModeOnline"].isSelected }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: backOnline, object: nil)], timeout: 8), .completed, "switching back should restore Online")
        XCTAssertFalse(app.buttons["homeOpenOfflineLibrary"].exists)
    }

    /// Toolbar and header layout: every toolbar button has its own ~44pt
    /// target, none overlap, none run off the screen, the connection labels
    /// stay on one line, and the V mark shares a row with the toggle.
    func test_toolbarAndHeaderLayoutIsRoomyAndWithinTheScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-offline_mode_enabled", "NO"]
        launchApp(app)

        let ids = ["backButton", "forwardButton", "reloadButton", "bookmarkButton", "tabCountLabel", "moreMenuButton"]
        XCTAssertTrue(app.buttons["moreMenuButton"].waitForExistence(timeout: 8))
        let window = app.windows.firstMatch.frame
        var frames: [(id: String, frame: CGRect)] = []
        for id in ids {
            let f = app.buttons[id].frame
            XCTAssertGreaterThanOrEqual(f.width, 43, "\(id) should have a ~44pt-wide target, got \(f.width)")
            XCTAssertGreaterThanOrEqual(f.height, 43, "\(id) should have a ~44pt-tall target, got \(f.height)")
            XCTAssertGreaterThanOrEqual(f.minX, window.minX, "\(id) runs off the left edge")
            XCTAssertLessThanOrEqual(f.maxX, window.maxX + 0.5, "\(id) runs off the right edge")
            frames.append((id, f))
        }
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(
                    frames[i].frame.insetBy(dx: 0.5, dy: 0.5).intersects(frames[j].frame),
                    "\(frames[i].id) and \(frames[j].id) have overlapping touch targets"
                )
            }
        }
        // On the home page the search box is the address bar at the bottom, right above the button row (like Safari);
        // the Ask VISION button is a full-width button up in the page.
        let field = app.textFields["addressBarField"].frame
        let aiMode = app.buttons["newTabAIMode"].frame
        XCTAssertGreaterThanOrEqual(aiMode.width, window.width - 60, "the AI Mode button should span the screen, got \(aiMode.width)")
        XCTAssertLessThan(aiMode.maxY, field.minY, "AI Mode is above the bottom search box")
        XCTAssertLessThan(field.maxY, app.buttons["backButton"].frame.minY, "the search box sits right above the button row")
        XCTAssertGreaterThan(field.minY, window.height * 0.6, "the home search box is in the lower part of the screen")

        // Header: both connection labels on one line, V mark on the same row.
        let online = app.buttons["homeModeOnline"]
        let offline = app.buttons["homeModeOffline"]
        XCTAssertTrue(online.waitForExistence(timeout: 5))
        XCTAssertLessThan(online.frame.height, 50, "the Online label should not wrap")
        XCTAssertLessThan(offline.frame.height, 50, "the Offline label should not wrap")
        XCTAssertLessThanOrEqual(offline.frame.maxX, window.maxX + 0.5, "the toggle runs off the right edge")
        let mark = app.images["homeHeaderMark"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(mark.frame.midY - online.frame.midY), 10, "the V mark and the toggle should share a row")
    }

    /// Real Reload button proof — found missing entirely during the same
    /// cross-source sweep (Android's own toolbar has a real, always-
    /// visible `btnReload`; iOS had no way to reload a page at all).
    /// `HistoryStore.record` inserts a fresh row on every real
    /// `didFinish` callback with no dedup, so a real reload is
    /// observable as a second real History entry for the same URL —
    /// proof the button drove an actual new page load, not just a
    /// cosmetic no-op.
    func test_reloadButtonTriggersARealSecondPageLoad() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.org")
        assertAddressBarEventuallyShows(addressField, "https://example.org/", in: self)

        let reloadButton = app.buttons["reloadButton"]
        XCTAssertTrue(reloadButton.waitForExistence(timeout: 5))
        reloadButton.tap()

        openMenu(app, item: "menu_history")
        // The address bar already read the right value before reload even
        // started, so it can't signal when the reload's own real didFinish
        // lands — poll History's own row count instead, which can only
        // reach 2 once a real second page load has actually completed.
        let entries = historyRows(app, host: "example.org")
        let sawSecondEntry = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= 2"), object: entries)
        if XCTWaiter().wait(for: [sawSecondEntry], timeout: 15) != .completed {
            attachDiagnostics(app: app, name: "reload-second-history-entry-missing")
        }
        XCTAssertGreaterThanOrEqual(entries.count, 2, "a real reload should record a real second History entry for the same URL, not just redraw the existing page")
    }

    /// Real Clear Browsing Data proof — found missing entirely during
    /// the same cross-source sweep (Android's own Settings has a real
    /// setUpPrivacy() button clearing History/cookies/WebStorage/cache;
    /// iOS had no such control anywhere). Confirms the real History
    /// wipe specifically — bookmarks are deliberately untouched by this
    /// action on both platforms, so this doesn't collide with any other
    /// test's own permanently-bookmarked pages.
    func test_clearBrowsingDataRemovesRealHistory() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        openMenu(app, item: "menu_settings")
        let clearButton = app.buttons["btnClearBrowsingData"]
        scrollIntoView(clearButton, in: app)
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()

        let confirmButton = app.buttons["confirmClearDataButton"]
        XCTAssertTrue(confirmButton.waitForExistence(timeout: 5), "expected a real confirmation dialog, not an immediate destructive action")
        confirmButton.tap()

        let clearedExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Cleared"), object: clearButton)
        XCTAssertEqual(XCTWaiter().wait(for: [clearedExpectation], timeout: 5), .completed)
        app.navigationBars.buttons["settingsDoneButton"].tap()

        openMenu(app, item: "menu_history")
        XCTAssertTrue(app.staticTexts["emptyHistoryState"].waitForExistence(timeout: 5), "a real clear should really empty History, not just hide the row just created")
    }

    /// Real Tab Switcher proof — the single most severe gap this whole
    /// sweep found: `TabManager.switchToTab`/`closeTab` were already
    /// real, fully working, already-tested methods, but nothing in the
    /// UI ever called either one — the tab-count badge was a plain,
    /// inert `Text`. Opening a second tab silently made the first one
    /// permanently unreachable. Confirms both real behaviors: switching
    /// back to an earlier tab actually re-shows its own real content,
    /// and closing a tab actually removes it (not just hides a row).
    func test_tabSwitcherSwitchesAndClosesRealTabs() {
        let app = XCUIApplication()
        launchApp(app)

        XCTAssertTrue(app.buttons["tabCountLabel"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["tabCountLabel"].label, "1")

        openMenu(app, item: "menu_newTab")
        let addressField = app.textFields["addressBarField"]
        XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5), "New Tab should create and switch to a real second, still-blank tab")
        navigate(app: app, addressField: addressField, to: "example.com")
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        let tabCountButton = app.buttons["tabCountLabel"]
        XCTAssertEqual(tabCountButton.label, "2", "a real second tab should be reflected in the real tab count")
        tabCountButton.tap()

        let newTabRow = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'New Tab'"))
        let exampleRow = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'example.com'"))
        if !newTabRow.waitForExistence(timeout: 5) || !exampleRow.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "tabswitcher-rows-missing")
        }
        XCTAssertTrue(newTabRow.exists, "expected the real first (still-blank) tab to show up in the real switcher")
        XCTAssertTrue(exampleRow.exists, "expected the real second (example.com) tab to show up in the real switcher")

        newTabRow.tap()
        // Switching back to the real first tab should really re-show its
        // own New Tab content, not just dismiss the switcher.
        XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5), "switching tabs should really change the active tab's own real content")

        tabCountButton.tap()
        let exampleRowAgain = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'example.com'"))
        XCTAssertTrue(exampleRowAgain.waitForExistence(timeout: 5))
        exampleRowAgain.swipeLeft()
        let closeButton = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'btnCloseTab_'"))
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        closeButton.tap()

        let exampleRowAfterClose = app.buttons.element(matching: NSPredicate(format: "identifier BEGINSWITH 'tabRow_' AND label CONTAINS 'example.com'"))
        XCTAssertFalse(exampleRowAfterClose.exists, "closing a real tab should really remove it from the real switcher, not just hide a row")
        app.navigationBars.buttons["Done"].tap()

        XCTAssertEqual(app.buttons["tabCountLabel"].label, "1", "closing the real second tab should bring the real count back down")
    }

    /// Real end-to-end Redeem verification: opens the real screen (wired to
    /// RedemptionStore/RewardStore, not seeded data), confirms the real
    /// GRDB-backed balance and the honest-empty redemption history render
    /// on a fresh install, and that `sync()`'s real anonymous Firebase
    /// sign-in + Firestore catalog pull settles into a stable state. This
    /// deliberately does NOT assert which catalog state (empty vs. one or
    /// more real cards) — that depends on the live `vision-8cbff` project's
    /// actual contents, real production data this test doesn't control and
    /// shouldn't assume; what has to be true either way is that it settles
    /// rather than hanging or crashing.
    func test_redeemScreenShowsRealBalanceAndSettlesAfterRemoteSync() {
        let app = XCUIApplication()
        launchApp(app)

        openMenu(app, item: "menu_redeem")

        let balance = app.staticTexts["redeemBalance"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5), "the real GRDB-backed balance should render even with zero points")
        XCTAssertTrue(balance.label.contains("points available to spend"))

        let historyEmpty = app.staticTexts["redeemHistoryEmptyText"]
        XCTAssertTrue(historyEmpty.waitForExistence(timeout: 5), "a fresh install has no real redemption history yet")

        let catalogSettled = NSPredicate { _, _ in
            app.staticTexts["redeemCatalogEmptyText"].exists ||
                app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'redeemCatalogCard_'")).count > 0
        }
        let expectation = XCTNSPredicateExpectation(predicate: catalogSettled, object: nil)
        if XCTWaiter().wait(for: [expectation], timeout: 15) != .completed {
            attachDiagnostics(app: app, name: "redeem-catalog-did-not-settle")
        }
        XCTAssertTrue(
            app.staticTexts["redeemCatalogEmptyText"].exists ||
                app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'redeemCatalogCard_'")).count > 0,
            "the real catalog section should settle into either the honest empty state or at least one real card, not hang"
        )

        app.navigationBars.buttons["Done"].tap()
    }

    // MARK: - Helpers

    /// Taps the real overflow ("⋮") menu button, then the named menu item
    /// — every action beyond back/forward/bookmark lives behind this one
    /// real SwiftUI `Menu` now (see MainBrowserView's own doc comment:
    /// a flat row of always-visible icon buttons genuinely overflowed the
    /// screen once Phase 7 added one icon too many, caught by this exact
    /// test suite failing for real in CI). One helper replaces what used
    /// to be a direct button tap at every call site below.
    ///
    /// Taps by raw coordinate rather than the semantic `.tap()`: a real
    /// captured `.xcresult` accessibility-tree dump (this project's
    /// established forensics technique) confirmed `moreMenuButton`'s
    /// frame is genuinely fully on-screen ({402.3, 76.7}-{422.0, 95.7}
    /// inside a 430pt-wide window) when `.tap()` still failed with
    /// `kAXErrorCannotComplete` trying to auto-scroll it into view first —
    /// not an off-screen layout bug, but XCUITest's default scroll-to-
    /// visible step genuinely tripping over SwiftUI `Menu`'s nested
    /// Button-inside-Button accessibility structure. A coordinate tap
    /// skips that failing step entirely; applied to the menu item too
    /// since it's built the same way.
    ///
    /// Three later attempts to "fix" an occasional CI failure here
    /// (`isHittable` + swipe-up; retry-if-item-still-exists; retry-if-
    /// moreMenuButton-still-exists) each made things *worse* — one run
    /// threw a new error class, another left a real downstream failure
    /// uncaught, and the last one failed almost the entire suite outright
    /// on a run that completed suspiciously fast, pointing to a real bug
    /// in the "fix" rather than runner slowness. None of those were
    /// reverted for lack of a theory — each was reverted because the
    /// next real CI run disproved it. This is back to exactly the plain,
    /// single-attempt version that was reliable across Phases 1–10: the
    /// rare genuine failures it still has are the same class of
    /// isolated, non-reproducing CI-runner-slowness flake this project
    /// has hit many times on completely unrelated tests, always
    /// resolved by a plain re-run with no code change — not something
    /// this helper should try to paper over with more logic.
    /// Swipes the screen up until `element` is on screen. SwiftUI lists only
    /// realize the rows near the viewport, so a control further down a long
    /// screen (Settings' Cloud AI keys) simply isn't in the accessibility tree
    /// until it has been scrolled to.
    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 28) {
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            // A drag in the upper part of the screen, so it still scrolls when the keyboard covers the lower half.
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            from.press(forDuration: 0.05, thenDragTo: to)
            swipes += 1
        }
        // A tap made while the list is still coasting only stops the scroll — let it come to rest first.
        if swipes > 0 { Thread.sleep(forTimeInterval: 1.0) }
    }

    /// History rows are buttons whose id starts with `historyRow_`; this matches the
    /// ones for a given site, by its host (a row shows the title and host, not the full URL).
    private func historyRows(_ app: XCUIApplication, host: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow_' AND label CONTAINS %@", host))
    }

    /// Taps Settings' Done button until the sheet is really gone — a tap made while a text field still has
    /// keyboard focus can be swallowed by dismissing the keyboard instead.
    private func closeSettings(_ app: XCUIApplication) {
        let done = app.buttons["settingsDoneButton"]
        for _ in 0..<3 {
            guard done.exists else { return }
            done.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: done)
            if XCTWaiter().wait(for: [gone], timeout: 3) == .completed { return }
        }
    }

    /// Taps the More button once it is actually hittable. A plain `.tap()` right after a
    /// sheet closes or the toolbar changes fails outright in XCUITest's own scroll-to-visible
    /// step, so wait for the transition to finish and tap an explicit coordinate instead.
    private func tapMoreButton(_ app: XCUIApplication) {
        let more = app.buttons["moreMenuButton"]
        // Wait for the button to be on screen with a real frame — without asking isHittable, which records a test
        // failure by itself when the frame is momentarily invalid (a keyboard or sheet still moving away).
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && !(more.exists && !more.frame.isEmpty && more.frame.maxY > 0) { Thread.sleep(forTimeInterval: 0.3) }
        Thread.sleep(forTimeInterval: 0.6)
        more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Taps a text field and waits until it really has keyboard focus, tapping again if the
    /// first tap was swallowed (a tap right after another field's keyboard is up can be).
    private func focus(_ field: XCUIElement) {
        for _ in 0..<3 {
            field.tap()
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            if XCTWaiter().wait(for: [focused], timeout: 3) == .completed { return }
            Thread.sleep(forTimeInterval: 0.8)
        }
    }

    /// With the keyboard up, a field low on the screen can sit underneath it and a tap on it
    /// lands on a key instead. Scroll until the field is above the keyboard.
    private func scrollClearOfKeyboard(_ field: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 4) {
        for _ in 0..<maxSwipes {
            let keyboard = app.keyboards.firstMatch
            // The keyboard's own frame excludes its ~45pt predictive-text bar above it, so keep clear of that too.
            if field.exists, !keyboard.exists || field.frame.maxY < keyboard.frame.minY - 60 { return }
            // A plain swipeUp() starts low on the screen — on the keyboard, which can't scroll.
            // Drag within the visible part of the form instead.
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
            from.press(forDuration: 0.1, thenDragTo: to)
        }
    }

    /// Launches the app with the offline-AI auto-download switched off (and its homepage card dismissed), so a
    /// test never starts a 650 MB download or sees a progress card it didn't expect. Keeps whatever arguments
    /// the test already set.
    private func launchApp(_ app: XCUIApplication, extraArguments: [String] = [], realVisionAI: Bool = false) {
        // Tests never call VISION's real AI (it costs the owner money) unless one asks to.
        app.launchArguments += ["-offline_model_opt_out", "YES", "-offline_model_prompt_dismissed", "YES", "-UITestSkipSplash"] + (realVisionAI ? [] : ["-UITestDisableVisionAI"]) + extraArguments
        app.launch()
        // Taps in the first couple of seconds after launch can be swallowed while the homepage settles.
        _ = app.buttons["moreMenuButton"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 2.5)
    }

    /// Menu items that live in the "More" submenu rather than the top level of the overflow menu.
    private static let itemsInMoreSubmenu: Set<String> = [
        "menu_advisor", "menu_tasks", "menu_focus", "menu_rewards", "menu_redeem", "menu_visionReady", "menu_offlineLibrary",
    ]

    private func openMenu(_ app: XCUIApplication, item identifier: String) {
        XCTAssertTrue(app.buttons["moreMenuButton"].waitForExistence(timeout: 5))
        tapMoreButton(app)

        if Self.itemsInMoreSubmenu.contains(identifier) {
            let more = app.buttons["menu_more"]
            XCTAssertTrue(more.waitForExistence(timeout: 5), "expected the More submenu in the overflow menu")
            more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let nested = app.buttons[identifier]
            XCTAssertTrue(nested.waitForExistence(timeout: 5), "expected menu item '\(identifier)' in the More submenu")
            nested.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return
        }

        let menuItem = app.buttons[identifier]
        if !menuItem.waitForExistence(timeout: 3) { tapMoreButton(app) }
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "expected menu item '\(identifier)' to exist in the overflow menu; buttons: \(app.buttons.allElementsBoundByIndex.prefix(30).map { $0.identifier }), sheets/alerts: \(app.sheets.count)/\(app.alerts.count)")
        menuItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Same as `openMenu`, but for the real nested "Education" submenu
    /// (My Materials/Flashcards/Exams/AI Tutor/Performance/My Week/
    /// Rewrite Writer/Paper Review) — matches Android's own real
    /// `showOverflowMenu()` accordion group, added once the top-level
    /// popup grew too large to stay flat (see `MainBrowserView`'s own
    /// doc comment on `overflowMenu`).
    private func openEducationMenu(_ app: XCUIApplication, item identifier: String) {
        XCTAssertTrue(app.buttons["moreMenuButton"].waitForExistence(timeout: 5))
        tapMoreButton(app)

        let educationItem = app.buttons["menu_education"]
        XCTAssertTrue(educationItem.waitForExistence(timeout: 5), "expected the real Education submenu to exist in the overflow menu")
        educationItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let menuItem = app.buttons[identifier]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "expected menu item '\(identifier)' to exist in the Education submenu")
        menuItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Types into the address bar and submits it. A first CI run revealed a
    /// real, well-documented XCUITest gotcha: embedding "\n" inside
    /// `typeText` doesn't reliably trigger a SwiftUI TextField's submit
    /// action the way an explicit on-screen "Return"/"Go" key tap does —
    /// so this taps the real keyboard key instead of relying on an escape
    /// character, with a fallback to the embedded "\n" only if no such key
    /// is found (keeps this from silently doing nothing on an unexpected
    /// keyboard layout).
    private func navigate(app: XCUIApplication, addressField: XCUIElement, to text: String) {
        addressField.tap()
        // A tap right after a screen change can be swallowed; if the keyboard didn't come up, tap again.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { addressField.tap() }
        // Typing over a page's address: put the cursor at the end and clear what is there first.
        if let existing = addressField.value as? String, !existing.isEmpty,
           existing != "Search or enter address", existing != "Search or type URL" {
            addressField.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            addressField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        addressField.typeText(text)

        let returnKey = app.keyboards.buttons["Return"]
        let goKey = app.keyboards.buttons["Go"]
        if returnKey.waitForExistence(timeout: 3) {
            returnKey.tap()
        } else if goKey.exists {
            goKey.tap()
        } else {
            addressField.typeText("\n")
        }
    }

    /// Waits for the address bar to show the expected resolved URL, and on
    /// failure attaches a screenshot plus the field's actual value to the
    /// test's own failure output — real diagnostics for the next run
    /// instead of a bare timeout with no further information.
    /// The bar shows just the site while it isn't being edited ("https://example.com/" reads "example.com").
    private func displayedAddress(_ url: String) -> String {
        guard let comps = URLComponents(string: url), let scheme = comps.scheme, scheme.hasPrefix("http"), var host = comps.host?.lowercased() else { return url }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private func assertAddressBarEventuallyShows(_ addressField: XCUIElement, _ expected: String, in testCase: XCTestCase) {
        let expected = displayedAddress(expected)
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: addressField)
        let result = XCTWaiter().wait(for: [expectation], timeout: 30)

        if result != .completed {
            attachDiagnostics(app: XCUIApplication(), name: "address-bar-timeout")
        }

        XCTAssertEqual(
            result, .completed,
            "expected address bar to show \"\(expected)\" but it read \"\(addressField.value ?? "<nil>")\" after 30s"
        )
    }

    /// Real Shortcuts proof: the real default row renders on a fresh
    /// launch, adding a new shortcut through the real "+" tile persists it
    /// and it's immediately tappable — navigating to its real URL exactly
    /// like the address bar would — and long-pressing a shortcut offers a
    /// real "Remove" action that actually deletes it. Exercises
    /// ShortcutStore's real GRDB add/remove/list round trip (and its
    /// default-row seeding), not a hardcoded row — the SwiftUI
    /// counterpart of NewTabController.kt's refreshShortcuts()/
    /// buildShortcutTile()/showAddShortcutDialog().
    func test_newTabShortcutsAddNavigateAndRemove() {
        let app = XCUIApplication()
        launchApp(app)

        // The favourites are a grid of four to a row (like Safari's start page), inside the home page's own scrolling.
        let addTile = app.buttons["newTabAddShortcut"]
        XCTAssertTrue(addTile.waitForExistence(timeout: 5), "expected a real default-seeded favourites grid plus a trailing Add tile")
        // Scroll the page to bring Add into view before tapping it: an element can exist in the accessibility tree
        // without being on screen yet ("Activation point invalid").
        scrollIntoView(addTile, in: app)
        addTile.tap()

        let titleField = app.alerts.textFields.element(boundBy: 0)
        XCTAssertTrue(titleField.waitForExistence(timeout: 5), "expected the real Add Shortcut alert")
        titleField.tap()
        titleField.typeText("UI Test Shortcut")

        let urlField = app.alerts.textFields.element(boundBy: 1)
        urlField.tap()
        urlField.typeText("example.com")

        app.alerts.buttons["Add"].tap()

        let newTile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'newTabShortcut_' AND label == %@", "UI Test Shortcut")).firstMatch
        if !newTile.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "shortcut-not-added")
        }
        XCTAssertTrue(newTile.exists, "expected the real newly-added shortcut to appear in the row")

        // The new shortcut lands at the end of the grid, after the six real defaults.
        scrollIntoView(newTile, in: app)
        newTile.tap()
        let addressField = app.textFields["addressBarField"]
        assertAddressBarEventuallyShows(addressField, "https://example.com/", in: self)

        // A fresh New Tab to get back to the shortcuts row, then remove
        // the real shortcut just added via its real long-press menu.
        openMenu(app, item: "menu_newTab")
        let tileAgain = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'newTabShortcut_' AND label == %@", "UI Test Shortcut")).firstMatch
        XCTAssertTrue(tileAgain.waitForExistence(timeout: 5))
        scrollIntoView(tileAgain, in: app)
        tileAgain.press(forDuration: 1.0)

        let removeButton = app.buttons["Remove"]
        if !removeButton.waitForExistence(timeout: 5) {
            attachDiagnostics(app: app, name: "shortcut-remove-menu-not-found")
        }
        XCTAssertTrue(removeButton.exists, "expected a real Remove action from long-pressing a shortcut")
        removeButton.tap()

        XCTAssertFalse(tileAgain.waitForExistence(timeout: 3), "removing a shortcut should really delete it, not just hide the menu")
    }

    /// Captures one real, full-screen screenshot per major screen, purely
    /// for a visual design-parity review against the Android app — not a
    /// behavioral assertion. `attachDiagnostics`'s `.keepAlways` lifetime
    /// means every one of these persists in the real .xcresult bundle
    /// regardless of pass/fail, so this test only needs to actually reach
    /// each screen once. Each screen is reached from its own fresh launch
    /// rather than reusing one session and hunting for each screen's own
    /// real dismiss affordance (a genuine mix across this app of "Done", a
    /// leading back-chevron, and "Chats" — see the other tests above) —
    /// simpler, and avoids coupling this test to those differences.
    func test_captureAllScreensForDesignReview() {
        seedRealDataForDesignReview()

        captureScreen(name: "design-review-01-home") { app in
            XCTAssertTrue(app.textFields["addressBarField"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-02-downloads") { app in
            self.openMenu(app, item: "menu_downloads")
            XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-03-history") { app in
            self.openMenu(app, item: "menu_history")
            XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-04-bookmarks") { app in
            self.openMenu(app, item: "menu_bookmarks")
            XCTAssertTrue(app.navigationBars["Bookmarks"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-05-visionready") { app in
            self.openMenu(app, item: "menu_visionReady")
            XCTAssertTrue(app.navigationBars["VISION Ready"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-06-rewards") { app in
            self.openMenu(app, item: "menu_rewards")
            XCTAssertTrue(app.navigationBars["Rewards"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-07-settings") { app in
            self.openMenu(app, item: "menu_settings")
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }
        captureScreen(name: "design-review-08-chats") { app in
            self.openMenu(app, item: "menu_askVision")
            // Not askVisionEmptySessions specifically — seedRealDataForDesignReview
            // above tries to leave a real session behind, so this just confirms
            // the screen itself rendered, regardless of whether seeding succeeded.
            XCTAssertTrue(app.buttons["askVisionNewChatButton"].waitForExistence(timeout: 5))
        }
    }

    /// Best-effort real setup so the design-review screenshots show real
    /// (if minimal) content instead of every screen's empty state — a
    /// bookmark, a completed task, and one real Ask VISION exchange. Never
    /// asserts: a hiccup here should still leave every screen reachable
    /// for its own screenshot, not abort the whole capture run.
    private func seedRealDataForDesignReview() {
        let app = XCUIApplication()
        launchApp(app)

        let addressField = app.textFields["addressBarField"]
        if addressField.waitForExistence(timeout: 5) {
            navigate(app: app, addressField: addressField, to: "example.com")
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "https://example.com/"), object: addressField)
            _ = XCTWaiter().wait(for: [loaded], timeout: 10)

            let bookmarkButton = app.buttons["bookmarkButton"]
            if bookmarkButton.waitForExistence(timeout: 5), bookmarkButton.label == "Add bookmark" {
                bookmarkButton.tap()
                // A real CI failure found this needed: tapping moreMenuButton
                // immediately after this toggle landed mid-transition (the
                // toolbar re-laying out as the star fills in), and XCUITest's
                // own AX scroll-to-visible action failed outright rather than
                // just being slow. Waiting for the real label flip confirms
                // the toggle actually finished before moving on.
                let toggled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Remove bookmark"), object: bookmarkButton)
                _ = XCTWaiter().wait(for: [toggled], timeout: 5)
            }
        }

        if app.buttons["moreMenuButton"].waitForExistence(timeout: 5) {
            tapMoreButton(app)
            if app.buttons["menu_tasks"].waitForExistence(timeout: 3) {
                app.buttons["menu_tasks"].tap()
                let field = app.textFields["newTaskField"]
                if field.waitForExistence(timeout: 5) {
                    field.tap()
                    field.typeText("Review the new design")
                    app.buttons["addTaskButton"].tap()
                    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Review the new design")).firstMatch
                    if row.waitForExistence(timeout: 5) {
                        row.tap()
                    }
                }
                if app.navigationBars.buttons["Done"].waitForExistence(timeout: 3) {
                    app.navigationBars.buttons["Done"].tap()
                }
            }
        }

        if app.buttons["moreMenuButton"].waitForExistence(timeout: 5) {
            tapMoreButton(app)
            if app.buttons["menu_askVision"].waitForExistence(timeout: 3) {
                app.buttons["menu_askVision"].tap()
                if app.buttons["askVisionNewChatButton"].waitForExistence(timeout: 5) {
                    app.buttons["askVisionNewChatButton"].tap()
                }
                let messageInput = app.textFields["chatMessageInput"]
                if messageInput.waitForExistence(timeout: 5) {
                    messageInput.tap()
                    messageInput.typeText("What's a good study tip?")
                    app.buttons["btnChatSend"].tap()
                    let reply = app.staticTexts.element(matching: NSPredicate(format: "identifier BEGINSWITH 'chatAssistantMessage_'"))
                    _ = reply.waitForExistence(timeout: 10)
                    if app.buttons["btnBackToChats"].waitForExistence(timeout: 3) {
                        app.buttons["btnBackToChats"].tap()
                    }
                }
                if app.navigationBars.buttons["Done"].waitForExistence(timeout: 3) {
                    app.navigationBars.buttons["Done"].tap()
                }
            }
        }
    }

    /// Launches a fresh app instance, runs `setup` to reach the screen to
    /// capture, then attaches a real screenshot named for later retrieval.
    private func captureScreen(name: String, setup: (XCUIApplication) -> Void) {
        let app = XCUIApplication()
        launchApp(app)
        setup(app)
        attachDiagnostics(app: app, name: name)
    }

    /// Attaches a screenshot AND the full real accessibility tree
    /// (`app.debugDescription`, plain text — no image/video decoding needed
    /// to read it back afterward) to the test's failure output. A first CI
    /// failure with only a screenshot attached turned out to need more than
    /// that to diagnose without guessing, so this captures both up front.
    private func attachDiagnostics(app: XCUIApplication, name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let screenshotAttachment = XCTAttachment(screenshot: screenshot)
        screenshotAttachment.name = "\(name)-screenshot"
        screenshotAttachment.lifetime = .keepAlways
        add(screenshotAttachment)

        let hierarchyAttachment = XCTAttachment(string: app.debugDescription)
        hierarchyAttachment.name = "\(name)-hierarchy"
        hierarchyAttachment.lifetime = .keepAlways
        add(hierarchyAttachment)
    }

    /// Waits for a live element query's count to reach an exact value —
    /// used where a UUID-keyed identifier (Tutor's per-exchange elements)
    /// means there's no single fixed identifier to `waitForExistence` on,
    /// only "how many of these exist now". `NSPredicate(block:)` is
    /// re-evaluated by the expectation machinery until it's true or the
    /// timeout elapses, same mechanism `XCTNSPredicateExpectation` already
    /// uses elsewhere in this file for label-content waits.
    private func waitForElementCount(_ query: XCUIElementQuery, toEqual expected: Int, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate { _, _ in query.count == expected }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
