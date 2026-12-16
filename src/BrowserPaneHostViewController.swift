import AppKit

/// 窗格之间的分割线：细线在深色背景上几乎看不见，这里加粗到 8pt 并画出可见的分隔槽，
/// 同时保留 NSSplitView 自带的拖动调整能力。
final class FGPaneSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 8 }

    override func drawDivider(in rect: NSRect) {
        // 8pt 是拖拽命中区，不再整块铺深色；只留一条浅槽和 1px 冷青中线。
        let slot = FGTheme.isLight
            ? NSColor(srgbRed: 0.93, green: 0.94, blue: 0.955, alpha: 1)
            : NSColor(white: 0.12, alpha: 1)
        slot.setFill()
        rect.fill()
        let line = isVertical
            ? NSRect(x: rect.midX - 0.5, y: rect.minY + 6, width: 1, height: max(rect.height - 12, 1))
            : NSRect(x: rect.minX + 6, y: rect.midY - 0.5, width: max(rect.width - 12, 1), height: 1)
        FGTheme.accent.withAlphaComponent(FGTheme.isLight ? 0.42 : 0.55).setFill()
        line.fill()
    }
}

/// 浏览器多窗格容器：1 栏直接铺满，2 栏左右并排，4 栏按 2×2 网格。
/// 每个窗格都是一个完整的 FileListViewController，目录 / 选择 / 视图模式互不影响。
final class BrowserPaneHostViewController: NSViewController {
    private(set) var panes: [FileListViewController] = []
    private(set) var activeIndex = 0
    private let root = FGPaneSplitView()
    private let actionBar = NSView()
    private let actionStack = NSStackView()
    private let hiddenButton = FGButton(symbol: "eye", tooltip: "显示隐藏文件", size: 26)
    private var showHiddenFiles = false

    var onPaneCount: ((Int) -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onToggleInspector: (() -> Void)?
    var onToggleHidden: (() -> Void)?
    var onRestoreWindows: (() -> Void)?

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = FGTheme.isFrosted ? NSColor.clear.cgColor : FGTheme.bg.cgColor
        view = container
        NotificationCenter.default.addObserver(self, selector: #selector(paletteDidChange),
                                               name: .fgPanePaletteChanged, object: nil)

        // 窗格上方的全局动作条：外观 / 配色 / 窗格数量 / 隐藏文件 / 侧栏与检查器 / 偏好设置。
        actionBar.wantsLayer = true
        actionBar.layer?.backgroundColor = (FGTheme.isFrosted
            ? NSColor(white: 0.98, alpha: 0.72)
            : (FGTheme.isLight ? NSColor(white: 1.0, alpha: 0.92) : FGTheme.overlay(0.025))).cgColor
        actionBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(actionBar)

        let actionHairline = NSView()
        actionHairline.wantsLayer = true
        actionHairline.layer?.backgroundColor = FGTheme.overlay(0.07).cgColor
        actionHairline.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(actionHairline)

        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 5
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(actionStack)

        let paletteButton = makeActionButton(symbol: "paintpalette", tooltip: "窗格配色组合", action: #selector(showPaletteMenu(_:)))
        let appearanceButton = makeActionButton(symbol: "circle.lefthalf.filled", tooltip: "切换外观", action: #selector(showAppearanceMenu(_:)))
        let paneButton = makeActionButton(symbol: "rectangle.split.3x1", tooltip: "切换窗格数量（最多三列）", action: #selector(showPaneMenu(_:)))
        hiddenButton.target = self
        hiddenButton.action = #selector(toggleHiddenFiles(_:))
        let sidebarButton = makeActionButton(symbol: "sidebar.left", tooltip: "显示 / 隐藏左侧栏", action: #selector(toggleSidebar(_:)))
        let inspectorButton = makeActionButton(symbol: "sidebar.right", tooltip: "显示 / 隐藏检查器", action: #selector(toggleInspector(_:)))
        let restoreButton = makeActionButton(symbol: "arrow.counterclockwise", tooltip: "恢复所有窗口的原尺寸", action: #selector(restoreWindows(_:)))
        let settingsButton = makeActionButton(symbol: "gearshape", tooltip: "偏好设置", action: #selector(openSettings(_:)))
        [paletteButton, appearanceButton, paneButton, hiddenButton,
         sidebarButton, inspectorButton, restoreButton, settingsButton].forEach { actionStack.addArrangedSubview($0) }

        root.isVertical = true
        root.dividerStyle = .thin
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.isFrosted ? NSColor.clear.cgColor : FGTheme.bg.cgColor
        root.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(root)
        NSLayoutConstraint.activate([
            actionBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            actionBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            actionBar.topAnchor.constraint(equalTo: container.topAnchor),
            actionBar.heightAnchor.constraint(equalToConstant: 36),
            actionHairline.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor),
            actionHairline.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor),
            actionHairline.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor),
            actionHairline.heightAnchor.constraint(equalToConstant: 1),
            actionStack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -12),
            actionStack.centerYAnchor.constraint(equalTo: actionBar.centerYAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.topAnchor.constraint(equalTo: actionBar.bottomAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    private func makeActionButton(symbol: String, tooltip: String, action: Selector) -> FGButton {
        let button = FGButton(symbol: symbol, tooltip: tooltip, size: 26, tint: FGTheme.textDim, hoverTint: FGTheme.accent)
        button.target = self
        button.action = action
        return button
    }

    func setShowHidden(_ hidden: Bool) {
        showHiddenFiles = hidden
        hiddenButton.image = FGTheme.symbol(hidden ? "eye.slash" : "eye", size: 13)
        hiddenButton.toolTip = hidden ? "隐藏隐藏文件" : "显示隐藏文件"
        for pane in panes { pane.setShowHidden(hidden) }
    }

    @objc private func toggleHiddenFiles(_ sender: Any?) {
        onToggleHidden?()
    }

    @objc private func toggleSidebar(_ sender: Any?) { onToggleSidebar?() }
    @objc private func restoreWindows(_ sender: Any?) { onRestoreWindows?() }
    @objc private func toggleInspector(_ sender: Any?) { onToggleInspector?() }
    @objc private func openSettings(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.showSettings(nil)
    }

    @objc private func showPaneMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let rows: [(title: String, count: Int)] = [
            ("单窗格", 1),
            ("双窗格", 2),
            ("三窗格 · 三列", 3),
            ("四窗格 · 井字", 4)
        ]
        for row in rows {
            let item = NSMenuItem(title: row.title,
                                  action: #selector(selectPaneCount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.count
            item.state = panes.count == row.count ? .on : .off
            menu.addItem(item)
        }
        present(menu, from: sender)
    }

    private func present(_ menu: NSMenu, from sender: NSButton) {
        menu.appearance = FGTheme.windowAppearance
        menu.autoenablesItems = false
        // 等这次 mouseUp 走完再弹：否则菜单第一项会正好接住松手事件，点一下按钮就误选。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak sender] in
            guard let sender else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 16), in: sender)
        }
    }

    @objc private func selectPaneCount(_ item: NSMenuItem) {
        guard let count = item.representedObject as? Int else { return }
        onPaneCount?(count)
    }

    @objc private func showAppearanceMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for mode in FGAppearanceMode.allCases {
            let item = NSMenuItem(title: mode.title,
                                  action: #selector(selectAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == FGTheme.mode ? .on : .off
            menu.addItem(item)
        }
        present(menu, from: sender)
    }

    @objc private func selectAppearance(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let mode = FGAppearanceMode(rawValue: raw) else { return }
        (NSApp.delegate as? AppDelegate)?.applyAppearanceMode(mode)
    }

    @objc private func showPaletteMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for palette in FGPanePalette.allCases {
            let item = NSMenuItem(title: palette.title,
                                  action: #selector(selectPalette(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = palette.rawValue
            item.state = palette == FGPanePalette.current ? .on : .off
            menu.addItem(item)
        }
        present(menu, from: sender)
    }

    @objc private func selectPalette(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let palette = FGPanePalette(rawValue: raw) else { return }
        FGPanePalette.current = palette
    }

    @objc private func paletteDidChange() {
        for (index, pane) in panes.enumerated() {
            pane.paneAccent = FGTheme.paneAccent(index + accentOffset)
        }
    }

    /// 窗口级色相偏移：第二个窗口不要又从青色开始。
    var accentOffset = 0

    func setPanes(_ panes: [FileListViewController]) {
        loadViewIfNeeded()
        let previous = Set(self.panes.map { ObjectIdentifier($0) })
        self.panes = panes
        activeIndex = min(activeIndex, max(0, panes.count - 1))
        // 每个窗格一种颜色，多窗格时才分得清谁是谁。
        for (index, pane) in panes.enumerated() {
            pane.paneAccent = FGTheme.paneAccent(index + accentOffset)
            pane.setShowHidden(showHiddenFiles)
        }
        rebuild()
        // 新增出来的窗格淡入 + 轻微放大到位，像系统里新开的分栏。
        for pane in panes where !previous.contains(ObjectIdentifier(pane)) {
            guard !fgReduceMotion else { continue }
            pane.view.alphaValue = 0
            fgAnimateSpring(0.32) { pane.view.animator().alphaValue = 1 }
        }
    }

    func setActiveIndex(_ index: Int) {
        activeIndex = max(0, min(index, panes.count - 1))
        for (offset, pane) in panes.enumerated() {
            pane.setActivePane(offset == activeIndex)
        }
    }

    private func rebuild() {
        for subview in root.subviews { subview.removeFromSuperview() }

        guard !panes.isEmpty else { return }
        if panes.count == 1 {
            addPane(panes[0], to: root)
            return
        }
        if panes.count == 2 {
            addPane(panes[0], to: root)
            addPane(panes[1], to: root)
            equalize(root)
            return
        }

        // 3 栏：三列直接并排，和双窗格一样都是竖分割。
        if panes.count == 3 {
            for pane in panes { addPane(pane, to: root) }
            equalize(root)
            return
        }

        // 4 栏井字：根竖分成两列，每列再横分成上下两格。
        let left = FGPaneSplitView()
        left.isVertical = false
        addPane(panes[0], to: left)
        addPane(panes[2], to: left)

        let right = FGPaneSplitView()
        right.isVertical = false
        addPane(panes[1], to: right)
        addPane(panes[3], to: right)

        root.addSubview(left)
        root.addSubview(right)
        equalize(root)
        equalize(left)
        equalize(right)
    }

    private func addPane(_ pane: FileListViewController, to split: NSSplitView) {
        pane.loadViewIfNeeded()
        pane.setShowHidden(showHiddenFiles)
        pane.view.autoresizingMask = [.width, .height]
        if !children.contains(pane) { addChild(pane) }
        pane.onDirectoryMayHaveChanged = { [weak self] in
            self?.refreshAllPanes()
        }
        // 用 arrangedSubview 而不是 addSubview：分割线才能被拖动调整。
        split.addArrangedSubview(pane.view)
    }

    private func refreshAllPanes() {
        for pane in panes { pane.refreshContents() }
    }

    func resetPaneSizes() {
        loadViewIfNeeded()
        view.layoutSubtreeIfNeeded()
        func walk(_ split: NSSplitView) {
            equalize(split)
            for sub in split.subviews {
                if let nested = sub as? NSSplitView { walk(nested) }
            }
        }
        walk(root)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func equalize(_ split: NSSplitView) {
        DispatchQueue.main.async { [weak split] in
            guard let split, split.subviews.count > 1 else { return }
            split.layoutSubtreeIfNeeded()
            let total = split.isVertical ? split.bounds.width : split.bounds.height
            let size = total / CGFloat(split.subviews.count)
            for index in 1..<split.subviews.count {
                split.setPosition(size * CGFloat(index), ofDividerAt: index - 1)
            }
        }
    }
}
