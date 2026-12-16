import AppKit

final class MainWindowController: NSWindowController {
    private let split: MainSplitViewController
    private var homeFrame: NSRect = .zero

    init(initialURL: URL?, isPrimary: Bool = false) {
        split = MainSplitViewController(initialURL: initialURL)
        split.setTabPersistencePrefix(isPrimary ? "main" : "extra-\(UUID().uuidString)")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        // 磨砂模式要透出桌面的 behindWindow 模糊，窗口本身不能再铺不透明底。
        window.isOpaque = !FGTheme.isFrosted
        super.init(window: window)
        window.title = "FileGent"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = FGTheme.windowAppearance
        // 薄纱模式保留半透明内容，但给窗口一层近白底，避免原生标题栏透出桌面变成一条黑带。
        window.backgroundColor = FGTheme.isFrosted
            ? NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 0.98)
            : FGTheme.bg
        window.minSize = NSSize(width: 720, height: 460)
        window.contentViewController = split
        window.center()
        if isPrimary {
            window.setFrameAutosaveName("FileGentMainWindow")
            Self.clampToVisibleScreen(window)
        }
    }

    /// 多显示器拔插后，autosave 可能把主窗口留在屏幕外；启动时拉回主屏中央。
    private static func clampToVisibleScreen(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        // 只认主屏：副屏可能是虚拟屏 / 已拔掉的扩展屏，窗口落在那里用户看不到。
        let area = screen.visibleFrame
        guard !window.frame.intersects(area) else { return }
        var frame = window.frame
        frame.origin.x = area.midX - frame.width / 2
        frame.origin.y = area.midY - frame.height / 2
        window.setFrame(frame, display: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if let window { Self.clampToVisibleScreen(window) }
        if homeFrame == .zero, let window { homeFrame = window.frame }
    }

    func setHomeFrame(_ frame: NSRect) { homeFrame = frame }

    func restoreHomeFrame() {
        guard let window else { return }
        if homeFrame == .zero { homeFrame = window.frame }
        window.setFrame(homeFrame, display: true, animate: true)
        split.resetPaneLayout()
    }

    func applyPaneCount(_ count: Int) { split.applyPaneCount(count) }

    var paneSession: (count: Int, urls: [URL], active: Int) { split.paneSession }
    var isSidebarVisible: Bool { split.isSidebarVisible }
    var isInspectorVisible: Bool { split.isInspectorVisible }
    func applyChromeState(sidebarVisible: Bool, inspectorVisible: Bool) {
        split.applyChromeState(sidebarVisible: sidebarVisible, inspectorVisible: inspectorVisible)
    }

    func restorePaneSession(count: Int, urls: [URL], active: Int) {
        split.restorePaneSession(count: count, urls: urls, active: active)
    }

    func openRemote(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host,
              let kind: RemoteProtocolKind = scheme == "sftp" ? .sftp : (scheme == "webdav" || scheme == "https" || scheme == "http" ? .webdav : nil) else { return }
        let user = url.user ?? ""
        let password = url.password ?? ""
        let port = url.port ?? (kind == .sftp ? 22 : 0)
        let root = url.path.isEmpty ? "/" : url.path
        let profile = RemoteProfile(name: host, kind: kind,
                                    host: kind == .webdav ? "\(scheme)://\(host)" : host,
                                    port: port, username: user, rootPath: root)
        split.openRemoteWindow(profile: profile, password: password)
    }

    func captureRemote(to path: String) { split.captureRemoteWindow(to: path) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var settingsWindow: SettingsWindowController?
    private var applicationsWindow: ApplicationsWindowController?
    /// 独立浏览窗口（拖出文件夹或右键「在新窗口中打开」产生）。
    private var extraWindows: [MainWindowController] = []
    private var playerWindow: PlayerWindowController?
    private var archiveWindow: ArchiveBrowserWindowController?
    private var switchingAppearance = false

    @objc func menuNewTab(_ sender: Any?) {
        (NSApp.keyWindow?.contentViewController as? MainSplitViewController)?.menuNewTab(sender)
    }

    @objc func menuCloseTab(_ sender: Any?) {
        (NSApp.keyWindow?.contentViewController as? MainSplitViewController)?.menuCloseTab(sender)
    }

    @objc func menuToggleMarquee(_ sender: Any?) {
        (NSApp.keyWindow?.contentViewController as? MainSplitViewController)?.menuToggleMarquee(sender)
    }

    @objc func openInNewWindow(_ notification: Notification) {
        guard let url = notification.object as? URL else { return }
        // 新窗口沿用当前窗口的“排布”：窗格数量、各窗格目录、侧栏/检查器显隐、窗口尺寸，
        // 再向右下错开，形成可同时看两边的层叠窗口。
        let source = mainWindowController
        let sourceSession = source?.paneSession
        let sourceFrame = source?.window?.frame

        let controller = MainWindowController(initialURL: url)
        extraWindows.append(controller)
        controller.window?.alphaValue = 0
        controller.showWindow(nil)

        if let session = sourceSession {
            var urls = session.urls
            if urls.indices.contains(session.active) {
                urls[session.active] = url
            }
            controller.restorePaneSession(count: session.count, urls: urls, active: session.active)
            controller.applyChromeState(sidebarVisible: source?.isSidebarVisible ?? true,
                                        inspectorVisible: source?.isInspectorVisible ?? true)
        }

        if let sourceFrame {
            let cascade = Self.cascadedFrame(from: sourceFrame)
            controller.window?.setFrame(cascade, display: true)
            controller.setHomeFrame(cascade)
        }
        fgPresentWindow(controller.window)
    }

    private static func cascadedFrame(from source: NSRect) -> NSRect {
        let offset: CGFloat = 28
        var frame = source
        frame.origin.x += offset
        frame.origin.y -= offset
        if let screen = NSScreen.main?.visibleFrame {
            let margin: CGFloat = 8
            let maxX = screen.maxX - frame.width - margin
            let minY = screen.minY + margin
            frame.origin.x = min(max(frame.origin.x, screen.minX + margin), maxX)
            frame.origin.y = min(max(frame.origin.y, minY), screen.maxY - frame.height - margin)
        }
        return frame
    }

    @objc func extraWindowClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        extraWindows.removeAll { $0.window === window }
    }

    @objc func restoreAllWindowSizes(_ sender: Any?) {
        mainWindowController?.restoreHomeFrame()
        extraWindows.forEach { $0.restoreHomeFrame() }
    }

    @objc func showApplications(_ sender: Any?) {
        if applicationsWindow == nil { applicationsWindow = ApplicationsWindowController() }
        if let window = applicationsWindow?.window, !window.isVisible { window.alphaValue = 0 }
        applicationsWindow?.showWindow(nil)
        fgPresentWindow(applicationsWindow?.window)
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let controller = SettingsWindowController()
            controller.onApplyPaneCount = { [weak self] count in
                self?.mainWindowController?.applyPaneCount(count)
            }
            controller.onApplyAppearance = { [weak self] mode in
                self?.applyAppearanceMode(mode)
            }
            settingsWindow = controller
        }
        if let window = settingsWindow?.window, !window.isVisible { window.alphaValue = 0 }
        settingsWindow?.showWindow(nil)
        fgPresentWindow(settingsWindow?.window)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FGTheme.applyMode(FGTheme.mode)
        buildMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(openInNewWindow(_:)),
                                               name: .fgOpenInNewWindow, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(extraWindowClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)

        let arguments = CommandLine.arguments
        var initialURL: URL?
        if let index = arguments.firstIndex(of: "--open"), arguments.count > index + 1 {
            let path = (arguments[index + 1] as NSString).expandingTildeInPath
            initialURL = URL(fileURLWithPath: path, isDirectory: true)
        }

        let controller = MainWindowController(initialURL: initialURL, isPrimary: true)
        mainWindowController = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
        NSApp.activate(ignoringOtherApps: true)

        if let archivePath = arguments.first(where: { $0.hasPrefix("--archive=") })?
            .replacingOccurrences(of: "--archive=", with: "") {
            let controller = ArchiveBrowserWindowController(url: URL(fileURLWithPath: archivePath))
            archiveWindow = controller
            controller.window?.alphaValue = 0
            controller.showWindow(nil)
            fgPresentWindow(controller.window)
        }

        if arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showSettings(nil)
            }
        }

        if let playPath = arguments.first(where: { $0.hasPrefix("--play=") })?
            .replacingOccurrences(of: "--play=", with: "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                let url = URL(fileURLWithPath: playPath)
                let controller = PlayerWindowController(items: [FileItem(url: url)], startIndex: 0)
                self?.playerWindow = controller
                controller.window?.alphaValue = 0
                controller.showWindow(nil)
                fgPresentWindow(controller.window)
            }
        }
        if arguments.contains("--apps") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showApplications(nil)
            }
        }
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                self.captureSnapshot(to: path)
            }
        }
        let remoteValue = arguments.first(where: { $0.hasPrefix("--remote=") })?
            .replacingOccurrences(of: "--remote=", with: "")
            ?? (arguments.firstIndex(of: "--remote").flatMap { index in
                arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
            })
        if let remoteValue, let url = URL(string: remoteValue) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                controller.openRemote(url)
            }
        }
        let remoteSnapshot = arguments.first(where: { $0.hasPrefix("--remote-snapshot=") })?
            .replacingOccurrences(of: "--remote-snapshot=", with: "")
            ?? (arguments.firstIndex(of: "--remote-snapshot").flatMap { index in
                arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
            })
        if let remoteSnapshot {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                controller.captureRemote(to: remoteSnapshot)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !switchingAppearance
    }

    /// 深色 / 纯黑 / 浅色切换：保留主窗口的窗格数量、当前目录和活动窗格，重建一套界面。
    func applyAppearanceMode(_ mode: FGAppearanceMode) {
        guard mode != FGTheme.mode else { return }
        let mainSession = mainWindowController?.paneSession
        let mainFrame = mainWindowController?.window?.frame
        let extraSessions = extraWindows.compactMap { controller -> (Int, [URL], Int, NSRect)? in
            guard let frame = controller.window?.frame else { return nil }
            let session = controller.paneSession
            return (session.count, session.urls, session.active, frame)
        }

        switchingAppearance = true
        FGTheme.applyMode(mode)
        settingsWindow?.rebuildForAppearance()

        extraWindows.forEach { $0.window?.close() }
        extraWindows.removeAll()

        let oldWindow = mainWindowController?.window
        mainWindowController?.window?.close()
        mainWindowController = nil
        oldWindow?.contentViewController = nil

        let controller = MainWindowController(initialURL: mainSession?.urls.first, isPrimary: true)
        mainWindowController = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
        if let mainFrame { controller.setHomeFrame(mainFrame) }
        if let session = mainSession {
            controller.restorePaneSession(count: session.count, urls: session.urls, active: session.active)
        }

        for session in extraSessions {
            let extra = MainWindowController(initialURL: session.1.first)
            extraWindows.append(extra)
            extra.window?.alphaValue = 0
            extra.showWindow(nil)
            extra.restorePaneSession(count: session.0, urls: session.1, active: session.2)
            if session.3 != .zero {
                extra.window?.setFrame(session.3, display: true)
                extra.setHomeFrame(session.3)
            }
            fgPresentWindow(extra.window)
        }

        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.switchingAppearance = false
        }
    }

    @objc private func menuCycleAppearance(_ sender: Any?) {
        switch FGTheme.mode {
        case .black: applyAppearanceMode(.dark)
        case .dark: applyAppearanceMode(.frosted)
        case .frosted: applyAppearanceMode(.light)
        case .light: applyAppearanceMode(.black)
        }
    }

    @objc private func menuDarkAppearance(_ sender: Any?) { applyAppearanceMode(.dark) }
    @objc private func menuBlackAppearance(_ sender: Any?) { applyAppearanceMode(.black) }
    @objc private func menuFrostedAppearance(_ sender: Any?) { applyAppearanceMode(.frosted) }
    @objc private func menuLightAppearance(_ sender: Any?) { applyAppearanceMode(.light) }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func captureSnapshot(to path: String) {
        defer { NSApp.terminate(nil) }
        let target = playerWindow?.window?.isVisible == true
            ? playerWindow?.window
            : (extraWindows.last?.window?.isVisible == true
            ? extraWindows.last?.window
            : (applicationsWindow?.window?.isVisible == true
                ? applicationsWindow?.window
                : (settingsWindow?.window?.isVisible == true ? settingsWindow?.window : mainWindowController?.window)))
        guard let window = target, let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(item("关于 FileGent", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(item("偏好设置…", #selector(showSettings(_:)), ",", [.command], target: self))
        appMenu.addItem(.separator())
        appMenu.addItem(item("隐藏 FileGent", #selector(NSApplication.hide(_:)), "h"))
        let hideOthers = item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(item("显示全部", #selector(NSApplication.unhideAllApplications(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(item("退出 FileGent", #selector(NSApplication.terminate(_:)), "q"))
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(item("新建文件夹", #selector(MainSplitViewController.menuNewFolder(_:)), "N", [.command, .shift]))
        fileMenu.addItem(item("新建空文件", #selector(MainSplitViewController.menuNewFile(_:)), "n", [.command, .option]))
        fileMenu.addItem(item("新建标签页", #selector(menuNewTab(_:)), "t", target: self))
        fileMenu.addItem(item("关闭标签页", #selector(menuCloseTab(_:)), "w", [.command, .shift], target: self))
        fileMenu.addItem(item("打开", #selector(MainSplitViewController.menuOpenSelection(_:)), "o"))
        fileMenu.addItem(item("在新窗口中打开", #selector(MainSplitViewController.menuOpenInNewWindow(_:)), "o", [.command, .option]))
        fileMenu.addItem(item("创建副本", #selector(MainSplitViewController.menuDuplicate(_:)), "D"))
        fileMenu.addItem(item("显示简介", #selector(MainSplitViewController.menuGetInfo(_:)), "I"))
        fileMenu.addItem(item("应用程序列表…", #selector(showApplications(_:)), "a", [.command, .shift], target: self))
        fileMenu.addItem(item("快速预览", #selector(MainSplitViewController.menuQuickLook(_:))))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("压缩为 ZIP", #selector(MainSplitViewController.menuCompress(_:))))
        fileMenu.addItem(item("解压 ZIP", #selector(MainSplitViewController.menuDecompress(_:))))
        fileMenu.addItem(item("移动到…", #selector(MainSplitViewController.menuMoveItemsTo(_:))))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("前往路径…", #selector(MainSplitViewController.menuGoToPath(_:)), "l"))
        fileMenu.addItem(item("上级文件夹", #selector(MainSplitViewController.menuGoParent(_:)), "\u{F700}"))
        fileMenu.addItem(item("后退", #selector(MainSplitViewController.menuGoBack(_:)), "["))
        fileMenu.addItem(item("前进", #selector(MainSplitViewController.menuGoForward(_:)), "]"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("批量 / 规则改名", #selector(MainSplitViewController.menuBatchRename(_:)), "R", [.command, .option]))
        fileMenu.addItem(item("加星标 / 取消星标", #selector(MainSplitViewController.menuToggleStar(_:)), "t", [.command, .shift]))
        fileMenu.addItem(item("置顶 / 取消置顶", #selector(MainSplitViewController.menuTogglePin(_:)), "t", [.command, .option]))
        fileMenu.addItem(item("连接服务器", #selector(MainSplitViewController.menuConnectServer(_:)), "K"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("在 Finder 中显示", #selector(MainSplitViewController.menuRevealSelection(_:)), "R", [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("锁定（防误删）", #selector(MainSplitViewController.menuLockSelection(_:)), "l", [.command, .shift]))
        fileMenu.addItem(item("解除锁定", #selector(MainSplitViewController.menuUnlockSelection(_:)), "l", [.command, .option]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("移到废纸篓", #selector(MainSplitViewController.menuTrashSelection(_:)), "\u{8}"))
        fileMenu.addItem(item("还原所选项目", #selector(MainSplitViewController.menuRestoreFromTrash(_:))))
        fileMenu.addItem(item("清空废纸篓…", #selector(MainSplitViewController.menuEmptyTrash(_:))))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("刷新", #selector(MainSplitViewController.menuReload(_:)), "r"))
        fileMenu.addItem(item("关闭窗口", #selector(NSWindow.performClose(_:)), "w"))
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(item("撤销", Selector(("undo:"))))
        editMenu.addItem(item("重做", Selector(("redo:"))))
        editMenu.addItem(.separator())
        editMenu.addItem(item("剪切", #selector(NSText.cut(_:)), "x"))
        editMenu.addItem(item("拷贝", #selector(NSText.copy(_:)), "c"))
        editMenu.addItem(item("粘贴", #selector(NSText.paste(_:)), "v"))
        editMenu.addItem(item("全选", #selector(NSText.selectAll(_:)), "a"))
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "显示")
        let sidebar = item("隐藏侧边栏", #selector(MainSplitViewController.menuToggleSidebar(_:)), "s", [.command, .option])
        viewMenu.addItem(sidebar)
        let inspector = item("隐藏预览检查器", #selector(MainSplitViewController.menuToggleInspector(_:)), "i", [.command, .option])
        viewMenu.addItem(inspector)
        viewMenu.addItem(item("显示隐藏文件", #selector(MainSplitViewController.menuToggleHiddenFiles(_:)), ".", [.command, .shift]))
        viewMenu.addItem(item("切换外观（纯黑 → 炫彩 → 薄纱 → 浅色）", #selector(menuCycleAppearance(_:)), "a", [.command, .option], target: self))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("列表视图", #selector(MainSplitViewController.menuViewList(_:)), "1"))
        viewMenu.addItem(item("图标视图", #selector(MainSplitViewController.menuViewIcons(_:)), "2"))
        viewMenu.addItem(item("分栏视图", #selector(MainSplitViewController.menuViewColumns(_:)), "3"))
        viewMenu.addItem(item("框选模式（按住 Ctrl 拖拽多选）", #selector(menuToggleMarquee(_:)), "", [], target: self))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("单栏浏览", #selector(MainSplitViewController.menuPanesOne(_:)), "1", [.control]))
        viewMenu.addItem(item("双栏浏览", #selector(MainSplitViewController.menuPanesTwo(_:)), "2", [.control]))
        viewMenu.addItem(item("三栏浏览（三列）", #selector(MainSplitViewController.menuPanesThree(_:)), "3", [.control]))
        viewMenu.addItem(item("四栏浏览（2×2）", #selector(MainSplitViewController.menuPanesFour(_:)), "4", [.control]))
        viewMenu.addItem(.separator())
        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: "外观")
        appearanceMenu.addItem(item("炫彩（Aurora）", #selector(menuDarkAppearance(_:)), "", [], target: self))
        appearanceMenu.addItem(item("纯黑（OLED）", #selector(menuBlackAppearance(_:)), "", [], target: self))
        appearanceMenu.addItem(item("薄纱玻璃（Frosted）", #selector(menuFrostedAppearance(_:)), "", [], target: self))
        appearanceMenu.addItem(item("浅色（Daylight）", #selector(menuLightAppearance(_:)), "", [], target: self))
        appearanceItem.submenu = appearanceMenu
        viewMenu.addItem(appearanceItem)
        viewMenu.addItem(item("窗格布局偏好设置…", #selector(showSettings(_:)), "", [], target: self))
        viewMenu.addItem(item("恢复所有窗口尺寸", #selector(restoreAllWindowSizes(_:)), "", [], target: self))
        viewItem.submenu = viewMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windowMenu.addItem(item("缩放", #selector(NSWindow.performZoom(_:))))
        windowMenu.addItem(item("关闭", #selector(NSWindow.performClose(_:)), "w"))
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    private func item(_ title: String, _ action: Selector,
                      _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command],
                      target: AnyObject? = nil) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.keyEquivalentModifierMask = modifiers
        menuItem.target = target
        return menuItem
    }
}
