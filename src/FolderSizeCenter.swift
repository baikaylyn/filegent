import Darwin
import Foundation

/// 文件夹体积的后台统计中心。
/// 列表里几十个文件夹不可能都在主线程递归扫盘，所以：
/// - 只在行真正显示时按需请求；
/// - 两个低优先级队列慢慢算，结果通过通知回主线程填进「大小」列；
/// - 同一个路径只算一次，结果缓存 45 秒，文件操作后统一作废；
/// - 超大目录最多扫 6 秒 / 25 万项，算不完就显示「—」，不拿半截数字骗人。
final class FolderSizeCenter {
    static let shared = FolderSizeCenter()
    static let changedNotification = Notification.Name("FGFolderSizeChanged")

    private struct Entry {
        let size: Int64?
        let date: Date
    }

    private var cache: [String: Entry] = [:]
    private var pending: Set<String> = []
    private let queue: OperationQueue
    private let maxAge: TimeInterval = 45
    private var invalidateObserver: NSObjectProtocol?

    private init() {
        queue = OperationQueue()
        queue.name = "com.wilkins.filegent.folder-size"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2

        invalidateObserver = NotificationCenter.default.addObserver(
            forName: FGMarks.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cache.removeAll()
        }
    }

    deinit {
        if let invalidateObserver { NotificationCenter.default.removeObserver(invalidateObserver) }
    }

    /// 家目录本身、以及家目录下受 TCC 保护的文件夹不做自动递归，
    /// 否则启动列家目录就会去读桌面 / 文稿 / 下载 / 音乐，立刻弹授权框。
    static func canAutoMeasure(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        if url.standardizedFileURL == home { return false }
        if FileItem.isBackgroundScanBoundary(url) { return false }
        return true
    }

    /// 取当前应显示的大小文案；没算过就返回「计算中」，让用户知道不是坏掉了。
    func sizeDescription(for url: URL) -> String {
        guard FolderSizeCenter.canAutoMeasure(url) else { return "—" }
        let key = url.standardizedFileURL.path
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < maxAge {
            guard let size = entry.size else { return "—" }
            return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        if pending.contains(key) { return "计算中" }
        return "—"
    }

    /// 行显示时调用，重复请求会被 pending 集合挡掉。
    func request(_ url: URL) {
        guard FolderSizeCenter.canAutoMeasure(url) else { return }
        let key = url.standardizedFileURL.path
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < maxAge { return }
        guard !pending.contains(key) else { return }
        pending.insert(key)

        queue.addOperation { [weak self] in
            let size = FolderSizeCenter.compute(url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(key)
                self.cache[key] = Entry(size: size, date: Date())
                NotificationCenter.default.post(name: FolderSizeCenter.changedNotification,
                                                object: url)
            }
        }
    }

    /// 供检查器复用同一套统计口径；扫描失败或结果为 0 时用 `du` 兜底。
    static func measuredSize(for url: URL) -> Int64? { compute(url) }

    private static func compute(_ url: URL) -> Int64? {
        guard canAutoMeasure(url) else { return nil }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                        .fileSizeKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            // 和检查器里的文件夹统计同口径：隐藏项不计，但 .app / .photoslibrary
            // 这类包要钻进去算，否则「应用程序 / 图片」会显示 0 KB。
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        ) else { return nil }

        var total: Int64 = 0
        var visited = 0
        var hitPrivacyBoundary = false
        let started = Date()
        for case let child as URL in enumerator {
            visited += 1
            if visited > 250_000 { return nil }
            if visited % 2_000 == 0, Date().timeIntervalSince(started) > 6 { return nil }
            // 路径命中隐私边界时连 resourceValues 都不读，直接跳过整棵子树。
            let resolvedChild = child.resolvingSymlinksInPath()
            if FileItem.isBackgroundScanBoundary(child)
                || FileItem.isBackgroundScanBoundary(resolvedChild) {
                enumerator.skipDescendants()
                hitPrivacyBoundary = true
                continue
            }
            guard let values = try? child.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true { continue }
            var bytes = Int64(values.totalFileAllocatedSize
                              ?? values.fileAllocatedSize
                              ?? values.fileSize
                              ?? 0)
            // Finder 的自定义图标文件是 0 字节 + 资源块，资源 API 会读成 0；
            // 用 lstat 的 st_blocks 兜一下，避免整个文件夹显示「0 KB」。
            if bytes == 0 {
                var info = stat()
                if lstat(child.path, &info) == 0 {
                    bytes = Int64(info.st_blocks) * 512
                }
            }
            total += bytes
        }
        // 跳过过隐私子目录时，统计结果必然不完整，宁可显示「—」，也不给出偏小的数字；
        // 同时不能用 du 兜底——du 会重新钻入这些目录并触发授权弹窗。
        if hitPrivacyBoundary { return nil }
        // 某些目录（/Applications、Public、部分 framework 包）资源 API 会全部读成 0，
        // 但 `du` 能看到真实占用；只在 0 时兜底，避免所有目录都跑一遍 du。
        if total == 0 {
            return duSize(url)
        }
        return total
    }

    private static func duSize(_ url: URL) -> Int64? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let line = String(data: data, encoding: .utf8)?
                .split(whereSeparator: { $0 == "\t" || $0 == " " }).first,
                  let kb = Int64(line) else { return nil }
            return kb * 1024
        } catch {
            return nil
        }
    }
}
