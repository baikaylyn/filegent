import Foundation
import UniformTypeIdentifiers

struct FileItem: Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let size: Int64
    let modified: Date?
    let created: Date?
    let type: UTType?
    let isRemote: Bool
    /// 用户手动锁定（Finder 的「锁定」= 文件不可变标志），锁定的项目禁止删除/改名/移动。
    let isLocked: Bool

    var isBrowsableDirectory: Bool { isDirectory && !isPackage }

    var isArchive: Bool {
        FileItem.archiveExtensions.contains(url.pathExtension.lowercased())
    }

    static let archiveExtensions: Set<String> = ["zip", "tar", "tgz", "gz", "bz2", "xz", "7z", "rar", "zst"]

    /// 家目录下这几个文件夹受 TCC 保护。启动列家目录时如果对它们逐个读
    /// `contentTypeKey` / `creationDateKey`，会触发桌面 / 文稿 / 下载 / 音乐 / 照片授权弹窗。
    /// 这里只给一个「是文件夹」的轻量条目，等用户主动点进去再读真实内容。
    private static let protectedHomeNames: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music"
    ]

    private static func isProtectedHomeDirectory(_ url: URL) -> Bool {
        isTCCProtectedHomePath(url)
    }

    /// 家目录下受 TCC 保护的文件夹，供扫描 / 体积统计统一跳过自动递归。
    static func isTCCProtectedHomePath(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        return url.deletingLastPathComponent().standardizedFileURL == home
            && protectedHomeNames.contains(url.lastPathComponent)
    }

    /// `~/Library` 及其子目录（尤其是 `Containers` / `Group Containers`）。
    /// macOS 14+ 访问其他 App 的沙箱容器时会弹「想访问其他 App 的数据」，
    /// 滚动列表触发的后台体积统计不能主动钻进去。用户显式进入该目录时不受此限制。
    static func isAppDataLibraryPath(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let libraryPath = home.appendingPathComponent("Library").standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == libraryPath || path.hasPrefix(libraryPath + "/")
    }

    /// 其他 App 的沙箱容器（macOS 14+ 访问即弹「想访问其他 App 的数据」）。
    static func isOtherAppContainerPath(_ url: URL) -> Bool {
        let libraryPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library").standardizedFileURL.path
        let path = url.standardizedFileURL.path
        for name in ["Containers", "Group Containers"] {
            let root = libraryPath + "/" + name
            if path == root || path.hasPrefix(root + "/") { return true }
        }
        return false
    }

    /// 后台体积统计的隐私边界：TCC 标准目录与整个 `~/Library` 都不主动递归，
    /// 命中的目录只显示「—」，也不拿 `du` 兜底。
    static func isBackgroundScanBoundary(_ url: URL) -> Bool {
        isTCCProtectedHomePath(url) || isAppDataLibraryPath(url)
    }

    var isVideo: Bool {
        if type?.conforms(to: .movie) == true { return true }
        return FileItem.videoExtensions.contains(url.pathExtension.lowercased())
    }

    var isImage: Bool { type?.conforms(to: .image) == true }

    var isPDF: Bool { type?.conforms(to: .pdf) == true }

    var isText: Bool {
        if type?.conforms(to: .text) == true { return true }
        return FileItem.textExtensions.contains(url.pathExtension.lowercased())
    }

    var isAudio: Bool { type?.conforms(to: .audio) == true }

    var kindDescription: String {
        if isBrowsableDirectory { return "文件夹" }
        if let localized = type?.localizedDescription, !localized.isEmpty { return localized }
        let ext = url.pathExtension.uppercased()
        return ext.isEmpty ? "文件" : "\(ext) 文件"
    }

    var sizeDescription: String {
        if isBrowsableDirectory || isPackage { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var modifiedDescription: String {
        guard let modified else { return "—" }
        return FileItem.dateFormatter.string(from: modified)
    }

    var createdDescription: String {
        guard let created else { return "—" }
        return FileItem.dateFormatter.string(from: created)
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static let videoExtensions = ["mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "mpg", "mpeg", "ts", "3gp"]
    static let textExtensions = ["txt", "md", "markdown", "json", "xml", "yml", "yaml", "csv", "log",
                                 "swift", "c", "h", "m", "mm", "cpp", "hpp", "py", "js", "ts", "jsx", "tsx",
                                 "html", "htm", "css", "scss", "sh", "zsh", "bash", "conf", "ini", "toml", "plist"]

    init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
        if FileItem.isProtectedHomeDirectory(url) {
            // 连 lstat 也不做：TCC 保护的目录，单是 stat 其路径就可能被记为一次访问，
            // 启动列家目录时逐个 stat 会弹桌面 / 文稿 / 下载 / 照片 / 音乐授权框。
            // 这里给纯占位条目，时间和大小都显示「—」；用户主动进入后再读真实内容。
            self.isDirectory = true
            self.isPackage = false
            self.size = 0
            self.modified = nil
            self.created = nil
            self.type = nil
            self.isRemote = false
            self.isLocked = false
            return
        }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                                      .contentModificationDateKey, .creationDateKey,
                                                      .contentTypeKey, .isUserImmutableKey])
        self.isDirectory = values?.isDirectory ?? false
        self.isPackage = values?.isPackage ?? false
        self.size = Int64(values?.fileSize ?? 0)
        self.modified = values?.contentModificationDate
        self.created = values?.creationDate
        self.type = values?.contentType
        self.isRemote = false
        self.isLocked = values?.isUserImmutable ?? false
    }

    init(remote entry: RemoteEntry) {
        self.url = URL(fileURLWithPath: entry.path)
        self.name = entry.name
        self.isDirectory = entry.isDirectory
        self.isPackage = false
        self.size = entry.size
        self.modified = entry.modified
        self.created = nil
        self.type = UTType(filenameExtension: (entry.name as NSString).pathExtension)
        self.isRemote = true
        self.isLocked = false
    }
}

/// 锁定 = 给文件打上「用户不可变」标志（和 Finder 的「锁定」同一个东西），
/// 锁上以后系统层面就拒绝删除/改名，应用层再补一层拦截和提示。
enum FileLock {
    static func isLocked(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) ?? false
    }

    /// 返回 nil 表示成功，否则是失败原因。
    @discardableResult
    static func setLocked(_ locked: Bool, for url: URL) -> String? {
        do {
            var target = url
            var values = URLResourceValues()
            values.isUserImmutable = locked
            try target.setResourceValues(values)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

enum FileSortKey: Int {
    case name = 0
    case date = 1
    case size = 2
    case created = 3
}

enum FileScanner {
    /// 和 `FileItem.init` 取的是同一组 key：普通目录一次性预取，系统可按批量 getattr 返回，
    /// 3000 项的目录能省掉约 35% 的逐项 stat；家目录 / 卷根仍不预取，避免触发 TCC。
    private static let prefetchKeys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                                         .contentModificationDateKey, .creationDateKey,
                                                         .contentTypeKey, .isUserImmutableKey]

    private static let sensitiveDirectories: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        return [home, "/", "/Volumes"]
    }()

    /// 带错误回执的列目录：调用方要能区分「真的空」和「读不了（没权限）」。
    static func listResult(directory: URL, showHidden: Bool, sort: FileSortKey,
                           ascending: Bool, filter: String) -> (items: [FileItem], error: Error?) {
        let options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
        let path = directory.standardizedFileURL.path
        let isSensitive = sensitiveDirectories.contains(path) || FileItem.isTCCProtectedHomePath(directory)
        do {
            // 家目录 / 根 / Volumes 不预取 resource keys，也不交给系统 .skipsHiddenFiles：
            // 前者会提前访问受 TCC 保护的 Desktop / Documents / 外接卷，启动就弹授权框。
            let urls = try FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: isSensitive ? nil : prefetchKeys,
                                                                  options: options)
            var items = urls.map(FileItem.init)
            if !showHidden { items.removeAll { $0.name.hasPrefix(".") } }
            if !filter.isEmpty {
                items = items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            }
            return (sortedItems(items, by: sort, ascending: ascending), nil)
        } catch {
            return ([], error)
        }
    }

    static func list(directory: URL, showHidden: Bool, sort: FileSortKey,
                     ascending: Bool, filter: String) -> [FileItem] {
        listResult(directory: directory, showHidden: showHidden, sort: sort,
                   ascending: ascending, filter: filter).items
    }

    static func listRecursive(directory: URL, showHidden: Bool, sort: FileSortKey,
                              ascending: Bool, filter: String, limit: Int = 2500) -> [FileItem] {
        guard !filter.isEmpty else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                      .contentModificationDateKey, .contentTypeKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard let enumerator = FileManager.default.enumerator(at: directory,
                                                              includingPropertiesForKeys: keys,
                                                              options: options,
                                                              errorHandler: { _, _ in true }) else { return [] }

        var items: [FileItem] = []
        for case let url as URL in enumerator {
            // 全局递归搜索不主动钻入其他 App 沙箱或桌面/文稿等 TCC 目录，
            // 否则用户只是在搜索框打字也会触发系统授权弹窗。
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory,
               FileItem.isOtherAppContainerPath(url)
                || FileItem.isTCCProtectedHomePath(url) {
                enumerator.skipDescendants()
            }
            let item = FileItem(url: url)
            if item.name.localizedCaseInsensitiveContains(filter) {
                items.append(item)
                if items.count >= limit { break }
            }
        }
        return sortedItems(items, by: sort, ascending: ascending)
    }

    private static func sortedItems(_ items: [FileItem], by sort: FileSortKey, ascending: Bool) -> [FileItem] {
        let sorted = items.sorted { lhs, rhs in
            if lhs.isBrowsableDirectory != rhs.isBrowsableDirectory {
                return lhs.isBrowsableDirectory
            }
            let result: ComparisonResult
            switch sort {
            case .name:
                result = lhs.name.localizedStandardCompare(rhs.name)
            case .date:
                let l = lhs.modified ?? .distantPast
                let r = rhs.modified ?? .distantPast
                if l == r { result = lhs.name.localizedStandardCompare(rhs.name) }
                else { result = l < r ? .orderedAscending : .orderedDescending }
            case .size:
                if lhs.size == rhs.size { result = lhs.name.localizedStandardCompare(rhs.name) }
                else { result = lhs.size < rhs.size ? .orderedAscending : .orderedDescending }
            case .created:
                let l = lhs.created ?? .distantPast
                let r = rhs.created ?? .distantPast
                if l == r { result = lhs.name.localizedStandardCompare(rhs.name) }
                else { result = l < r ? .orderedAscending : .orderedDescending }
            }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
        // 置顶项永远排在前面，组内仍按用户选的排序规则。
        return FGMarks.pinnedFirst(sorted) { $0.url }
    }
}
