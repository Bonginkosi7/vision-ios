import Foundation

/// The "Recently closed tabs" list on the home page: pages the person closed, newest first, so a tab closed by
/// mistake can be reopened. Private tabs and blank New Tabs are never in it.
public enum RecentlyClosedTabs {
    /// Safari keeps a handful; more than this is clutter on a phone.
    public static let maxCount = 10

    public struct Entry: Codable, Equatable, Identifiable {
        public var url: String
        public var title: String
        public var id: String { url }

        public init(url: String, title: String) {
            self.url = url
            self.title = title
        }
    }

    /// The list after `entry` was closed: it goes first, and an older entry for the same address goes away
    /// (closing the same page twice shows it once). A page that can't be reopened is ignored.
    public static func adding(_ entry: Entry, to list: [Entry]) -> [Entry] {
        let url = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PinnedTabs.isPinnable(url) else { return list }
        var result = list.filter { $0.url != url }
        result.insert(Entry(url: url, title: entry.title.trimmingCharacters(in: .whitespacesAndNewlines)), at: 0)
        return Array(result.prefix(maxCount))
    }

    public static func removing(url: String, from list: [Entry]) -> [Entry] {
        list.filter { $0.url != url }
    }

    /// A list read back from storage: only pages that can be reopened, once each, within the limit.
    public static func sanitize(_ list: [Entry]) -> [Entry] {
        var seen = Set<String>()
        var result: [Entry] = []
        for entry in list {
            let url = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PinnedTabs.isPinnable(url), seen.insert(url).inserted else { continue }
            result.append(Entry(url: url, title: String(entry.title.prefix(200))))
            if result.count >= maxCount { break }
        }
        return result
    }

    public static func encode(_ list: [Entry]) -> Data? {
        try? JSONEncoder().encode(list)
    }

    public static func decode(_ data: Data) -> [Entry] {
        guard let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return sanitize(list)
    }
}
