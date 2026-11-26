import AppKit

/// 压缩包内部浏览：把归档内的路径当成只读目录树，双击文件按需解压到临时目录再打开。
final class ArchiveBrowserWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    var onClose: (() -> Void)?

    private struct Entry {
        let path: String
        let isDirectory: Bool
        let size: Int64?
    }

    private struct Row {
        let name: String
        let path: String
        let isDirectory: Bool
        let size: Int64?
    }

    private let archiveURL: URL
    private var entries: [Entry] = []
    private var rows: [Row] = []
    private var currentPrefix = ""
    private var extracted: [String: URL] = [:]
    private lazy var tempRoot: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileGentArchive-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let pathBar = NSStackView()
    private let countLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let loadingLabel = FGTheme.label("正在读取压缩包…", size: 12, color: FGTheme.textDim)
    private let backButton = FGButton(symbol: "chevron.left", tooltip: "返回上一层")

    init(url: URL) {
        archiveURL = url
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "压缩包 · \(url.lastPathComponent)"
        window.minSize = NSSize(width: 620, height: 380)
        window.backgroundColor = FGTheme.bg
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        buildUI()
        loadEntries()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = FGTheme.bg.cgColor

        let top = NSView()
        top.wantsLayer = true
        top.layer?.backgroundColor = FGTheme.bgLift.cgColor
        top.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(top)

        backButton.target = self
        backButton.action = #selector(goBack)
        backButton.isEnabled = false
        top.addSubview(backButton)

        pathBar.orientation = .horizontal
        pathBar.alignment = .centerY
        pathBar.spacing = 4
        pathBar.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(pathBar)

        let extractButton = NSButton(title: "解压全部…", target: self, action: #selector(extractAll))
        extractButton.bezelStyle = .rounded
        extractButton.font = FGTheme.font(11.5, .medium)
        extractButton.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(extractButton)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(countLabel)

        table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = FGTheme.bg
        table.gridStyleMask = []
        table.allowsMultipleSelection = false
        table.doubleAction = #selector(openSelectedRow)
        table.target = self
        table.dataSource = self
        table.delegate = self
        table.frame = NSRect(x: 0, y: 0, width: 900, height: 560)
        for (title, width) in [("名称", 430.0), ("大小", 100.0), ("路径", 320.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.headerView = NSTableHeaderView()

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(loadingLabel)

        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.heightAnchor.constraint(equalToConstant: 42),
            backButton.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 12),
            backButton.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            pathBar.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 8),
            pathBar.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            pathBar.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -10),
            countLabel.trailingAnchor.constraint(equalTo: extractButton.leadingAnchor, constant: -12),
            countLabel.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            extractButton.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -12),
            extractButton.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            loadingLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            loadingLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        rebuildPathBar()
    }

    private func loadEntries() {
        loadingLabel.isHidden = false
        let url = archiveURL
        DispatchQueue.global(qos: .userInitiated).async {
            let parsed = Self.parseEntries(url)
            DispatchQueue.main.async {
                self.entries = parsed
                self.loadingLabel.isHidden = true
                self.refresh()
            }
        }
    }

    private static func parseEntries(_ url: URL) -> [Entry] {
        let output = runOutput("/usr/bin/tar", ["-tvf", url.path])
        guard let output else { return [] }
        var entries: [Entry] = []
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard parts.count >= 9 else { continue }
            let perms = String(parts[0])
            guard !perms.hasPrefix("l") else { continue }
            let name = parts[8...].joined(separator: " ")
            var clean = name
            while clean.hasPrefix("./") { clean.removeFirst(2) }
            guard !clean.isEmpty, !clean.contains("..") else { continue }
            let isDirectory = perms.hasPrefix("d") || clean.hasSuffix("/")
            if clean.hasSuffix("/") { clean.removeLast() }
            let size = isDirectory ? nil : Int64(parts[4])
            entries.append(Entry(path: clean, isDirectory: isDirectory, size: size))
        }
        return entries
    }

    @discardableResult
    private static func runOutput(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private func refresh() {
        var directoryRows: [String: Row] = [:]
        var fileRows: [Row] = []
        for entry in entries {
            guard !entry.path.isEmpty else { continue }
            if !currentPrefix.isEmpty {
                guard entry.path.hasPrefix(currentPrefix) else { continue }
            }
            let remainder = String(entry.path.dropFirst(currentPrefix.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !remainder.isEmpty else { continue }
            if let slash = remainder.firstIndex(of: "/") {
                let name = String(remainder[..<slash])
                let path = currentPrefix + name + "/"
                directoryRows[name] = Row(name: name, path: path, isDirectory: true, size: nil)
            } else if entry.isDirectory {
                directoryRows[remainder] = Row(name: remainder, path: currentPrefix + remainder + "/",
                                               isDirectory: true, size: nil)
            } else {
                fileRows.append(Row(name: remainder, path: currentPrefix + remainder,
                                    isDirectory: false, size: entry.size))
            }
        }
        rows = directoryRows.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            + fileRows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        table.reloadData()
        countLabel.stringValue = "\(rows.count) 项"
        backButton.isEnabled = !currentPrefix.isEmpty
        rebuildPathBar()
    }

    private func rebuildPathBar() {
        pathBar.arrangedSubviews.forEach {
            pathBar.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        pathBar.addArrangedSubview(pathButton(title: "归档根", prefix: ""))
        let components = currentPrefix.split(separator: "/").map(String.init)
        var prefix = ""
        for component in components {
            let chevron = FGTheme.label("›", size: 10, color: FGTheme.textFaint)
            pathBar.addArrangedSubview(chevron)
            prefix += component + "/"
            pathBar.addArrangedSubview(pathButton(title: component, prefix: prefix))
        }
    }

    private func pathButton(title: String, prefix: String) -> FGArchivePathButton {
        let button = FGArchivePathButton(title: title, target: self, action: #selector(pathClicked(_:)))
        button.isBordered = false
        button.controlSize = .small
        button.font = FGTheme.font(10.5, .medium)
        button.contentTintColor = prefix == currentPrefix ? FGTheme.accent : FGTheme.textDim
        button.prefix = prefix
        return button
    }

    @objc private func pathClicked(_ sender: FGArchivePathButton) {
        let prefix = sender.prefix
        currentPrefix = prefix
        refresh()
    }

    @objc private func goBack() {
        guard !currentPrefix.isEmpty else { return }
        var comps = currentPrefix.split(separator: "/").map(String.init)
        comps.removeLast()
        currentPrefix = comps.isEmpty ? "" : comps.joined(separator: "/") + "/"
        refresh()
    }

    @objc private func openSelectedRow() {
        let index = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(index) else { return }
        let row = rows[index]
        if row.isDirectory {
            currentPrefix = row.path
            refresh()
        } else {
            openFile(row)
        }
    }

    private func openFile(_ row: Row) {
        if let cached = extracted[row.path], FileManager.default.fileExists(atPath: cached.path) {
            NSWorkspace.shared.open(cached)
            return
        }
        loadingLabel.isHidden = false
        loadingLabel.stringValue = "正在解压 \(row.name)…"
        let archive = archiveURL
        let target = tempRoot.appendingPathComponent(row.path)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                if archive.pathExtension.lowercased() == "zip" {
                    try Self.extractZipEntry(archive: archive, path: row.path, to: target)
                } else {
                    try Self.extractTarEntry(archive: archive, path: row.path, into: self.tempRoot)
                }
                DispatchQueue.main.async {
                    self.loadingLabel.isHidden = true
                    self.extracted[row.path] = target
                    NSWorkspace.shared.open(target)
                }
            } catch {
                DispatchQueue.main.async {
                    self.loadingLabel.isHidden = true
                    self.showError(error.localizedDescription)
                }
            }
        }
    }

    private static func extractZipEntry(archive: URL, path: String, to target: URL) throws {
        FileManager.default.createFile(atPath: target.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: target.path) else {
            throw NSError(domain: "FileGentArchive", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法写入临时文件"])
        }
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, path]
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "FileGentArchive", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "解压失败：\(path)"])
        }
    }

    private static func extractTarEntry(archive: URL, path: String, into root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xf", archive.path, "-C", root.path, path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "FileGentArchive", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "解压失败：\(path)"])
        }
    }

    @objc private func extractAll() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "解压到这里"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            let archive = self.archiveURL
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                if archive.pathExtension.lowercased() == "zip" {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    process.arguments = ["-x", "-k", archive.path, destination.path]
                } else {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                    process.arguments = ["-xf", archive.path, "-C", destination.path]
                }
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        DispatchQueue.main.async { NSWorkspace.shared.open(destination) }
                    } else {
                        DispatchQueue.main.async { self.showError("解压全部失败") }
                    }
                } catch {
                    DispatchQueue.main.async { self.showError(error.localizedDescription) }
                }
            }
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "压缩包操作失败"
        alert.informativeText = message
        alert.runModal()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let identifier = tableColumn?.identifier.rawValue ?? ""
        if identifier == "名称" {
            let cell = NSTableCellView()
            let icon = NSImageView()
            icon.image = FGTheme.symbol(item.isDirectory ? "folder.fill" : "doc.fill", size: 14)
            icon.contentTintColor = item.isDirectory ? FGTheme.accent : FGTheme.textDim
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            let label = NSTextField(labelWithString: item.name)
            label.font = FGTheme.font(11.5, .medium)
            label.textColor = FGTheme.text
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
        let text: String
        if identifier == "大小" {
            text = item.isDirectory ? "—" : item.size.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? "—"
        } else {
            text = (currentPrefix + item.name)
        }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: text)
        label.font = FGTheme.font(10, .regular)
        label.textColor = identifier == "大小" ? FGTheme.textDim : FGTheme.textFaint
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }

    func tableViewSelectionDidChange(_ notification: Notification) {}

    func windowWillClose(_ notification: Notification) { onClose?() }
}

private final class FGArchivePathButton: NSButton {
    var prefix = ""
}
