import Foundation

/// 最近打开 / 浏览过的本地项目。只记路径，不复制文件、不联网。
/// 侧栏「最近使用」读这里；上限 10 条，路径失效后自动跳过。
final class RecentItemsStore {
    static let shared = RecentItemsStore()
    static let changedNotification = Notification.Name("FileGentRecentItemsChanged")

    private let key = "FileGentRecentItems"
    private let limit = 10

    var paths: [String] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).prefix(limit).map { $0 }
    }

    var urls: [URL] {
        paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return paths.contains { URL(fileURLWithPath: $0).standardizedFileURL.path == path }
    }

    func record(_ url: URL) {
        guard url.isFileURL else { return }
        let path = url.standardizedFileURL.path
        guard !path.isEmpty else { return }
        var list = paths
        list.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == path }
        list.insert(path, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        UserDefaults.standard.set(list, forKey: key)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        let list = paths.filter { URL(fileURLWithPath: $0).standardizedFileURL.path != path }
        UserDefaults.standard.set(list, forKey: key)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }
}
