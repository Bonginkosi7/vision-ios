import Foundation
import Combine
import WebKit
import VisionCore

/// Owns every real open tab and which one is active — the SwiftUI
/// equivalent of MainActivity.kt's `tabs`/`activeTabIndex` fields plus its
/// createTab/switchToTab/closeTab/navigateActiveTab functions. Index
/// arithmetic for closing a tab is delegated to VisionCore's TabIndexing,
/// the same pure logic already live-verified outside Xcode (see
/// vision-ios/README.md).
@MainActor
final class TabManager: ObservableObject {
    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var activeTabIndex: Int = -1
    /// Split view: two tabs on screen at once. The active tab is always the focused pane's tab, so the address bar,
    /// back/forward, bookmark and menu keep acting on "the tab being looked at". Both nil when not split.
    @Published private(set) var splitPrimaryID: UUID?
    @Published private(set) var splitSecondaryID: UUID?
    /// The first pane's share of the space, set by dragging the divider.
    @Published var splitRatio: Double = SplitLayout.defaultRatio

    private static let pinnedDefaultsKey = "vision.pinnedTabURLs"
    /// Every ordinary tab, remembered between launches (see SessionTabs). The pinned list above stays for people updating from
    /// a version that only remembered pinned tabs.
    private static let sessionDefaultsKey = "vision.sessionTabs.v1"
    /// True while last time's tabs are being put back, so the half-built list isn't saved over the real one.
    private var isRestoring = false
    private var tabObservers: [UUID: AnyCancellable] = [:]

    /// Pages closed lately, newest first, for the home page's "Recently closed tabs".
    @Published private(set) var recentlyClosed: [RecentlyClosedTabs.Entry] = []
    private static let recentlyClosedKey = "vision.recentlyClosedTabs.v1"
    /// The UI tests start with an empty list (so one test's closed tabs don't appear on another's home page) unless a test asks.
    private static var remembersClosedTabs: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return !arguments.contains("-UITestSkipSplash") || arguments.contains("-UITestRecentlyClosed")
    }

    init() {
        if Self.remembersClosedTabs, let data = UserDefaults.standard.data(forKey: Self.recentlyClosedKey) {
            recentlyClosed = RecentlyClosedTabs.decode(data)
        }
    }

    var activeTab: BrowserTab? {
        guard tabs.indices.contains(activeTabIndex) else { return nil }
        return tabs[activeTabIndex]
    }

    @discardableResult
    func createTab(url: String?, switchToIt: Bool = true, isPrivate: Bool = false, countAsOpened: Bool = true) -> BrowserTab {
        let webView = Self.makeWebView(isPrivate: isPrivate)
        let tab = BrowserTab(webView: webView, isPrivate: isPrivate)
        tab.onFocus = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.focus(tab)
        }
        tabs.append(tab)
        // Navigating, a title arriving, a tab being pinned: whatever changes, the saved tabs are brought up to date a moment later.
        tabObservers[tab.id] = tab.objectWillChange
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.persistSession() }
        if countAsOpened { WellbeingManager.shared.recordTabOpened() }
        if switchToIt {
            activate(tab)
        }
        if let url, let destinationURL = URL(string: url) {
            tab.isNewTab = false
            webView.load(URLRequest(url: destinationURL))
        }
        persistSession()
        return tab
    }

    /// Makes a tab the one on screen. In split view that means it takes the focused pane's place
    /// (or just takes focus, when it is already one of the two panes).
    private func activate(_ tab: BrowserTab) {
        if let pair = splitIDs, !pair.contains(tab.id), let activeID = activeTab?.id {
            if splitPrimaryID == activeID { splitPrimaryID = tab.id } else { splitSecondaryID = tab.id }
        }
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) { activeTabIndex = index }
        tab.loadPendingIfNeeded()
        persistSession()
    }

    func switchToTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        activate(tabs[index])
    }

    /// Real navigation of one specific tab — the split view's New Tab pages navigate their own pane.
    func navigate(_ tab: BrowserTab, to destination: String) {
        guard let destinationURL = URL(string: destination) else { return }
        tab.isNewTab = false
        tab.pendingURL = nil
        tab.webView.load(URLRequest(url: destinationURL))
    }

    /// Real navigation out of a tab's New Tab state — used by the address
    /// bar and the New Tab page's own bookmarks row.
    func navigateActiveTab(to destination: String) {
        guard let tab = activeTab, let destinationURL = URL(string: destination) else { return }
        tab.isNewTab = false
        tab.webView.load(URLRequest(url: destinationURL))
    }

    /// Opens a real saved offline `.webarchive` file in the active tab —
    /// `loadFileURL` (not a plain URLRequest) is the real, required
    /// WKWebView API for local file access, which is sandboxed unlike a
    /// normal network request.
    func openOfflineFile(_ fileURL: URL) {
        guard let tab = activeTab else { return }
        tab.isNewTab = false
        tab.webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL)
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabObservers[tab.id] = nil
        recordClosed(tab)
        defer { persistSession() }
        // Closing one side of a split ends the split; the other side carries on as the one visible tab.
        if let pair = splitIDs, pair.contains(tab.id) {
            let partnerID = splitPrimaryID == tab.id ? splitSecondaryID : splitPrimaryID
            clearSplit()
            tabs.remove(at: index)
            if tab.isPinned { persistPinned() }
            if let partnerID, let partnerIndex = tabs.firstIndex(where: { $0.id == partnerID }) {
                activeTabIndex = partnerIndex
            } else if tabs.isEmpty {
                activeTabIndex = -1
                createTab(url: nil)
            } else {
                activeTabIndex = min(index, tabs.count - 1)
            }
            return
        }
        let wasPinned = tab.isPinned
        defer { if wasPinned { persistPinned() } }
        let countBeforeClose = tabs.count
        let activeBeforeClose = activeTabIndex
        tabs.remove(at: index)

        guard let newActiveIndex = TabIndexing.activeIndexAfterClose(
            tabCountBeforeClose: countBeforeClose,
            closedIndex: index,
            activeIndexBeforeClose: activeBeforeClose
        ) else {
            activeTabIndex = -1
            createTab(url: nil)
            return
        }
        activeTabIndex = newActiveIndex
    }

    private static func makeWebView(isPrivate: Bool = false) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // WKWebView has JavaScript and DOM storage enabled by default,
        // unlike Android's WebView (which needs both explicitly turned on
        // in createTab()'s WebSettings block) — a real, disclosed platform
        // difference, not a missing step.
        if isPrivate {
            // A real, genuinely isolated session — .nonPersistent() never
            // writes cookies/cache/DOM storage to disk in the first place,
            // which is actually a stronger real guarantee than Android's
            // own private-mode WebView (disk-based by default, needing an
            // explicit post-session wipe in PrivateBrowsingActivity.kt's
            // finishPrivateSession()) — there is nothing to wipe here
            // because nothing was ever written, a real simplification
            // worth disclosing rather than silently matching Android's
            // extra wipe step for no reason.
            configuration.websiteDataStore = .nonPersistent()
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // A page's text cursor, selection and handles take the web view's tint, which would otherwise inherit the app's
        // (white in dark mode): invisible on a white page. A fixed blue shows on light and dark pages alike.
        webView.tintColor = .systemBlue
        return webView
    }

    // MARK: - Split view

    var isSplit: Bool { splitIDs != nil }

    private var splitIDs: Set<UUID>? {
        guard let a = splitPrimaryID, let b = splitSecondaryID else { return nil }
        return [a, b]
    }

    /// The two panes' tabs — first (left or top) and second (right or bottom).
    var splitTabs: (first: BrowserTab, second: BrowserTab)? {
        guard let a = splitPrimaryID, let b = splitSecondaryID,
              let first = tabs.first(where: { $0.id == a }), let second = tabs.first(where: { $0.id == b }) else { return nil }
        return (first, second)
    }

    private func clearSplit() {
        splitPrimaryID = nil
        splitSecondaryID = nil
        splitRatio = SplitLayout.defaultRatio
    }

    /// Shows two tabs together: the active tab first, and `other` (or a fresh New Tab) beside or below it, which gets focus.
    func openSplit(with other: BrowserTab? = nil) {
        guard let current = activeTab else { return }
        if isSplit {
            // Already split: put the requested tab into the pane that isn't focused.
            guard let other, other.id != current.id, !(splitIDs?.contains(other.id) ?? false) else { return }
            if splitPrimaryID == current.id { splitSecondaryID = other.id } else { splitPrimaryID = other.id }
            other.loadPendingIfNeeded()
            return
        }
        let second = (other != nil && other?.id != current.id) ? other! : createTab(url: nil, switchToIt: false, isPrivate: current.isPrivate)
        splitPrimaryID = current.id
        splitSecondaryID = second.id
        splitRatio = SplitLayout.defaultRatio
        activate(second)
    }

    /// Ends split view, keeping `tab` (default: the focused one) as the single visible tab. The other stays open.
    func closeSplit(keeping tab: BrowserTab? = nil) {
        guard isSplit else { return }
        let keep = tab ?? activeTab
        clearSplit()
        if let keep { activate(keep) }
    }

    func swapSplit() {
        guard isSplit else { return }
        swap(&splitPrimaryID, &splitSecondaryID)
    }

    /// Touching a pane's page makes it the focused one.
    func focus(_ tab: BrowserTab) {
        guard let pair = splitIDs, pair.contains(tab.id), activeTab?.id != tab.id else { return }
        activate(tab)
    }

    // MARK: - Pinned tabs

    /// Pins an open tab at its current address. False when it can't be (private, a blank New Tab, or the limit is reached).
    @discardableResult
    func pin(_ tab: BrowserTab) -> Bool {
        guard !tab.isPrivate, !tab.isPinned, !tab.isNewTab, PinnedTabs.isPinnable(tab.url),
              tabs.filter(\.isPinned).count < PinnedTabs.maxCount else { return false }
        tab.isPinned = true
        tab.pinURL = tab.url
        reorderPinnedFirst()
        persistPinned()
        return true
    }

    func unpin(_ tab: BrowserTab) {
        guard tab.isPinned else { return }
        tab.isPinned = false
        tab.pinURL = nil
        reorderPinnedFirst()
        persistPinned()
    }

    /// Pinned tabs first, each group keeping its order — and whichever tab is on screen stays on screen.
    private func reorderPinnedFirst() {
        let activeID = activeTab?.id
        tabs = PinnedTabs.pinnedFirst(tabs, isPinned: { $0.isPinned })
        activeTabIndex = tabs.firstIndex(where: { $0.id == activeID }) ?? activeTabIndex
    }

    private func persistPinned() {
        let urls = PinnedTabs.sanitize(tabs.filter(\.isPinned).compactMap(\.pinURL))
        UserDefaults.standard.set(urls, forKey: Self.pinnedDefaultsKey)
        persistSession()
    }

    /// Brings back last time's pinned tabs, quietly: each loads the first time it is shown.
    func restorePinnedTabs() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.pinnedDefaultsKey) ?? []
        for url in PinnedTabs.sanitize(saved) {
            addRestoredTab(url: url, title: "", pinned: true)
        }
    }

    // MARK: - Recently closed tabs

    private func recordClosed(_ tab: BrowserTab) {
        guard Self.remembersClosedTabs, !tab.isPrivate, !tab.isNewTab else { return }
        recentlyClosed = RecentlyClosedTabs.adding(.init(url: tab.url, title: tab.title), to: recentlyClosed)
        saveRecentlyClosed()
    }

    /// Opens a recently closed page again — in place when the tab on screen is a blank New Tab (the home page it was picked
    /// from), otherwise in a tab of its own.
    func reopenClosedTab(_ entry: RecentlyClosedTabs.Entry) {
        recentlyClosed = RecentlyClosedTabs.removing(url: entry.url, from: recentlyClosed)
        saveRecentlyClosed()
        if let active = activeTab, active.isNewTab, !isSplit {
            navigateActiveTab(to: entry.url)
        } else {
            createTab(url: entry.url)
        }
    }

    func clearRecentlyClosed() {
        recentlyClosed = []
        saveRecentlyClosed()
    }

    private func saveRecentlyClosed() {
        if let data = RecentlyClosedTabs.encode(recentlyClosed) {
            UserDefaults.standard.set(data, forKey: Self.recentlyClosedKey)
        }
    }

    // MARK: - Remembering open tabs

    /// Saves every ordinary tab (never a private one, never a blank New Tab) so they are still there at the next launch.
    func persistSession() {
        guard !isRestoring else { return }
        let activeID = activeTab?.id
        let candidates = tabs.filter { !$0.isPrivate }.map { tab in
            (entry: SessionTabs.Entry(url: tab.isNewTab ? "" : tab.url, title: tab.title, isPinned: tab.isPinned), isActive: tab.id == activeID)
        }
        guard let data = SessionTabs.encode(SessionTabs.snapshot(tabs: candidates)) else { return }
        UserDefaults.standard.set(data, forKey: Self.sessionDefaultsKey)
    }

    /// Reopens last time's tabs on the one that was on screen. Each loads its page the first time it is shown, so a lot of
    /// tabs don't all load at once. With nothing saved (a first launch, or an update from a version that only kept pinned
    /// tabs) it brings back just the pinned ones and a New Tab.
    func restoreSession() {
        // The UI tests need every launch to start clean (pinned tabs apart) unless a test asks for the real thing.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestSkipSplash") && !arguments.contains("-UITestRestoreSession") {
            restorePinnedTabs()
            createTab(url: nil)
            return
        }
        isRestoring = true
        defer {
            isRestoring = false
            persistSession()
        }
        guard let data = UserDefaults.standard.data(forKey: Self.sessionDefaultsKey), let snapshot = SessionTabs.decode(data) else {
            restorePinnedTabs()
            createTab(url: nil)
            return
        }
        for entry in snapshot.entries {
            addRestoredTab(url: entry.url, title: entry.title, pinned: entry.isPinned)
        }
        if let index = snapshot.activeIndex, tabs.indices.contains(index) {
            activate(tabs[index])
        } else {
            createTab(url: nil)
        }
    }

    @discardableResult
    private func addRestoredTab(url: String, title: String, pinned: Bool) -> BrowserTab {
        let tab = createTab(url: nil, switchToIt: false, countAsOpened: false)
        tab.isNewTab = false
        tab.url = url
        tab.title = title.isEmpty ? (FaviconCache.host(from: url) ?? url) : title
        tab.pendingURL = url
        tab.isPinned = pinned
        tab.pinURL = pinned ? url : nil
        return tab
    }
}
