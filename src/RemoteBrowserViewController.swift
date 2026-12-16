import AppKit

final class RemoteBrowserWindowController: NSWindowController {
    init(profile: RemoteProfile, password: String) {
        let controller = RemoteBrowserViewController(profile: profile, password: password)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = profile.name
        window.appearance = FGTheme.windowAppearance
        window.backgroundColor = FGTheme.opaqueBG
        window.minSize = NSSize(width: 720, height: 480)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1000, height: 700))
        super.init(window: window)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func captureContent(to path: String) {
        guard let window, let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }
}

final class RemoteBrowserViewController: NSViewController {
    private let profile: RemoteProfile
    private let password: String
    private let client: RemoteClient

    private let header = NSView()
    private let pathLabel = FGTheme.label("", size: 12.5, weight: .medium)
    private let backButton = FGButton(symbol: "chevron.left", tooltip: "后退")
    private let forwardButton = FGButton(symbol: "chevron.right", tooltip: "前进")
    private let refreshButton = FGButton(symbol: "arrow.clockwise", tooltip: "刷新")
    private let uploadButton = FGButton(symbol: "arrow.up.circle", tooltip: "上传文件")
    private let downloadButton = FGButton(symbol: "arrow.down.circle", tooltip: "下载选中项")
    private let folderButton = FGButton(symbol: "folder.badge.plus", tooltip: "新建文件夹")
    private let renameButton = FGButton(symbol: "pencil", tooltip: "重命名选中项")
    private let deleteButton = FGButton(symbol: "trash", tooltip: "删除选中项")
    private let listView = FileListView()
    private let statusLabel = FGTheme.label("", size: 10.5, color: FGTheme.textFaint)
    private let progress = NSProgressIndicator()
    private let pauseButton = NSButton(title: "暂停", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let speedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let emptyLabel = FGTheme.label("", size: 12, color: FGTheme.textFaint)

    private var entries: [RemoteEntry] = []
    private var currentPath: String
    private var history: [String] = []
    private var historyIndex = -1
    private var operation: RemoteOperation?
    private var transferName = ""
    private var uploadQueue: [URL] = []
    private var transferActive = false
    private var didLoad = false
    private var loadGeneration = 0
    private var playerWindow: PlayerWindowController?
    private var previewWindow: RemotePreviewWindowController?
    private var entryCache: [String: [RemoteEntry]] = [:]
    private var retryScheduled = false

    init(profile: RemoteProfile, password: String) {
        self.profile = profile
        self.password = password
        self.client = RemoteClient(profile: profile, password: password)
        self.currentPath = RemotePath.normalize(profile.rootPath)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { operation?.cancel() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.opaqueBG.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHeader()
        buildList()
        buildFooter()
        buildEmpty()
        updateButtons()
        load(path: currentPath, push: true)
        scheduleQA()
    }

    private func scheduleQA() {
        let args = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? {
            if let exact = args.first(where: { $0.hasPrefix(name + "=") }) {
                return String(exact.dropFirst(name.count + 1))
            }
            if let index = args.firstIndex(of: name), args.indices.contains(index + 1) { return args[index + 1] }
            return nil
        }
        if let index = value("--remote-speed"), let speed = Int(index) { speedPopup.selectItem(at: speed) }
        if let path = value("--remote-download") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.qaDownloadFirst(to: path)
            }
        }
        if let path = value("--remote-upload") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.qaUpload(path: path)
            }
        }
        if let text = value("--remote-pause-after"), let seconds = Double(text) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.togglePause()
            }
        }
        if let text = value("--remote-resume-after"), let seconds = Double(text) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.togglePause()
            }
        }
        if value("--remote-cancel-after") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                self?.cancelTransfer()
            }
        }
        if let name = value("--remote-open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, let entry = self.entries.first(where: { $0.name == name }) else { return }
                self.openRemote(entry)
            }
        }
        if let name = value("--remote-delete") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                guard let self, let entry = self.entries.first(where: { $0.name == name }) else { return }
                self.client.remove(path: entry.path, isDirectory: entry.isDirectory) { result in
                    self.handle(result, success: "已删除 \(name)")
                }
            }
        }
    }

    private func qaDownloadFirst(to path: String) {
        guard !transferActive, let entry = entries.first(where: { !$0.isDirectory }) else { return }
        startDownload(entry, to: URL(fileURLWithPath: path), openAfter: false)
    }

    private func qaUpload(path: String) {
        upload([URL(fileURLWithPath: path)])
    }

    private func buildHeader() {
        header.wantsLayer = true
        header.layer?.backgroundColor = FGTheme.overlay(0.045).cgColor
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(pathLabel)

        let buttons: [(FGButton, Selector)] = [
            (backButton, #selector(goBack)),
            (forwardButton, #selector(goForward)),
            (refreshButton, #selector(refresh)),
            (uploadButton, #selector(uploadFiles)),
            (downloadButton, #selector(downloadSelection)),
            (folderButton, #selector(newFolder)),
            (renameButton, #selector(renameSelection)),
            (deleteButton, #selector(deleteSelection))
        ]
        for (button, action) in buttons {
            button.target = self
            button.action = action
            header.addSubview(button)
        }

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 54),

            backButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            backButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
            forwardButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            refreshButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 8),
            refreshButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),

            deleteButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            deleteButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            renameButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -6),
            renameButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            folderButton.trailingAnchor.constraint(equalTo: renameButton.leadingAnchor, constant: -6),
            folderButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            downloadButton.trailingAnchor.constraint(equalTo: folderButton.leadingAnchor, constant: -6),
            downloadButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            uploadButton.trailingAnchor.constraint(equalTo: downloadButton.leadingAnchor, constant: -6),
            uploadButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),

            pathLabel.leadingAnchor.constraint(equalTo: refreshButton.trailingAnchor, constant: 12),
            pathLabel.trailingAnchor.constraint(equalTo: uploadButton.leadingAnchor, constant: -10),
            pathLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
    }

    private func buildList() {
        let columnHeader = NSView()
        columnHeader.wantsLayer = true
        columnHeader.layer?.backgroundColor = FGTheme.overlay(0.018).cgColor
        columnHeader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(columnHeader)

        let nameHeader = FGTheme.label("名称", size: 10.5, color: FGTheme.textFaint)
        let sizeHeader = FGTheme.label("大小", size: 10.5, color: FGTheme.textFaint)
        let dateHeader = FGTheme.label("修改日期", size: 10.5, color: FGTheme.textFaint)
        [nameHeader, sizeHeader, dateHeader].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            columnHeader.addSubview($0)
        }

        listView.translatesAutoresizingMaskIntoConstraints = false
        listView.compactRows = false
        listView.onSelectionChange = { [weak self] in self?.updateButtons() }
        listView.onActivate = { [weak self] row in self?.activate(row: row) }
        listView.onOpen = { [weak self] in self?.openSelection() }
        listView.onDelete = { [weak self] in self?.deleteSelection() }
        listView.onDropURLs = { [weak self] urls in self?.upload(urls) }
        listView.menuProvider = { [weak self] _ in self?.contextMenu() }
        view.addSubview(listView)

        NSLayoutConstraint.activate([
            columnHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            columnHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            columnHeader.topAnchor.constraint(equalTo: header.bottomAnchor),
            columnHeader.heightAnchor.constraint(equalToConstant: 26),

            nameHeader.leadingAnchor.constraint(equalTo: columnHeader.leadingAnchor, constant: 42),
            nameHeader.centerYAnchor.constraint(equalTo: columnHeader.centerYAnchor),
            dateHeader.trailingAnchor.constraint(equalTo: columnHeader.trailingAnchor, constant: -10),
            dateHeader.centerYAnchor.constraint(equalTo: columnHeader.centerYAnchor),
            sizeHeader.trailingAnchor.constraint(equalTo: dateHeader.leadingAnchor, constant: -8),
            sizeHeader.centerYAnchor.constraint(equalTo: columnHeader.centerYAnchor),

            listView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listView.topAnchor.constraint(equalTo: columnHeader.bottomAnchor),
            listView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -28)
        ])
    }

    private func buildFooter() {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = FGTheme.stroke.cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(line)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.doubleValue = 0
        progress.controlSize = .small
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(progress)

        for button in [pauseButton, cancelButton] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.font = FGTheme.font(10.5)
            button.contentTintColor = FGTheme.accent
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
        }
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        cancelButton.target = self
        cancelButton.action = #selector(cancelTransfer)

        speedPopup.addItems(withTitles: ["不限速", "1 MB/s", "5 MB/s", "10 MB/s"])
        speedPopup.selectItem(at: 0)
        speedPopup.font = FGTheme.font(10.5)
        speedPopup.isBordered = false
        speedPopup.isHidden = true
        speedPopup.translatesAutoresizingMaskIntoConstraints = false
        speedPopup.target = self
        speedPopup.action = #selector(speedChanged)
        view.addSubview(speedPopup)

        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -27),
            line.heightAnchor.constraint(equalToConstant: 1),

            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            statusLabel.centerYAnchor.constraint(equalTo: view.bottomAnchor, constant: -13),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: speedPopup.leadingAnchor, constant: -8),

            cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            cancelButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            pauseButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            speedPopup.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -6),
            speedPopup.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            speedPopup.widthAnchor.constraint(equalToConstant: 76),

            progress.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progress.bottomAnchor.constraint(equalTo: line.topAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2)
        ])
    }

    private func buildEmpty() {
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    // MARK: - Navigation

    private func load(path: String, push: Bool) {
        let normalized = RemotePath.normalize(path)
        currentPath = normalized
        pathLabel.stringValue = normalized
        statusLabel.stringValue = "载入中…"
        emptyLabel.stringValue = ""
        emptyLabel.isHidden = true
        updateButtons()
        loadGeneration += 1
        let generation = loadGeneration
        client.list(path: normalized) { [weak self] result in
            guard let self, generation == self.loadGeneration else { return }
            switch result {
            case .success(let entries):
                let visible = entries.filter { !$0.name.hasSuffix(".filegent-part") }
                self.entries = visible
                self.entryCache[normalized] = visible
                self.retryScheduled = false
                self.listView.reloadData(items: visible.map(FileItem.init(remote:)))
                self.statusLabel.stringValue = "\(visible.count) 项 · \(self.profile.kind.rawValue)"
                self.emptyLabel.stringValue = visible.isEmpty ? "这个文件夹是空的" : ""
                self.emptyLabel.isHidden = !visible.isEmpty
                if push { self.pushHistory(normalized) }
                self.updateButtons()
            case .failure(let error):
                if let cached = self.entryCache[normalized] {
                    self.entries = cached
                    self.listView.reloadData(items: cached.map(FileItem.init(remote:)))
                    self.statusLabel.stringValue = "连接中断 · 显示上次缓存"
                    self.emptyLabel.stringValue = ""
                    self.emptyLabel.isHidden = !cached.isEmpty
                } else {
                    self.statusLabel.stringValue = "读取失败"
                    self.entries = []
                    self.listView.reloadData(items: [])
                    self.emptyLabel.stringValue = error.localizedDescription
                    self.emptyLabel.isHidden = false
                }
                self.updateButtons()
                if !self.retryScheduled {
                    self.retryScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self else { return }
                        self.retryScheduled = false
                        self.load(path: normalized, push: false)
                    }
                }
            }
        }
    }

    private func pushHistory(_ path: String) {
        if historyIndex >= 0, history.indices.contains(historyIndex), history[historyIndex] == path { return }
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(path)
        historyIndex = history.count - 1
    }

    @objc private func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        load(path: history[historyIndex], push: false)
    }

    @objc private func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        load(path: history[historyIndex], push: false)
    }

    @objc private func refresh() { load(path: currentPath, push: false) }

    private func activate(row: Int) {
        guard entries.indices.contains(row) else { return }
        let entry = entries[row]
        if entry.isDirectory {
            load(path: entry.path, push: true)
        } else {
            openRemote(entry)
        }
    }

    private func openSelection() {
        guard let entry = selectedEntry else { return }
        activate(row: entries.firstIndex(of: entry) ?? 0)
    }

    private var selectedEntry: RemoteEntry? {
        let row = listView.selectedRow
        guard entries.indices.contains(row) else { return nil }
        return entries[row]
    }

    private func updateButtons() {
        backButton.isEnabled = historyIndex > 0
        forwardButton.isEnabled = historyIndex < history.count - 1
        let hasSelection = selectedEntry != nil
        downloadButton.isEnabled = hasSelection && !transferActive
        renameButton.isEnabled = hasSelection && !transferActive
        deleteButton.isEnabled = hasSelection && !transferActive
        uploadButton.isEnabled = !transferActive
        folderButton.isEnabled = !transferActive
        refreshButton.isEnabled = !transferActive
        backButton.isEnabled = backButton.isEnabled && !transferActive
        forwardButton.isEnabled = forwardButton.isEnabled && !transferActive
    }

    // MARK: - Actions

    @objc private func newFolder() {
        let alert = NSAlert()
        alert.messageText = "新建文件夹"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "文件夹名称"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validName(name) else { return }
        client.makeDirectory(path: RemotePath.join(currentPath, name)) { [weak self] result in
            self?.handle(result, success: "已创建文件夹")
        }
    }

    @objc private func renameSelection() {
        guard let entry = selectedEntry else { return }
        let alert = NSAlert()
        alert.messageText = "重命名"
        alert.informativeText = entry.name
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = entry.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validName(name), name != entry.name else { return }
        client.rename(path: entry.path, to: name) { [weak self] result in
            self?.handle(result, success: "已重命名")
        }
    }

    @objc private func deleteSelection() {
        guard let entry = selectedEntry else { return }
        let alert = NSAlert()
        alert.messageText = "删除「\(entry.name)」？"
        if entry.isDirectory {
            alert.informativeText = "SFTP 会递归删除文件夹内的全部内容；WebDAV 也会递归删除。"
        }
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        client.remove(path: entry.path, isDirectory: entry.isDirectory) { [weak self] result in
            self?.handle(result, success: "已删除")
        }
    }

    @objc private func downloadSelection() {
        guard let entry = selectedEntry, !entry.isDirectory else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.name
        panel.canCreateDirectories = true
        panel.title = "下载到本地"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startDownload(entry, to: url, openAfter: false)
    }

    private func startDownload(_ entry: RemoteEntry, to url: URL, openAfter: Bool,
                               onSuccess: (() -> Void)? = nil) {
        guard !transferActive else { return }
        beginTransfer(name: "下载 \(entry.name)", total: entry.size)
        let op = client.download(entry: entry, to: url, speedLimit: selectedSpeed, completion: { [weak self] result in
            guard let self else { return }
            self.endTransfer()
            switch result {
            case .success:
                self.statusLabel.stringValue = "已下载 \(entry.name)"
                if openAfter { NSWorkspace.shared.open(url) }
                onSuccess?()
            case .failure(let error):
                if case RemoteError.cancelled = error {
                    self.statusLabel.stringValue = "已取消，未完成部分已保留，可再次下载续传"
                } else {
                    self.statusLabel.stringValue = "下载失败"
                    self.show(error, title: "下载失败")
                }
            }
        })
        operation = op
        op?.onProgress = { [weak self] done, total in
            guard let self, self.transferActive else { return }
            if total > 0 {
                self.progress.isIndeterminate = false
                self.progress.doubleValue = min(1, Double(done) / Double(total))
                let percent = Int(min(1, Double(done) / Double(total)) * 100)
                let size = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                self.statusLabel.stringValue = "\(self.transferName) · \(percent)% · \(size)"
            } else {
                self.progress.isIndeterminate = true
            }
        }
        if op == nil { endTransfer() }
    }

    private func openRemote(_ entry: RemoteEntry) {
        let item = FileItem(remote: entry)
        if item.isVideo {
            playRemoteVideo(entry)
        } else if item.isImage || item.isPDF || item.isText {
            previewRemote(entry)
        } else {
            let cache = cacheURL(for: entry)
            if FileManager.default.fileExists(atPath: cache.path) {
                NSWorkspace.shared.open(cache)
            } else {
                startDownload(entry, to: cache, openAfter: true)
            }
        }
    }

    private func playRemoteVideo(_ entry: RemoteEntry) {
        let videos = entries.filter { FileItem(remote: $0).isVideo }
        guard let start = videos.firstIndex(where: { $0.path == entry.path }) else { return }
        let firstCache = cacheURL(for: entry)
        if FileManager.default.fileExists(atPath: firstCache.path) {
            openRemotePlayer(videos: videos, startIndex: start)
            return
        }
        startDownload(entry, to: firstCache, openAfter: false) { [weak self] in
            self?.openRemotePlayer(videos: videos, startIndex: start)
        }
    }

    private func openRemotePlayer(videos: [RemoteEntry], startIndex: Int) {
        let items = videos.map { FileItem(url: cacheURL(for: $0)) }
        let loader: RemoteItemLoader = { [weak self] index, completion in
            guard let self, videos.indices.contains(index) else { completion(nil); return }
            let target = videos[index]
            let cache = self.cacheURL(for: target)
            if FileManager.default.fileExists(atPath: cache.path) {
                completion(cache)
                return
            }
            _ = self.client.download(entry: target, to: cache, speedLimit: 0) { result in
                switch result {
                case .success: completion(cache)
                case .failure: completion(nil)
                }
            }
        }
        let controller = PlayerWindowController(items: items, startIndex: startIndex,
                                                 remoteFolderName: currentPath,
                                                 remoteLoader: loader)
        controller.onClose = { [weak self] in self?.playerWindow = nil }
        playerWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
    }

    private func previewRemote(_ entry: RemoteEntry) {
        let cache = cacheURL(for: entry)
        if FileManager.default.fileExists(atPath: cache.path) {
            openPreview(cache, title: entry.name)
        } else {
            startDownload(entry, to: cache, openAfter: false) { [weak self] in
                self?.openPreview(cache, title: entry.name)
            }
        }
    }

    private func openPreview(_ url: URL, title: String) {
        let controller = RemotePreviewWindowController(item: FileItem(url: url), title: title)
        previewWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
    }

    private func cacheURL(for entry: RemoteEntry) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FileGent/Remote/\(profile.id)", isDirectory: true)
        let directory = base.appendingPathComponent(RemotePath.parent(entry.path), isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(entry.name)
    }

    @objc private func uploadFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = "上传到 \(currentPath)"
        guard panel.runModal() == .OK else { return }
        upload(panel.urls)
    }

    private func upload(_ urls: [URL]) {
        guard !transferActive else { return }
        uploadQueue = urls
        startNextUpload()
    }

    private func startNextUpload() {
        guard !uploadQueue.isEmpty else { return }
        let url = uploadQueue.removeFirst()
        beginTransfer(name: "上传 \(url.lastPathComponent)", total: 0)
        let op = client.upload(localURL: url, toDirectory: currentPath, speedLimit: selectedSpeed,
                               completion: { [weak self] result in
            guard let self else { return }
            self.endTransfer()
            switch result {
            case .success:
                self.statusLabel.stringValue = "已上传 \(url.lastPathComponent)"
            case .failure(let error):
                if case RemoteError.cancelled = error {
                    self.statusLabel.stringValue = "已取消上传"
                } else {
                    self.statusLabel.stringValue = "上传失败"
                    self.show(error, title: "上传失败")
                }
            }
            if self.uploadQueue.isEmpty { self.refresh() } else { self.startNextUpload() }
        })
        operation = op
        if op == nil { endTransfer() }
    }

    private func beginTransfer(name: String, total: Int64) {
        transferActive = true
        transferName = name
        progress.isHidden = false
        progress.isIndeterminate = total <= 0
        progress.doubleValue = 0
        pauseButton.isHidden = false
        pauseButton.title = "暂停"
        cancelButton.isHidden = false
        speedPopup.isHidden = false
        statusLabel.stringValue = name
        updateButtons()
    }

    private func endTransfer() {
        transferActive = false
        operation = nil
        progress.isHidden = true
        pauseButton.isHidden = true
        cancelButton.isHidden = true
        speedPopup.isHidden = true
        updateButtons()
    }

    @objc private func togglePause() {
        guard let operation else { return }
        if operation.state == .paused {
            operation.resume()
            pauseButton.title = "暂停"
            statusLabel.stringValue = transferName
        } else {
            operation.pause()
            pauseButton.title = "继续"
            statusLabel.stringValue = "已暂停 · \(transferName)"
        }
    }

    @objc private func cancelTransfer() {
        guard let operation else { return }
        operation.cancel()
        cancelButton.isEnabled = false
        statusLabel.stringValue = "正在取消…"
    }

    private var selectedSpeed: Int64 {
        switch speedPopup.indexOfSelectedItem {
        case 1: return 1_000_000
        case 2: return 5_000_000
        case 3: return 10_000_000
        default: return 0
        }
    }

    @objc private func speedChanged() {
        UserDefaults.standard.set(selectedSpeed, forKey: "filegent.remote.speed")
    }

    private func handle(_ result: Result<Void, Error>, success: String) {
        switch result {
        case .success:
            statusLabel.stringValue = success
            refresh()
        case .failure(let error):
            statusLabel.stringValue = "操作失败"
            show(error, title: "远程操作失败")
        }
    }

    private func show(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func validName(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") {
            show(RemoteError.command("名称不能为空，也不能包含 /"), title: "名称无效")
            return false
        }
        return true
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开", action: #selector(ctxOpen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "下载", action: #selector(ctxDownload), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "重命名", action: #selector(ctxRename), keyEquivalent: "").target = self
        menu.addItem(withTitle: "删除", action: #selector(ctxDelete), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "刷新", action: #selector(refresh), keyEquivalent: "").target = self
        return menu
    }

    @objc private func ctxOpen() { openSelection() }
    @objc private func ctxDownload() { downloadSelection() }
    @objc private func ctxRename() { renameSelection() }
    @objc private func ctxDelete() { deleteSelection() }
}

// MARK: - Connect sheet

final class RemoteConnectViewController: NSViewController {
    var onConnect: ((RemoteProfile, String) -> Void)?
    var onCancel: (() -> Void)?

    private let profiles = RemoteProfileStore.shared
    private var saved: [RemoteProfile] = []
    private var selectedExisting: RemoteProfile?
    private let profilePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let kindPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let userField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let rootField = NSTextField()
    private let keyField = NSTextField()
    private let saveCheck = NSButton(checkboxWithTitle: "保存为书签", target: nil, action: nil)
    private let deleteButton = NSButton(title: "删除书签", target: nil, action: nil)
    private var keyRow: NSStackView!
    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let presetHint = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private var pendingPreset: String?

    init(preset: String? = nil) {
        self.pendingPreset = preset
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 600))
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.opaqueBG.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        saved = profiles.load()
        build()
        reloadProfiles()
        applyKindDefaults()
        applyPreset(pendingPreset)
    }

    private func build() {
        let title = FGTheme.label("连接服务器", size: 18, weight: .semibold)
        let subtitle = FGTheme.label("内置 WebDAV 与 SFTP；密码保存在系统钥匙串。", size: 10.5, color: FGTheme.textFaint)
        let titleStack = NSStackView(views: [title, subtitle])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 3
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleStack)

        profilePopup.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged)
        view.addSubview(profilePopup)

        presetPopup.addItems(withTitles: ["手动配置…", "115 网盘（WebDAV）", "百度网盘（OpenList 桥）", "夸克网盘（OpenList 桥）"])
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(presetPopup)
        presetHint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(presetHint)

        kindPopup.addItems(withTitles: RemoteProtocolKind.allCases.map(\.rawValue))
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged)

        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 9
        form.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(form)

        form.addArrangedSubview(row("协议", kindPopup))
        form.addArrangedSubview(row("名称", nameField))
        form.addArrangedSubview(row("地址 / 主机", hostField))
        form.addArrangedSubview(row("端口", portField))
        form.addArrangedSubview(row("用户名", userField))
        form.addArrangedSubview(row("密码", passwordField))
        form.addArrangedSubview(row("根目录", rootField))
        keyRow = row("私钥", keyField)
        form.addArrangedSubview(keyRow)

        hostField.placeholderString = "https://nas.example.com 或 192.168.1.10"
        userField.placeholderString = "可留空"
        passwordField.placeholderString = "SFTP 可改用私钥"
        rootField.placeholderString = "/"
        keyField.placeholderString = "~/.ssh/id_ed25519（仅 SFTP）"
        portField.placeholderString = "默认"

        saveCheck.state = .on
        saveCheck.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(saveCheck)

        deleteButton.bezelStyle = .inline
        deleteButton.isBordered = false
        deleteButton.contentTintColor = FGTheme.textDim
        deleteButton.target = self
        deleteButton.action = #selector(deleteBookmark)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(deleteButton)

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        let connect = NSButton(title: "连接", target: self, action: #selector(connect))
        connect.bezelStyle = .rounded
        connect.keyEquivalent = "\r"
        let buttons = NSStackView(views: [deleteButton, cancel, connect])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(buttons)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            titleStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            profilePopup.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            profilePopup.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            profilePopup.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 16),
            profilePopup.heightAnchor.constraint(equalToConstant: 28),

            presetPopup.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            presetPopup.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            presetPopup.topAnchor.constraint(equalTo: profilePopup.bottomAnchor, constant: 8),
            presetPopup.heightAnchor.constraint(equalToConstant: 24),

            presetHint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            presetHint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            presetHint.topAnchor.constraint(equalTo: presetPopup.bottomAnchor, constant: 2),

            form.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            form.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            form.topAnchor.constraint(equalTo: presetHint.bottomAnchor, constant: 8),

            saveCheck.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            saveCheck.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 12),

            buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20)
        ])
    }

    private func row(_ label: String, _ field: NSView) -> NSStackView {
        let name = FGTheme.label(label, size: 11, color: FGTheme.textDim)
        name.alignment = .right
        name.translatesAutoresizingMaskIntoConstraints = false
        name.widthAnchor.constraint(equalToConstant: 82).isActive = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        let stack = NSStackView(views: [name, field])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        return stack
    }

    private func reloadProfiles() {
        profilePopup.removeAllItems()
        profilePopup.addItem(withTitle: "新建连接…")
        for profile in saved {
            profilePopup.addItem(withTitle: "\(profile.name) · \(profile.kind.rawValue)")
        }
        profilePopup.selectItem(at: 0)
        selectedExisting = nil
        deleteButton.isHidden = true
        clearFields()
    }

    private func clearFields() {
        nameField.stringValue = ""
        hostField.stringValue = ""
        portField.stringValue = ""
        userField.stringValue = ""
        passwordField.stringValue = ""
        rootField.stringValue = "/"
        keyField.stringValue = ""
        saveCheck.state = .on
    }

    @objc private func profileChanged() {
        let index = profilePopup.indexOfSelectedItem
        guard index > 0, saved.indices.contains(index - 1) else {
            selectedExisting = nil
            deleteButton.isHidden = true
            clearFields()
            applyKindDefaults()
            return
        }
        let profile = saved[index - 1]
        selectedExisting = profile
        deleteButton.isHidden = false
        nameField.stringValue = profile.name
        hostField.stringValue = profile.host
        portField.stringValue = profile.port > 0 ? String(profile.port) : ""
        userField.stringValue = profile.username
        passwordField.stringValue = profiles.password(for: profile)
        rootField.stringValue = profile.rootPath
        keyField.stringValue = profile.privateKeyPath
        kindPopup.selectItem(at: profile.kind == .webdav ? 0 : 1)
        saveCheck.state = .on
        applyKindDefaults(forcePort: false)
    }

    @objc private func kindChanged() {
        applyKindDefaults(forcePort: true)
    }

    private func applyKindDefaults(forcePort: Bool = true) {
        let isSFTP = kindPopup.indexOfSelectedItem == 1
        keyRow.isHidden = !isSFTP
        hostField.placeholderString = isSFTP ? "nas.local 或 192.168.1.10" : "https://nas.example.com"
        if forcePort {
            portField.stringValue = isSFTP ? "22" : ""
        }
    }

    @objc private func presetChanged() {
        let index = presetPopup.indexOfSelectedItem
        switch index {
        case 1: applyPreset("115")
        case 2: applyPreset("baidu")
        case 3: applyPreset("quark")
        default:
            presetHint.stringValue = ""
        }
    }

    private func applyPreset(_ preset: String?) {
        guard let preset else { return }
        switch preset {
        case "115":
            presetPopup.selectItem(at: 1)
            kindPopup.selectItem(at: 0)
            applyKindDefaults(forcePort: false)
            nameField.stringValue = "115 网盘"
            hostField.stringValue = "https://webdav.115.com"
            portField.stringValue = "443"
            rootField.stringValue = "/"
            userField.stringValue = ""
            passwordField.stringValue = ""
            presetHint.stringValue = "填 115 网页版「设置 → 账号安全 → WebDAV 服务」生成的专用用户名 / 密码，不是登录密码。"
            presetHint.toolTip = presetHint.stringValue
        case "baidu":
            applyOpenListBridge(name: "百度网盘（OpenList）")
            presetHint.stringValue = "先在 OpenList 里添加自己的百度账号并开启 WebDAV；这里填 OpenList 的用户名/密码，不是百度密码。"
            presetHint.toolTip = "OpenList 默认 WebDAV 地址：http://127.0.0.1:5244/dav；账号在 OpenList 管理页添加。FileGent 不内置任何百度开发者凭据。"
        case "quark":
            applyOpenListBridge(name: "夸克网盘（OpenList）", presetIndex: 3)
            presetHint.stringValue = "先在 OpenList 里添加自己的夸克账号并开启 WebDAV；这里填 OpenList 的用户名/密码，不是夸克密码。"
            presetHint.toolTip = "OpenList 默认 WebDAV 地址：http://127.0.0.1:5244/dav；夸克无公开文件 API，FileGent 只作为通用 WebDAV 客户端。"

        default:
            break
        }
    }

    private func applyOpenListBridge(name: String, presetIndex: Int = 2) {
        presetPopup.selectItem(at: presetIndex)
        kindPopup.selectItem(at: 0)
        applyKindDefaults(forcePort: false)
        nameField.stringValue = name
        hostField.stringValue = "http://127.0.0.1:5244/dav"
        portField.stringValue = "5244"
        rootField.stringValue = "/"
        userField.stringValue = ""
        passwordField.stringValue = ""
        saveCheck.state = .on
    }

    @objc private func deleteBookmark() {
        guard let profile = selectedExisting else { return }
        let alert = NSAlert()
        alert.messageText = "删除书签「\(profile.name)」？"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        profiles.remove(profile)
        saved = profiles.load()
        reloadProfiles()
    }

    @objc private func cancel() { onCancel?() }

    @objc private func connect() {
        let kind: RemoteProtocolKind = kindPopup.indexOfSelectedItem == 1 ? .sftp : .webdav
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = rootField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            show("请填写服务器地址或主机"); return
        }
        let finalName = name.isEmpty ? host : name
        let port = Int(portField.stringValue) ?? (kind == .sftp ? 22 : 0)
        let profile = RemoteProfile(id: selectedExisting?.id ?? UUID().uuidString,
                                    name: finalName, kind: kind, host: host, port: port,
                                    username: user, rootPath: root.isEmpty ? "/" : root,
                                    privateKeyPath: kind == .sftp ? keyField.stringValue : "")
        let password = passwordField.stringValue
        if password.isEmpty && profile.privateKeyPath.isEmpty {
            show("请填写密码，或为 SFTP 选择私钥"); return
        }
        if saveCheck.state == .on || selectedExisting != nil {
            profiles.upsert(profile, password: password)
        }
        onConnect?(profile, password)
    }

    private func show(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "无法连接"
        alert.informativeText = message
        alert.runModal()
    }
}
