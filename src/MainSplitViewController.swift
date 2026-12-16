import AppKit
import Quartz

final class MainSplitViewController: NSSplitViewController, NSMenuItemValidation {
    private final class PaneHistory {
        var entries: [URL] = []
        var index = 0
    }

    private static var windowSeed = 0
    private let accentSeed = MainSplitViewController.windowSeed

    private let sidebar = SidebarViewController()
    private let fileList = FileListViewController()
    private let browserHost = BrowserPaneHostViewController()
    private let preview = PreviewViewController()

    private var panes: [FileListViewController] = []
    private var activePaneIndex = 0
    private var paneHistories: [ObjectIdentifier: PaneHistory] = [:]
    private var paneCount = 1
    private var tabPersistencePrefix = "main"
    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!
    private var playerWindow: PlayerWindowController?
    private var remoteWindow: RemoteBrowserWindowController?
    private var initialURL: URL?
    private var didSetInitialDivider = false
    private var showHiddenFiles = false
    private var clickMonitor: Any?

    private var activeList: FileListViewController {
        panes.indices.contains(activePaneIndex) ? panes[activePaneIndex] : fileList
    }

    init(initialURL: URL?) {
        self.initialURL = initialURL
        MainSplitViewController.windowSeed += 1
        super.init(nibName: nil, bundle: nil)
    }

    /// 供启动恢复使用：TCC 保护目录不自动打开，避免启动即弹授权框。
    static func launchSafeURL(_ url: URL) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let protected = ["Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music"]
        let path = url.standardizedFileURL.path
        for name in protected {
            let folder = home.appendingPathComponent(name).standardizedFileURL.path
            if path == folder || path.hasPrefix(folder + "/") { return home }
        }
        return url
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.wantsLayer = true
        splitView.layer?.backgroundColor = FGTheme.isFrosted ? NSColor.clear.cgColor : FGTheme.bg.cgColor

        panes = [fileList]
        fileList.delegate = self

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 240
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = .defaultLow

        browserHost.accentOffset = accentSeed
        browserHost.onPaneCount = { [weak self] count in self?.setPaneCount(count) }
        browserHost.onToggleSidebar = { [weak self] in self?.menuToggleSidebar(nil) }
        browserHost.onToggleInspector = { [weak self] in self?.menuToggleInspector(nil) }
        browserHost.onToggleHidden = { [weak self] in self?.menuToggleHiddenFiles(nil) }
        browserHost.onRestoreWindows = { (NSApp.delegate as? AppDelegate)?.restoreAllWindowSizes(nil) }
        browserHost.setShowHidden(showHiddenFiles)
        browserHost.setPanes(panes)
        let browserItem = NSSplitViewItem(viewController: browserHost)
        browserItem.minimumThickness = 700
        browserItem.holdingPriority = .init(rawValue: 250)

        inspectorItem = NSSplitViewItem(viewController: preview)
        inspectorItem.minimumThickness = 290
        inspectorItem.maximumThickness = 420
        inspectorItem.canCollapse = true
        inspectorItem.holdingPriority = .defaultLow

        addSplitViewItem(sidebarItem)
        addSplitViewItem(browserItem)
        addSplitViewItem(inspectorItem)

        sidebar.delegate = self
        preview.onPlay = { [weak self] item, siblings in
            self?.openPlayer(selected: item, siblings: siblings)
        }
        preview.onStep = { [weak self] delta in
            self?.activeList.selectSibling(offset: delta)
        }

        // 没有显式 --open 时不要先扫家目录：家目录里的媒体 / 照片目录会让
        // 系统在启动阶段判定 TCC。优先落到用户的「开发台」（存在时），
        // 否则落到 /Applications；两者都不含家目录受保护子项。
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultStart = FileManager.default.fileExists(atPath: home.appendingPathComponent("开发台").path)
            ? home.appendingPathComponent("开发台", isDirectory: true)
            : URL(fileURLWithPath: "/Applications", isDirectory: true)
        let start = initialURL ?? defaultStart
        navigate(to: start, push: true, on: fileList)
        browserHost.setActiveIndex(0)
        assignTabPersistenceKeys()

        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            var hit = event.window?.contentView?.hitTest(event.locationInWindow)
            while let current = hit {
                if let pane = self.panes.first(where: { $0.view === current }) {
                    self.activatePane(pane)
                    break
                }
                hit = current.superview
            }
            return event
        }
    }

    deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = activeList
        panel.delegate = activeList
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !didSetInitialDivider else { return }
        didSetInitialDivider = true
        let width = view.bounds.width
        splitView.setPosition(214, ofDividerAt: 0)
        splitView.setPosition(max(214 + 380, width - 330), ofDividerAt: 1)
        view.window?.title = "FileGent"
        activeList.focusList()
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--view=") }) {
            switch raw.replacingOccurrences(of: "--view=", with: "") {
            case "icons": activeList.setViewMode(.icons)
            case "columns": activeList.setViewMode(.columns)
            default: activeList.setViewMode(.list)
            }
        }
        // 目录现在是后台异步加载：自检参数等首次加载完成后再选，避免落在空列表上。
        let initialList = activeList
        if ProcessInfo.processInfo.arguments.contains("--select-all") {
            initialList.whenLoaded { [weak initialList] in initialList?.selectAllForQA() }
        }
        if ProcessInfo.processInfo.arguments.contains("--select-first") {
            initialList.whenLoaded { [weak initialList] in initialList?.selectRow(0) }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--select=") }),
           let index = Int(raw.replacingOccurrences(of: "--select=", with: "")) {
            initialList.whenLoaded { [weak initialList] in initialList?.selectRow(index) }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-search=") }) {
            let text = raw.replacingOccurrences(of: "--qa-search=", with: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.activeList.qaSearch(text) }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-move=") }) {
            let path = raw.replacingOccurrences(of: "--qa-move=", with: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.activeList.qaMoveFirst(to: URL(fileURLWithPath: path))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-cancel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.activeList.qaCancelTransfer() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-conflict") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.activeList.qaConflictPaste() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-undo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.activeList.qaUndo() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-batch-rename") {
            initialList.whenLoaded { [weak initialList] in initialList?.qaBatchRename() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-regex-rename") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.activeList.qaRegexRename() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-adv-rename") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.activeList.qaAdvancedRename() }
        }
        if ProcessInfo.processInfo.arguments.contains("--rename-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.activeList.showBatchRenamePanel()
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-transfer-speed=") }),
           let index = Int(raw.replacingOccurrences(of: "--qa-transfer-speed=", with: "")) {
            activeList.qaSetTransferSpeed(index)
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-new-file=") }) {
            let name = raw.replacingOccurrences(of: "--qa-new-file=", with: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.activeList.qaCreateEmptyFile(named: name) }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-duplicate") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.activeList.qaDuplicateFirst() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-compress") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.activeList.qaCompressFirst() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-decompress") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.activeList.qaDecompressFirst() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-info") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.activeList.qaShowInfoFirst() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-quicklook") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.activeList.qaQuickLookFirst() }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-copy-paste") {
            initialList.whenLoaded { [weak initialList] in initialList?.qaCopyPasteFirst() }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-pause-after=") }),
           let delay = Double(raw.replacingOccurrences(of: "--qa-pause-after=", with: "")) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.activeList.qaToggleTransferPause()
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--play=") }),
           let index = Int(raw.replacingOccurrences(of: "--play=", with: "")) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.activeList.openRow(index)
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--panes=") }),
           let count = Int(raw.replacingOccurrences(of: "--panes=", with: "")) {
            setPaneCount(count, persist: false)
        } else {
            // 没给自检参数时，按偏好设置里的启动布局来（默认 1 栏，可设 2 / 4 栏或沿用上次）。
            let startup = PanePreferences.startupCount
            if startup != paneCount { setPaneCount(startup, persist: false) }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-scroll-bench=") }),
           let seconds = Double(raw.replacingOccurrences(of: "--qa-scroll-bench=", with: "")) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.qaScrollBench(seconds: seconds)
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-nav-bench=") }),
           let seconds = Double(raw.replacingOccurrences(of: "--qa-nav-bench=", with: "")) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.qaNavBench(seconds: seconds)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-hover-leak") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                let list = self.activeList
                list.qaHoverAll(true)
                let before = list.qaHoverDebug()
                let back = list.currentURL
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    list.show(directory: URL(fileURLWithPath: "/tmp/FileGent-README-Demo", isDirectory: true))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        list.show(directory: back)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            NSLog("[FGQA] hover-leak before=%@ after=%@", before, list.qaHoverDebug())
                        }
                    }
                }
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-pane-active=") }),
           let index = Int(raw.replacingOccurrences(of: "--qa-pane-active=", with: "")) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.panes.indices.contains(index) else { return }
                self.activatePane(self.panes[index])
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-cross-pane=") }) {
            let mode = raw.replacingOccurrences(of: "--qa-cross-pane=", with: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.panes.count >= 2,
                      let source = self.panes[0].selectedURLs.first else { return }
                self.panes[1].qaAcceptDrop([source], operation: mode == "move" ? .move : .copy)
            }
        }
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--qa-pane-open=") }) {
            let value = raw.replacingOccurrences(of: "--qa-pane-open=", with: "")
            let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, let index = Int(parts[0]) {
                let path = String(parts[1])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self, self.panes.indices.contains(index) else { return }
                    let pane = self.panes[index]
                    self.activatePane(pane)
                    self.navigate(to: URL(fileURLWithPath: path, isDirectory: true), push: true, on: pane)
                }
            }
        }
    }

    // MARK: - 流畅度自检（隐藏参数）

    /// 模拟触控板连续滚动，统计主线程相邻两帧的最大间隔（卡顿代理指标）。
    private func qaScrollBench(seconds: Double) {
        let list = activeList
        var last = ProcessInfo.processInfo.systemUptime
        var frames = 0
        var maxGap = 0.0
        let end = last + seconds
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { timer in
            let now = ProcessInfo.processInfo.systemUptime
            let gap = now - last
            last = now
            if frames > 2 { maxGap = max(maxGap, gap) }
            frames += 1
            list.qaScrollBy(26)
            if now >= end {
                timer.invalidate()
                NSLog("[FGQA] scroll frames=%d maxGap=%.2fms avg=%.2fms", frames, maxGap * 1000, (seconds / Double(max(frames, 1))) * 1000)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 连续切目录，统计 show() 调用本身占主线程多久（现在应该只剩记账 + 拍快照的零头）。
    private func qaNavBench(seconds: Double) {
        let list = activeList
        let dirs = ["/tmp/FileGent-README-Demo", "/tmp/fgbench/many", "/Applications", "/usr/bin"]
        var index = 0
        var maxSync = 0.0
        let timer = Timer(timeInterval: 0.25, repeats: true) { timer in
            let t0 = ProcessInfo.processInfo.systemUptime
            list.show(directory: URL(fileURLWithPath: dirs[index % dirs.count], isDirectory: true))
            let cost = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            maxSync = max(maxSync, cost)
            index += 1
            if Double(index) * 0.25 >= seconds {
                timer.invalidate()
                NSLog("[FGQA] nav switches=%d maxSyncShow=%.2fms", index, maxSync)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - Pane navigation

    private func history(for list: FileListViewController) -> PaneHistory {
        let key = ObjectIdentifier(list)
        if let existing = paneHistories[key] { return existing }
        let created = PaneHistory()
        paneHistories[key] = created
        return created
    }

    private func activatePane(_ list: FileListViewController) {
        guard let index = panes.firstIndex(where: { $0 === list }) else { return }
        // 已经是活动窗格：什么都不用做。以前每次点在当前窗格里都会重跑一遍
        // 激活动画 + 侧栏同步 + 预览重建，点一下卡一下多半出在这。
        guard activePaneIndex != index else { return }
        activePaneIndex = index
        browserHost.setActiveIndex(index)
        preview.show(selection: list.selectedFileItems,
                     siblings: list.visibleItems,
                     directory: list.currentURL)
        sidebar.reflect(currentURL: list.currentURL)
        updateNavigation(for: list)
        view.window?.representedURL = list.currentURL
    }

    private func navigate(to url: URL, push: Bool, on list: FileListViewController? = nil,
                          direction: FGNavDirection? = nil) {
        let pane = list ?? activeList
        let target = url.standardizedFileURL
        let state = history(for: pane)
        if push {
            if state.index < state.entries.count - 1 {
                state.entries.removeSubrange((state.index + 1)...)
            }
            state.entries.append(target)
            state.index = state.entries.count - 1
        }
        pane.show(directory: target, direction: direction ?? (push ? .forward : .fade))
        RecentItemsStore.shared.record(target)
        updateNavigation(for: pane)
        if pane === activeList {
            sidebar.reflect(currentURL: target)
            view.window?.representedURL = target
            // 新目录的预览不用在这里抢跑：目录在后台读完、结果贴上来的那一刻，
            // reloadItems 会带着新目录和空选区通知一次 preview.show。
        }
    }

    private func updateNavigation(for list: FileListViewController) {
        let state = history(for: list)
        list.setNavigation(canGoBack: state.index > 0,
                           canGoForward: state.index < state.entries.count - 1)
    }

    private func goBack(on list: FileListViewController) {
        activatePane(list)
        let state = history(for: list)
        guard state.index > 0 else { return }
        state.index -= 1
        navigate(to: state.entries[state.index], push: false, on: list, direction: .backward)
    }

    private func goForward(on list: FileListViewController) {
        activatePane(list)
        let state = history(for: list)
        guard state.index < state.entries.count - 1 else { return }
        state.index += 1
        navigate(to: state.entries[state.index], push: false, on: list, direction: .forward)
    }

    private func openPlayer(selected: FileItem, siblings: [FileItem]) {
        let videos = siblings.filter(\.isVideo)
        guard !videos.isEmpty else { return }
        let index = videos.firstIndex(of: selected) ?? 0

        if let existing = playerWindow {
            existing.close()
            playerWindow = nil
        }

        let controller = PlayerWindowController(items: videos, startIndex: index)
        controller.onClose = { [weak self] in self?.playerWindow = nil }
        playerWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        controller.window?.center()
        fgPresentWindow(controller.window)
        controller.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)

        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--player-shot=") }) {
            let path = raw.replacingOccurrences(of: "--player-shot=", with: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                controller.captureWindow(to: path)
            }
        }
    }

    private func setPaneCount(_ count: Int, persist: Bool = true) {
        let clamped = max(1, min(count, 4))
        if persist { PanePreferences.lastCount = clamped }
        guard clamped != paneCount || panes.count != clamped else { return }
        let currentURL = activeList.currentURL

        if clamped < panes.count {
            for pane in panes.dropFirst(clamped) {
                paneHistories.removeValue(forKey: ObjectIdentifier(pane))
                pane.view.removeFromSuperview()
            }
            panes = Array(panes.prefix(clamped))
        } else {
            while panes.count < clamped {
                let pane = FileListViewController()
                pane.delegate = self
                pane.loadViewIfNeeded()
                pane.setShowHidden(showHiddenFiles)
                pane.setViewMode(.list)
                pane.show(directory: currentURL)
                pane.setActivePane(false)
                panes.append(pane)
            }
        }

        paneCount = clamped
        activePaneIndex = min(activePaneIndex, clamped - 1)
        browserHost.setPanes(panes)
        browserHost.setActiveIndex(activePaneIndex)
        assignTabPersistenceKeys()
        activatePane(activeList)
        activeList.focusList()
    }

    func setTabPersistencePrefix(_ prefix: String) {
        tabPersistencePrefix = prefix
        if isViewLoaded { assignTabPersistenceKeys() }
    }

    private func assignTabPersistenceKeys() {
        for (index, pane) in panes.enumerated() {
            pane.tabPersistenceKey = "\(tabPersistencePrefix).pane.\(index)"
        }
    }

    // MARK: - Menu actions

    @objc func menuNewTab(_ sender: Any?) {
        activeList.addTab()
    }

    @objc func menuCloseTab(_ sender: Any?) {
        activeList.closeActiveTab()
    }

    @objc func menuNewFolder(_ sender: Any?) { activeList.createFolder() }
    @objc func menuNewFile(_ sender: Any?) { activeList.createEmptyFile() }
    @objc func menuDuplicate(_ sender: Any?) { activeList.duplicateSelection() }
    @objc func menuMoveItemsTo(_ sender: Any?) { activeList.moveSelectionTo() }
    @objc func menuCompress(_ sender: Any?) { activeList.compressSelection() }
    @objc func menuDecompress(_ sender: Any?) { activeList.decompressSelection() }
    @objc func menuGetInfo(_ sender: Any?) { activeList.showInfo() }
    @objc func menuQuickLook(_ sender: Any?) { activeList.quickLookSelection() }
    @objc func menuBatchRename(_ sender: Any?) { activeList.batchRenameSelection() }
    @objc func menuConnectServer(_ sender: Any?) { openRemoteConnection() }
    @objc func menuToggleMarquee(_ sender: Any?) {
        activeList.toggleMarqueeMode()
    }

    @objc func menuViewList(_ sender: Any?) { activeList.setViewMode(.list) }
    @objc func menuViewIcons(_ sender: Any?) { activeList.setViewMode(.icons) }
    @objc func menuViewColumns(_ sender: Any?) { activeList.setViewMode(.columns) }
    @objc func menuReload(_ sender: Any?) { activeList.show(directory: activeList.currentURL) }

    @objc func menuPanesOne(_ sender: Any?) { setPaneCount(1) }
    @objc func menuPanesTwo(_ sender: Any?) { setPaneCount(2) }
    @objc func menuPanesThree(_ sender: Any?) { setPaneCount(3) }
    @objc func menuPanesFour(_ sender: Any?) { setPaneCount(4) }

    /// 偏好设置窗口改布局时直接调这里，立即生效。
    func applyPaneCount(_ count: Int) { setPaneCount(count) }

    func resetPaneLayout() {
        view.layoutSubtreeIfNeeded()
        let width = splitView.bounds.width
        splitView.setPosition(214, ofDividerAt: 0)
        splitView.setPosition(max(214 + 380, width - 330), ofDividerAt: 1)
        browserHost.resetPaneSizes()
    }

    // MARK: - 外观切换时保留现场

    var paneSession: (count: Int, urls: [URL], active: Int) {
        (paneCount, panes.map { $0.currentURL }, activePaneIndex)
    }

    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }
    var isInspectorVisible: Bool { !inspectorItem.isCollapsed }

    func applyChromeState(sidebarVisible: Bool, inspectorVisible: Bool) {
        sidebarItem.isCollapsed = !sidebarVisible
        inspectorItem.isCollapsed = !inspectorVisible
    }

    func restorePaneSession(count: Int, urls: [URL], active: Int) {
        setPaneCount(count, persist: false)
        for (index, url) in urls.enumerated() where panes.indices.contains(index) {
            navigate(to: url, push: false, on: panes[index])
        }
        guard !panes.isEmpty else { return }
        activePaneIndex = min(max(active, 0), panes.count - 1)
        browserHost.setActiveIndex(activePaneIndex)
        activatePane(panes[activePaneIndex])
    }

    @objc func menuOpenSelection(_ sender: Any?) {
        activeList.openSelected()
    }

    @objc func menuRevealSelection(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func menuTrashSelection(_ sender: Any?) { activeList.trashSelection() }

    @objc func menuRestoreFromTrash(_ sender: Any?) { activeList.restoreSelectionFromTrash() }

    @objc func menuEmptyTrash(_ sender: Any?) { activeList.emptyTrash() }

    @objc func menuLockSelection(_ sender: Any?) { activeList.lockSelection() }

    @objc func menuUnlockSelection(_ sender: Any?) { activeList.unlockSelection() }

    @objc func menuToggleLockSelection(_ sender: Any?) { activeList.toggleLockSelection() }

    @objc func menuToggleStar(_ sender: Any?) { activeList.toggleStarSelection() }

    @objc func menuTogglePin(_ sender: Any?) { activeList.togglePinSelection() }

    @objc func menuGoToPath(_ sender: Any?) { activeList.activatePathInput() }

    @objc func menuOpenInNewWindow(_ sender: Any?) { activeList.openSelectionInNewWindow() }

    @objc func menuGoParent(_ sender: Any?) {
        activatePane(activeList)
        activeList.goParent()
    }

    @objc func menuGoBack(_ sender: Any?) {
        goBack(on: activeList)
    }

    @objc func menuGoForward(_ sender: Any?) {
        goForward(on: activeList)
    }

    @objc func menuToggleSidebar(_ sender: Any?) {
        let collapsed = !sidebarItem.isCollapsed
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            self.sidebarItem.animator().isCollapsed = collapsed
        }
    }

    @objc func menuToggleInspector(_ sender: Any?) {
        let collapsed = !inspectorItem.isCollapsed
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            self.inspectorItem.animator().isCollapsed = collapsed
        }
    }

    @objc func menuToggleHiddenFiles(_ sender: Any?) {
        showHiddenFiles.toggle()
        browserHost.setShowHidden(showHiddenFiles)
    }

    private var selectedURLs: [URL] {
        activeList.selectedURLs
    }

    func openRemoteWindow(profile: RemoteProfile, password: String) {
        remoteWindow?.close()
        let controller = RemoteBrowserWindowController(profile: profile, password: password)
        remoteWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        controller.window?.center()
        fgPresentWindow(controller.window)
        controller.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func captureRemoteWindow(to path: String) {
        remoteWindow?.captureContent(to: path)
    }

    private func openRemoteConnection(preset: String? = nil) {
        guard let host = view.window else { return }
        let sheet = RemoteConnectViewController(preset: preset)
        sheet.onCancel = { [weak self, weak sheet] in
            guard let self, let sheet else { return }
            self.dismiss(sheet)
        }
        sheet.onConnect = { [weak self, weak sheet] profile, password in
            guard let self, let sheet else { return }
            self.dismiss(sheet)
            self.openRemoteWindow(profile: profile, password: password)
        }
        presentAsSheet(sheet)
        DispatchQueue.main.async {
            host.makeKey()
        }
    }

    private func connectToServer() {
        let alert = NSAlert()
        alert.messageText = "连接服务器"
        alert.informativeText = "输入服务器地址，由 macOS 挂载后出现在侧栏。\n支持 smb://、afp://、webdav://、ftp://\n例如 smb://nas.local/share"
        alert.addButton(withTitle: "连接")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "smb://server/share"
        field.font = FGTheme.font(12)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !raw.contains("://") {
            raw = "smb://" + raw
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["smb", "afp", "webdav", "webdavs", "ftp", "nfs"].contains(scheme) else {
            let error = NSAlert()
            error.messageText = "地址格式不支持"
            error.informativeText = "请使用 smb://、afp://、webdav:// 或 ftp:// 开头的地址。"
            error.runModal()
            return
        }

        let targetPane = activeList
        let before = Set(mountedVolumePaths())
        NSWorkspace.shared.open(url)
        let deadline = Date().addingTimeInterval(12)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.pollNewVolume(before: before, deadline: deadline, url: url, pane: targetPane)
        }
    }

    private func pollNewVolume(before: Set<String>, deadline: Date, url: URL, pane: FileListViewController) {
        let now = Set(mountedVolumePaths())
        if let newPath = now.subtracting(before).sorted().first {
            navigate(to: URL(fileURLWithPath: newPath, isDirectory: true), push: true, on: pane)
            return
        }
        guard Date() < deadline else {
            let alert = NSAlert()
            alert.messageText = "已交给系统挂载"
            alert.informativeText = "如果已完成登录，服务器会出现在侧栏「位置」中；也可以在 Finder 的「前往 → 连接服务器」里检查。"
            alert.runModal()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.pollNewVolume(before: before, deadline: deadline, url: url, pane: pane)
        }
    }

    private func mountedVolumePaths() -> [String] {
        let keys: [URLResourceKey] = [.volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.map { $0.standardizedFileURL.path }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(menuDuplicate(_:)), #selector(menuMoveItemsTo(_:)), #selector(menuCompress(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuDecompress(_:)):
            return activeList.selectedFileItems.count == 1 &&
                activeList.selectedFileItems[0].url.pathExtension.lowercased() == "zip"
        case #selector(menuGetInfo(_:)):
            return true
        case #selector(menuQuickLook(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuBatchRename(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuViewList(_:)):
            menuItem.state = activeList.currentViewMode == .list ? .on : .off
            return true
        case #selector(menuViewIcons(_:)):
            menuItem.state = activeList.currentViewMode == .icons ? .on : .off
            return true
        case #selector(menuViewColumns(_:)):
            menuItem.state = activeList.currentViewMode == .columns ? .on : .off
            return true
        case #selector(menuPanesOne(_:)):
            menuItem.state = paneCount == 1 ? .on : .off
            return true
        case #selector(menuPanesTwo(_:)):
            menuItem.state = paneCount == 2 ? .on : .off
            return true
        case #selector(menuPanesThree(_:)):
            menuItem.state = paneCount == 3 ? .on : .off
            return true
        case #selector(menuPanesFour(_:)):
            menuItem.state = paneCount == 4 ? .on : .off
            return true
        case #selector(menuGoBack(_:)):
            return history(for: activeList).index > 0
        case #selector(menuGoForward(_:)):
            let state = history(for: activeList)
            return state.index < state.entries.count - 1
        case #selector(menuTrashSelection(_:)), #selector(menuRevealSelection(_:)), #selector(menuOpenSelection(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuOpenInNewWindow(_:)):
            return activeList.selectedFileItems.count == 1 &&
                activeList.selectedFileItems[0].isBrowsableDirectory
        case #selector(menuLockSelection(_:)):
            let state = activeList.selectionLockState
            return state.hasUnlocked
        case #selector(menuUnlockSelection(_:)):
            return activeList.selectionLockState.hasLocked
        case #selector(menuToggleLockSelection(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuToggleStar(_:)), #selector(menuTogglePin(_:)):
            return !selectedURLs.isEmpty
        case #selector(menuEmptyTrash(_:)):
            return activeList.isTrashDirectory
        case #selector(menuRestoreFromTrash(_:)):
            return activeList.isTrashDirectory && !selectedURLs.isEmpty
        case #selector(menuToggleHiddenFiles(_:)):
            menuItem.state = showHiddenFiles ? .on : .off
            return true
        case #selector(menuToggleSidebar(_:)):
            menuItem.title = sidebarItem.isCollapsed ? "显示侧边栏" : "隐藏侧边栏"
            return true
        case #selector(menuToggleInspector(_:)):
            menuItem.title = inspectorItem.isCollapsed ? "显示预览检查器" : "隐藏预览检查器"
            return true
        default:
            return true
        }
    }
}

extension MainSplitViewController: SidebarDelegate {
    func sidebar(_ sidebar: SidebarViewController, didPick url: URL) {
        if url.scheme == "filegent-add-favorite" || url.scheme == "filegent-favorite" {
            sidebar.addFavoriteFolder()
            return
        }
        if url.scheme == "filegent-connect" {
            let host = url.host?.lowercased()
            openRemoteConnection(preset: host == "115" || host == "baidu" || host == "quark" ? host : nil)
            return
        }
        let target = url.standardizedFileURL
        let isDirectory = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        sidebar.withSuppressedSelectionReflect {
            if isDirectory {
                guard target != activeList.currentURL.standardizedFileURL else { return }
                navigate(to: target, push: true)
                return
            }
            let parent = target.deletingLastPathComponent().standardizedFileURL
            if parent != activeList.currentURL.standardizedFileURL {
                navigate(to: parent, push: true)
            }
            DispatchQueue.main.async { [weak self] in self?.activeList.selectURL(target) }
        }
    }
}

extension MainSplitViewController: FileListDelegate {
    func fileList(_ list: FileListViewController, didActivate item: FileItem) {
        activatePane(list)
        RecentItemsStore.shared.record(item.url)
        if item.isBrowsableDirectory {
            navigate(to: item.url, push: true, on: list)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    func fileList(_ list: FileListViewController, didSelect items: [FileItem],
                  siblings: [FileItem], directory: URL) {
        activatePane(list)
        preview.show(selection: items, siblings: siblings, directory: directory)
    }

    func fileList(_ list: FileListViewController, didRequestPlay item: FileItem,
                  siblings: [FileItem], directory: URL) {
        activatePane(list)
        openPlayer(selected: item, siblings: siblings)
    }

    func fileListDidRequestBack(_ list: FileListViewController) {
        goBack(on: list)
    }

    func fileListDidRequestForward(_ list: FileListViewController) {
        goForward(on: list)
    }
}
