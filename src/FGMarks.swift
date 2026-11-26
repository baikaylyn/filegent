import Foundation

extension Notification.Name {
    /// 把文件夹拖出应用窗口（或右键选择）时，请 AppDelegate 开一个独立浏览窗口。
    static let fgOpenInNewWindow = Notification.Name("FGOpenInNewWindow")
}

/// 列表列显示配置：名称列固定，其余三列可由列头右键开关。
enum FGColumns {
    static let key = "FileGentVisibleColumns"
    static let changedNotification = Notification.Name("FGColumnsChanged")
    static let candidates: [(key: FileSortKey, title: String)] = [
        (.size, "大小"), (.created, "创建日期"), (.modifiedKey, "修改日期")
    ]

    /// 用稳定字符串存，避免 FileSortKey.rawValue 变动导致老配置错位。
    static func identifier(_ key: FileSortKey) -> String {
        switch key {
        case .size: return "size"
        case .created: return "created"
        default: return "modified"
        }
    }

    static func visible() -> [FileSortKey] {
        guard let raw = UserDefaults.standard.stringArray(forKey: key) else {
            return candidates.map(\.key)
        }
        return candidates.map(\.key).filter { raw.contains(identifier($0)) }
    }

    static func isVisible(_ key: FileSortKey) -> Bool { visible().contains(key) }

    static func toggle(_ key: FileSortKey) {
        var current = visible()
        if let index = current.firstIndex(of: key) { current.remove(at: index) }
        else { current.append(key) }
        UserDefaults.standard.set(current.map { identifier($0) }, forKey: Self.key)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

/// 星标与置顶共用的持久化标记。
/// - 星标：加入侧栏「收藏」，文件名 / 目录都收（侧栏只展示目录）。
/// - 置顶：在所属目录 / 侧栏分组里排到最前，不改变原来的排序规则。
enum FGMarks {
    /// 与历史版本共用同一个 key，老用户的收藏不会丢。
    static let favoritesKey = "FileGentSidebarFavorites"
    static let pinnedKey = "FileGentPinnedPaths"
    /// 星标 / 置顶改动后广播，侧栏和所有窗格各自刷新。
    static let changedNotification = Notification.Name("FGMarksChanged")
    static func postChange() {
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    private static func read(_ key: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    private static func write(_ paths: [String], forKey key: String) {
        UserDefaults.standard.set(paths, forKey: key)
    }

    private static func normalize(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: 星标（收藏）

    static func favoritePaths() -> [String] { read(favoritesKey) }

    static func isFavorite(_ url: URL) -> Bool {
        let path = normalize(url)
        return favoritePaths().contains { $0 == path }
    }

    /// 返回切换后的状态（true = 已星标）。
    @discardableResult
    static func toggleFavorite(_ url: URL) -> Bool {
        let path = normalize(url)
        var paths = favoritePaths()
        if let index = paths.firstIndex(of: path) {
            paths.remove(at: index)
            write(paths, forKey: favoritesKey)
            postChange()
            return false
        }
        paths.append(path)
        write(paths, forKey: favoritesKey)
        postChange()
        return true
    }

    // MARK: 置顶

    static func pinnedPaths() -> [String] { read(pinnedKey) }

    static func isPinned(_ url: URL) -> Bool {
        let path = normalize(url)
        return pinnedPaths().contains { $0 == path }
    }

    @discardableResult
    static func togglePinned(_ url: URL) -> Bool {
        let path = normalize(url)
        var paths = pinnedPaths()
        if let index = paths.firstIndex(of: path) {
            paths.remove(at: index)
            write(paths, forKey: pinnedKey)
            postChange()
            return false
        }
        paths.append(path)
        write(paths, forKey: pinnedKey)
        postChange()
        return true
    }

    /// 让置顶项排在前面，其余项保持传入顺序。
    static func pinnedFirst<T>(_ items: [T], path: (T) -> URL) -> [T] {
        guard pinnedPaths().count > 0 else { return items }
        let pinned = items.filter { isPinned(path($0)) }
        guard !pinned.isEmpty else { return items }
        let rest = items.filter { !isPinned(path($0)) }
        return pinned + rest
    }
}
