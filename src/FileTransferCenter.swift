import Foundation
import Darwin

/// 后台文件传输队列：一次串行处理复制 / 移动，按块回报进度，支持取消。
/// 只负责文件系统动作；冲突处理、撤销与界面刷新由 FileListViewController 负责。
final class FileTransferCenter {
    struct Job {
        let source: URL
        let destination: URL
        let isMove: Bool
    }

    struct Snapshot {
        let index: Int
        let count: Int
        let name: String
        let fraction: Double
        let bytesDone: Int64
        let bytesTotal: Int64
    }

    var onProgress: ((Snapshot) -> Void)?
    var onJobCompleted: ((Job) -> Void)?
    var onFinished: (([String], Bool) -> Void)?

    private let queue = DispatchQueue(label: "com.wilkins.filegent.transfer", qos: .userInitiated)
    private let lock = NSLock()
    private var cancelled = false
    private var paused = false
    private var running = false
    private var speedLimit: Int64 = 0
    private let chunkSize = 1_048_576

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return paused
    }

    func pause() {
        lock.lock(); paused = true; lock.unlock()
    }

    func resume() {
        lock.lock(); paused = false; lock.unlock()
    }

    func setSpeedLimit(_ bytesPerSecond: Int64) {
        lock.lock(); speedLimit = max(0, bytesPerSecond); lock.unlock()
    }

    func enqueue(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        lock.lock()
        cancelled = false
        paused = false
        running = true
        lock.unlock()
        queue.async { [weak self] in
            self?.run(jobs)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    private var currentSpeedLimit: Int64 {
        lock.lock(); defer { lock.unlock() }
        return speedLimit
    }

    private func waitIfPaused() throws {
        while true {
            if isCancelled { throw TransferError.cancelled }
            lock.lock()
            let shouldWait = paused
            lock.unlock()
            if !shouldWait { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func finish() {
        lock.lock()
        running = false
        lock.unlock()
    }

    private func report(_ snapshot: Snapshot) {
        DispatchQueue.main.async { [weak self] in self?.onProgress?(snapshot) }
    }

    private func run(_ jobs: [Job]) {
        let totals = jobs.map { totalBytes(of: $0.source) }
        var errors: [String] = []
        var stopped = false

        for (index, job) in jobs.enumerated() {
            if isCancelled {
                stopped = true
                break
            }
            let total = totals[index]
            report(Snapshot(index: index, count: jobs.count, name: job.source.lastPathComponent,
                            fraction: 0, bytesDone: 0, bytesTotal: total))
            do {
                try perform(job, totalBytes: total, index: index, count: jobs.count)
                DispatchQueue.main.async { [weak self] in self?.onJobCompleted?(job) }
            } catch TransferError.cancelled {
                stopped = true
                break
            } catch {
                errors.append("\(job.source.lastPathComponent)：\(error.localizedDescription)")
            }
        }

        finish()
        DispatchQueue.main.async { [weak self] in
            self?.onFinished?(errors, stopped)
        }
    }

    private func perform(_ job: Job, totalBytes: Int64, index: Int, count: Int) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: job.destination.path) {
            try? fm.removeItem(at: job.destination)
        }
        do {
            if job.isMove && sameVolume(job.source, job.destination) {
                try fm.moveItem(at: job.source, to: job.destination)
                report(Snapshot(index: index, count: count, name: job.source.lastPathComponent,
                                fraction: 1, bytesDone: totalBytes, bytesTotal: max(1, totalBytes)))
                return
            }

            var copied: Int64 = 0
            try copyTree(from: job.source, to: job.destination, totalBytes: totalBytes,
                         index: index, count: count, copied: &copied)
            if job.isMove {
                try fm.removeItem(at: job.source)
            }
        } catch {
            let isDirectory = (try? job.source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                try? fm.removeItem(at: job.destination)
            }
            throw error
        }
    }

    private func sameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        func identifier(_ url: URL) -> String? {
            var info = statfs()
            let ok = url.path.withCString { statfs($0, &info) }
            guard ok == 0 else { return nil }
            return "\(info.f_fsid.val.0):\(info.f_fsid.val.1)"
        }
        let a = identifier(lhs)
        let b = identifier(rhs.deletingLastPathComponent())
        return a != nil && a == b
    }

    private func totalBytes(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let values = try? url.resourceValues(forKeys: Set(keys))
        if values?.isRegularFile == true {
            return Int64(values?.fileSize ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                           options: [], errorHandler: nil) {
            for case let child as URL in enumerator {
                if let size = (try? child.resourceValues(forKeys: Set(keys)))?.fileSize {
                    total += Int64(size)
                }
            }
        }
        return total
    }

    private func copyTree(from source: URL, to destination: URL, totalBytes: Int64,
                          index: Int, count: Int, copied: inout Int64) throws {
        let fm = FileManager.default
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            try fm.copyItem(at: source, to: destination)
            copied += totalBytes
            reportProgress(index: index, count: count, name: source.lastPathComponent,
                           copied: copied, total: totalBytes)
            return
        }
        if values.isDirectory == true {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
            let sourceRoot = source.resolvingSymlinksInPath()
            let prefix = sourceRoot.path + "/"
            guard let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: keys,
                                                 options: [], errorHandler: nil) else { return }
            for case let child as URL in enumerator {
                if isCancelled { throw TransferError.cancelled }
                let childPath = child.standardizedFileURL.path
                let relative = childPath.hasPrefix(prefix)
                    ? String(childPath.dropFirst(prefix.count))
                    : child.lastPathComponent
                let target = destination.appendingPathComponent(relative)
                let childValues = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if childValues.isSymbolicLink == true {
                    try fm.copyItem(at: child, to: target)
                    continue
                }
                if childValues.isDirectory == true {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    let size = Int64((try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    try copyFile(from: child, to: target, expected: size,
                                 index: index, count: count, copied: &copied, total: totalBytes)
                }
            }
        } else {
            let size = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            try copyFile(from: source, to: destination, expected: size,
                         index: index, count: count, copied: &copied, total: totalBytes)
        }
    }

    private func copyFile(from source: URL, to destination: URL, expected: Int64,
                          index: Int, count: Int, copied: inout Int64, total: Int64) throws {
        let fm = FileManager.default
        let part = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).filegent-part")
        var existing: Int64 = 0
        if let attributes = try? fm.attributesOfItem(atPath: part.path),
           let size = attributes[.size] as? NSNumber {
            existing = size.int64Value
        }
        if existing > expected { try? fm.removeItem(at: part); existing = 0 }
        if expected > 0 && existing == expected {
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: part, to: destination)
            copied += expected
            reportProgress(index: index, count: count, name: source.lastPathComponent,
                           copied: copied, total: total)
            return
        }

        guard let input = InputStream(url: source) else {
            throw TransferError.cannotRead(source.lastPathComponent)
        }
        input.open()
        defer { input.close() }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var skipped: Int64 = 0
        while skipped < existing {
            let want = min(buffer.count, Int(existing - skipped))
            let read = buffer.withUnsafeMutableBytes { raw in
                input.read(raw.bindMemory(to: UInt8.self).baseAddress!, maxLength: want)
            }
            if read <= 0 { break }
            skipped += Int64(read)
        }
        if existing > 0 {
            copied += existing
            reportProgress(index: index, count: count, name: source.lastPathComponent,
                           copied: copied, total: total)
        }

        guard let output = OutputStream(url: part, append: existing > 0) else {
            throw TransferError.cannotWrite(destination.lastPathComponent)
        }
        output.open()
        defer { output.close() }

        var writtenForFile = existing
        while input.hasBytesAvailable {
            try waitIfPaused()
            if isCancelled { throw TransferError.cancelled }
            let read = buffer.withUnsafeMutableBytes { raw in
                input.read(raw.bindMemory(to: UInt8.self).baseAddress!, maxLength: chunkSize)
            }
            if read < 0 { throw input.streamError ?? TransferError.readFailed(source.lastPathComponent) }
            if read == 0 { break }
            var offset = 0
            while offset < read {
                let written = buffer.withUnsafeBytes { raw in
                    output.write(raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self),
                                 maxLength: read - offset)
                }
                if written <= 0 {
                    throw output.streamError ?? TransferError.writeFailed(destination.lastPathComponent)
                }
                offset += written
                copied += Int64(written)
                writtenForFile += Int64(written)
                reportProgress(index: index, count: count, name: source.lastPathComponent,
                               copied: copied, total: total)
                let limit = currentSpeedLimit
                if limit > 0 {
                    let delay = Double(written) / Double(limit)
                    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                }
            }
        }
        if expected > 0 && writtenForFile < expected {
            throw TransferError.shortWrite(source.lastPathComponent)
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: part, to: destination)
        if let attributes = try? fm.attributesOfItem(atPath: source.path) {
            let allowed: Set<FileAttributeKey> = [.modificationDate, .creationDate, .posixPermissions]
            try? fm.setAttributes(attributes.filter { allowed.contains($0.key) }, ofItemAtPath: destination.path)
        }
    }

    private func reportProgress(index: Int, count: Int, name: String, copied: Int64, total: Int64) {
        let fraction = total > 0 ? min(1, Double(copied) / Double(total)) : 0
        report(Snapshot(index: index, count: count, name: name,
                        fraction: fraction, bytesDone: copied, bytesTotal: total))
    }
}

enum TransferError: LocalizedError {
    case cancelled
    case cannotRead(String)
    case cannotWrite(String)
    case readFailed(String)
    case writeFailed(String)
    case shortWrite(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "传输已取消"
        case .cannotRead(let name): return "无法读取 \(name)"
        case .cannotWrite(let name): return "无法写入 \(name)"
        case .readFailed(let name): return "读取失败：\(name)"
        case .writeFailed(let name): return "写入失败：\(name)"
        case .shortWrite(let name): return "写入不完整：\(name)"
        }
    }
}
