import Foundation

/// The open tabs that come back at the next launch. Pinned tabs always did; this extends it to every ordinary tab,
/// so closing the app (or having iOS close it in the background) no longer throws the person's tabs away.
///
/// Private tabs are never saved, and neither is a blank New Tab. Only the address, the title and whether the tab was
/// pinned are kept: a restored tab reloads its page the first time it is shown.
public enum SessionTabs {
    /// More tabs than this are not worth bringing back at once.
    public static let maxCount = 30
    /// Titles are only a label until the page loads again.
    static let maxTitleLength = 200

    public struct Entry: Codable, Equatable {
        public var url: String
        public var title: String
        public var isPinned: Bool

        public init(url: String, title: String, isPinned: Bool) {
            self.url = url
            self.title = title
            self.isPinned = isPinned
        }
    }

    public struct Snapshot: Codable, Equatable {
        public var entries: [Entry]
        /// Which entry was on screen; nil when it was a New Tab (or a tab that isn't saved), so the next launch opens a New Tab.
        public var activeIndex: Int?

        public init(entries: [Entry], activeIndex: Int?) {
            self.entries = entries
            self.activeIndex = activeIndex
        }
    }

    /// What to save. `tabs` is every open non-private tab in order, with its address ("" for a New Tab) — tabs that can't be
    /// reopened are dropped, and the active index follows the tabs that remain.
    public static func snapshot(tabs: [(entry: Entry, isActive: Bool)]) -> Snapshot {
        var entries: [Entry] = []
        var activeIndex: Int?
        for tab in tabs {
            let url = tab.entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PinnedTabs.isPinnable(url), entries.count < maxCount else { continue }
            if tab.isActive { activeIndex = entries.count }
            entries.append(Entry(url: url, title: String(tab.entry.title.prefix(maxTitleLength)), isPinned: tab.entry.isPinned))
        }
        return Snapshot(entries: entries, activeIndex: activeIndex)
    }

    /// A snapshot read back from storage can't be trusted to still make sense: drop bad addresses, and a stale active index.
    public static func sanitize(_ snapshot: Snapshot) -> Snapshot {
        var entries: [Entry] = []
        var activeIndex: Int?
        for (index, entry) in snapshot.entries.enumerated() {
            let url = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PinnedTabs.isPinnable(url), entries.count < maxCount else { continue }
            if index == snapshot.activeIndex { activeIndex = entries.count }
            entries.append(Entry(url: url, title: String(entry.title.prefix(maxTitleLength)), isPinned: entry.isPinned))
        }
        return Snapshot(entries: entries, activeIndex: activeIndex)
    }

    public static func encode(_ snapshot: Snapshot) -> Data? {
        try? JSONEncoder().encode(snapshot)
    }

    public static func decode(_ data: Data) -> Snapshot? {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        return sanitize(snapshot)
    }
}
