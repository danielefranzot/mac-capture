import Foundation

struct CaptureDestination {
    let url: URL

    private static let bookmarkKey = "captureDestinationBookmark"

    static func select(_ url: URL) -> Self {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        return Self(url: url)
    }

    static func restore() -> Self? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        if isStale { return select(url) }
        return Self(url: url)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }
}
