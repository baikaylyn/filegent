import AppKit

/// 偏好设置窗口：目前只放多窗格相关设置——启动布局、是否记住上次布局、快捷键说明。
final class SettingsWindowController: NSWindowController {
    /// 用户在设置里切换布局时立刻应用到当前窗口。
    var onApplyPaneCount: ((Int) -> Void)?
    var onApplyAppearance: ((FGAppearanceMode) -> Void)?

    private let appearanceModes: [FGAppearanceMode] = [.dark, .black, .frosted, .light]
    private let appearanceSegment = NSSegmentedControl(labels: ["炫彩", "纯黑", "薄纱", "浅色"],
                                                       trackingMode: .selectOne,
                                                       target: nil, action: nil)

    private let paneSegment = NSSegmentedControl(labels: ["单栏", "双栏", "三栏", "四栏（2×2）"],
                                                 trackingMode: .selectOne,
                                                 target: nil, action: nil)
    // 复选框只画方框，标题交给独立 label：NSButton 自带标题在自定义字号下会被行高裁掉。
    private let rememberBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let rememberLabel = FGTheme.label("记住上次关闭时的窗格布局", size: 11, color: FGTheme.textDim)
    private let defaultHint = FGTheme.label("", size: 10.5, color: FGTheme.textFaint)

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "偏好设置"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = FGTheme.windowAppearance
        window.backgroundColor = FGTheme.opaqueBG
        window.isReleasedWhenClosed = false
        window.center()
        buildContent()
        syncFromPreferences()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildContent() {
        guard let window else { return }
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.opaqueBG.cgColor
        window.contentView = root

        let title = FGTheme.label("偏好设置", size: 15, weight: .semibold)
        let subtitle = FGTheme.label("外观、窗格布局与快捷键", size: 10.5, color: FGTheme.textFaint)

        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2

        let appearanceTitle = FGTheme.label("外观模式", size: 11, weight: .semibold, color: FGTheme.textDim)
        appearanceSegment.target = self
        appearanceSegment.action = #selector(appearanceChanged)
        appearanceSegment.selectedSegment = appearanceModes.firstIndex(of: FGTheme.mode) ?? 0

        let paneTitle = FGTheme.label("启动时的窗格布局", size: 11, weight: .semibold, color: FGTheme.textDim)
        paneSegment.target = self
        paneSegment.action = #selector(paneSegmentChanged)
        paneSegment.selectedSegment = 0

        rememberBox.target = self
        rememberBox.action = #selector(rememberChanged)
        rememberBox.translatesAutoresizingMaskIntoConstraints = false
        rememberBox.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let rememberRow = NSStackView(views: [rememberBox, rememberLabel])
        rememberRow.orientation = .horizontal
        rememberRow.alignment = .centerY
        rememberRow.spacing = 6

        let shortcutTitle = FGTheme.label("快捷切换", size: 11, weight: .semibold, color: FGTheme.textDim)
        let shortcuts = NSStackView(views: [
            shortcutRow("⌃1", "单栏"),
            shortcutRow("⌃2", "双栏"),
            shortcutRow("⌃4", "四栏（2×2）"),
            shortcutRow("⌘⌥S", "显示 / 隐藏侧边栏"),
            shortcutRow("⌘⌥I", "显示 / 隐藏预览检查器")
        ])
        shortcuts.orientation = .vertical
        shortcuts.alignment = .leading
        shortcuts.spacing = 6

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = FGTheme.stroke.withAlphaComponent(0.8).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let stack = NSStackView(views: [header, spacer(12), appearanceTitle, appearanceSegment,
                                        spacer(8), paneTitle, paneSegment,
                                        rememberRow, defaultHint, spacer(6), divider,
                                        spacer(6), shortcutTitle, shortcuts])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            appearanceSegment.widthAnchor.constraint(equalToConstant: 320),
            paneSegment.widthAnchor.constraint(equalToConstant: 300),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func shortcutRow(_ key: String, _ title: String) -> NSView {
        let keyLabel = FGTheme.label(key, size: 10.5, weight: .medium, color: FGTheme.accent)
        keyLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let titleLabel = FGTheme.label(title, size: 10.5, color: FGTheme.textDim)
        let row = NSStackView(views: [keyLabel, titleLabel])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func spacer(_ height: CGFloat) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }

    private func syncFromPreferences() {
        appearanceSegment.selectedSegment = appearanceModes.firstIndex(of: FGTheme.mode) ?? 0
        let count = PanePreferences.defaultCount
        paneSegment.selectedSegment = PanePreferences.supportedCounts.firstIndex(of: count) ?? 0
        rememberBox.state = PanePreferences.remembersLastLayout ? .on : .off
        refreshHint()
    }

    private func refreshHint() {
        if PanePreferences.remembersLastLayout {
            defaultHint.stringValue = "启动时沿用上次关闭时的布局"
        } else {
            defaultHint.stringValue = "每次启动固定使用 \(PanePreferences.defaultCount) 栏"
        }
    }

    func rebuildForAppearance() {
        window?.appearance = FGTheme.windowAppearance
        window?.backgroundColor = FGTheme.opaqueBG
        buildContent()
        syncFromPreferences()
    }

    @objc private func appearanceChanged() {
        let index = max(0, min(appearanceSegment.selectedSegment, appearanceModes.count - 1))
        onApplyAppearance?(appearanceModes[index])
    }

    @objc private func paneSegmentChanged() {
        let index = max(0, min(paneSegment.selectedSegment, PanePreferences.supportedCounts.count - 1))
        let count = PanePreferences.supportedCounts[index]
        PanePreferences.defaultCount = count
        PanePreferences.lastCount = count
        onApplyPaneCount?(count)
        refreshHint()
    }

    @objc private func rememberChanged() {
        PanePreferences.remembersLastLayout = rememberBox.state == .on
        refreshHint()
    }
}
