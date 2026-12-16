import AppKit
import UniformTypeIdentifiers
import Quartz

protocol FileListDelegate: AnyObject {
    func fileList(_ list: FileListViewController, didActivate item: FileItem)
    func fileList(_ list: FileListViewController, didSelect items: [FileItem],
                  siblings: [FileItem], directory: URL)
    func fileList(_ list: FileListViewController, didRequestPlay item: FileItem,
                  siblings: [FileItem], directory: URL)
    func fileListDidRequestBack(_ list: FileListViewController)
    func fileListDidRequestForward(_ list: FileListViewController)
}

final class FileListViewController: NSViewController {
    weak var delegate: FileListDelegate?

    /// 默认先落在主目录，不要用 Documents：后者在未授权时会弹「文稿」TCC，
    /// 而且启动时还没真正需要读那个目录。
    private(set) var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private(set) var visibleItems: [FileItem] = []
    private var sortKey: FileSortKey = .name
    private var ascending = true
    private var showHidden = false
    private var query = ""
    private var searchRecursive = true
    private var searchWorkItem: DispatchWorkItem?
    /// 列目录的世代号：异步结果回来时如果世代已经变了（又换了目录 / 又改了筛选），直接丢弃。
    private var reloadGeneration = 0
    /// 目录还在后台加载时先记下要选中的文件，结果到位后再补选。
    private var pendingSelectURL: URL?
    /// 首次加载完成后要执行的回调（QA 自检参数用，不依赖同步加载）。
    private var loadCompletions: [() -> Void] = []
    private var hasLoadedOnce = false
    private var capacityText = ""
    private var cutURLs: [URL] = []
    private let fileUndo = UndoManager()
    private var suppressSelectionNotification = false
    private var qaAutoKeepBoth = false
    private static let cutType = NSPasteboard.PasteboardType("com.wilkins.filegent.cut")
    let paneID = UUID().uuidString
    var onDirectoryMayHaveChanged: (() -> Void)?

    enum ViewMode: Int { case list = 0, icons = 1, columns = 2 }

    private let header = NSView()
    private let tabBar = NSView()
    private let tabStack = FGTabStackView()
    private let newTabButton = FGButton(symbol: "plus", tooltip: "新建标签页")
    private struct PaneTab { var url: URL }
    private var tabs: [PaneTab] = []
    private var activeTabIndex = 0
    private var isRestoringTabs = false
    private var didRestoreTabs = false
    /// 主窗口为每个窗格分配稳定 key，标签页才能在重启后回到原位置。
    var tabPersistenceKey: String? {
        didSet {
            guard isViewLoaded, oldValue != tabPersistenceKey else { return }
            didRestoreTabs = false
            restoreTabsFromDefaults()
        }
    }
    /// 顶部标识条：三色渐变而不是单色，多个窗格并排时像一道细光。
    private let activeBar = FGGradientView(colors: [FGTheme.accentDeep, FGTheme.accent, FGTheme.mint])
    /// 窗格底下的极光；只做氛围，不拦截事件。
    private let backdrop = FGAuroraBackdropView(accent: FGTheme.accent, intensity: 0.9)
    /// 磨砂模式才启用：真正把桌面做 behindWindow 模糊，而不是只画一层灰色。
    private let frostedBackdrop = NSVisualEffectView()
    /// 头部染色：从强调色极淡地向下淡出，取代之前整块 16% 的平涂。
    private let headerWash = FGGradientView(colors: [NSColor.clear, NSColor.clear])
    private let table = FileListView()
    private let listHeader = FileListHeaderBar()
    private var listHeaderHeight: NSLayoutConstraint!
    private let iconView = FileIconView()
    private let columnView = FileColumnView()
    private var viewMode: ViewMode = .list
    private let viewSwitch = NSSegmentedControl()
    /// 底栏「框选」：开启后可在列表任意位置拖出矩形；完成一次自动收起，
    /// 避免用户下一次想拖文件时还在框选模式里。
    private let marqueeButton = NSButton(title: "框选", target: nil, action: nil)
    /// 面包屑：每一段都是可直接点击的按钮，点哪段跳到哪层，不再弹菜单。
    private let pathBar = NSStackView()
    private let pathStackView = NSView()
    private let pathInput = NSTextField()
    private var pathEditing = false
    private var breadcrumbURLs: [URL] = []
    private var breadcrumbWidth: CGFloat = 0
    private let backButton = FGButton(symbol: "chevron.left", tooltip: "后退（⌘[）")
    private let forwardButton = FGButton(symbol: "chevron.right", tooltip: "前进（⌘]）")
    private let newFolderButton = FGButton(symbol: "folder.badge.plus", tooltip: "新建文件夹（⇧⌘N）")
    private let searchField = NSSearchField()
    private let searchScope = NSButton(checkboxWithTitle: "子文件夹", target: nil, action: nil)
    private var searchScopeWidth: NSLayoutConstraint!
    private var searchScopeNaturalWidth: CGFloat = 78
    private var filterPopupNaturalWidth: CGFloat = 80
    private var compactHeader = false
    private let sortPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let filterPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var filterPopupWidth: NSLayoutConstraint!
    private let directionButton = FGButton(symbol: "arrow.up", tooltip: "排序方向")
    private let countLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let trashManageButton = NSButton(title: "清空废纸篓", target: nil, action: nil)
    private let capacityLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let transferCenter = FileTransferCenter()
    private let transferProgress = NSProgressIndicator()
    private let cancelTransferButton = NSButton(title: "取消", target: nil, action: nil)
    private let pauseTransferButton = NSButton(title: "暂停", target: nil, action: nil)
    private let transferSpeedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var transferActive = false
    private var transferIsMove = false
    private var transferDestinations: [URL] = []
    private var transferPairs: [(from: URL, to: URL)] = []
    private let emptyView = NSView()
    private let emptyAction = NSButton()
    /// 最近一次列目录的错误：用来区分「空目录」和「没权限」。
    private var loadError: Error?
    private let emptyIcon = NSImageView()
    private let emptyTitle = FGTheme.label("", size: 15, weight: .medium, color: FGTheme.textDim)
    private var infoWindow: FileInfoWindowController?
    private var archiveRunning = false
    private var archiveWindow: ArchiveBrowserWindowController?
    private var archiveProcess: Process?
    private let emptyHint = FGTheme.label("", size: 11, color: FGTheme.textFaint)

    override func loadView() {
        let root = NSView()
        root.wantsLayer = false
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installBackdrop()
        buildHeader()
        ensureTabs()
        rebuildTabBar()
        buildBrowsers()
        buildFooter()
        buildEmptyState()
        NotificationCenter.default.addObserver(self, selector: #selector(marksChanged(_:)),
                                               name: FGMarks.changedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(columnsChanged(_:)),
                                               name: FGColumns.changedNotification, object: nil)
        restoreTabsFromDefaults()
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: FGMarks.changedNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: FGColumns.changedNotification, object: nil)
    }

    @objc private func marksChanged(_ notification: Notification) {
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    @objc private func columnsChanged(_ notification: Notification) {
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    private func installBackdrop() {
        if FGTheme.isFrosted {
            frostedBackdrop.material = .underWindowBackground
            frostedBackdrop.blendingMode = .behindWindow
            frostedBackdrop.state = .active
            frostedBackdrop.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(frostedBackdrop, positioned: .below, relativeTo: nil)
            NSLayoutConstraint.activate([
                frostedBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                frostedBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                frostedBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
                frostedBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        }
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        if FGTheme.isFrosted {
            view.addSubview(backdrop, positioned: .above, relativeTo: frostedBackdrop)
        } else {
            view.addSubview(backdrop, positioned: .below, relativeTo: nil)
        }
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func buildHeader() {
        tabBar.wantsLayer = true
        tabBar.layer?.backgroundColor = (FGTheme.isFrosted
            ? NSColor(white: 1.0, alpha: 0.62)
            : (FGTheme.isLight ? NSColor(white: 1.0, alpha: 0.86) : FGTheme.overlay(0.035))).cgColor
        tabBar.layer?.masksToBounds = true
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabBar)

        let tabHairline = NSView()
        tabHairline.wantsLayer = true
        tabHairline.layer?.backgroundColor = FGTheme.overlay(0.055).cgColor
        tabHairline.translatesAutoresizingMaskIntoConstraints = false
        tabBar.addSubview(tabHairline)

        tabStack.orientation = .horizontal
        tabStack.alignment = .centerY
        tabStack.spacing = 4
        tabStack.onMoveTab = { [weak self] from, to in self?.moveTab(from: from, to: to) }
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        tabBar.addSubview(tabStack)

        newTabButton.target = self
        newTabButton.action = #selector(addTab)
        tabBar.addSubview(newTabButton)

        NSLayoutConstraint.activate([
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 32),
            tabHairline.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            tabHairline.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            tabHairline.bottomAnchor.constraint(equalTo: tabBar.bottomAnchor),
            tabHairline.heightAnchor.constraint(equalToConstant: 1),
            tabStack.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor, constant: 10),
            tabStack.trailingAnchor.constraint(lessThanOrEqualTo: newTabButton.leadingAnchor, constant: -6),
            tabStack.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            tabStack.heightAnchor.constraint(equalToConstant: 24),
            newTabButton.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor, constant: -8),
            newTabButton.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor)
        ])

        header.wantsLayer = true
        header.layer?.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        // 玻璃底：深色模式压暗、浅色模式提亮，都透出一点底下的极光。
        let headerColor: NSColor = FGTheme.isBlack
            ? .black
            : (FGTheme.isFrosted
                ? NSColor(white: 1.0, alpha: 0.58)
                : (FGTheme.isLight
                ? NSColor(white: 1.0, alpha: 0.78)
                : NSColor(srgbRed: 0.047, green: 0.062, blue: 0.080, alpha: 0.72)))
        header.layer?.backgroundColor = headerColor.cgColor
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        headerWash.startPoint = CGPoint(x: 0.5, y: 1.0)
        headerWash.endPoint = CGPoint(x: 0.5, y: 0.0)
        headerWash.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerWash)

        // 分隔线两头淡出，比一根通栏实线更轻。
        let hairline = FGGradientView(colors: [NSColor.clear, FGTheme.strokeStrong, NSColor.clear])
        hairline.startPoint = CGPoint(x: 0.0, y: 0.5)
        hairline.endPoint = CGPoint(x: 1.0, y: 0.5)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(hairline)

        activeBar.wantsLayer = true
        activeBar.layer?.shadowColor = FGTheme.accent.cgColor
        activeBar.layer?.shadowOpacity = 0.5
        activeBar.layer?.shadowRadius = 8
        activeBar.layer?.shadowOffset = .zero
        activeBar.isHidden = true
        activeBar.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(activeBar)

        let folderIcon = NSImageView()
        folderIcon.image = FGTheme.symbol("folder", size: 12)
        folderIcon.contentTintColor = FGTheme.accent.withAlphaComponent(0.8)
        folderIcon.translatesAutoresizingMaskIntoConstraints = false

        pathBar.orientation = .horizontal
        pathBar.spacing = 3
        pathBar.alignment = .centerY
        pathBar.distribution = .fill
        pathBar.translatesAutoresizingMaskIntoConstraints = false

        // ⌘L / 双击路径栏切换到可编辑输入框：像浏览器一样直接键入路径回车跳转。
        pathInput.isBordered = true
        pathInput.bezelStyle = .roundedBezel
        pathInput.font = FGTheme.font(12)
        pathInput.focusRingType = .none
        pathInput.isHidden = true
        pathInput.target = self
        pathInput.action = #selector(commitPathInput)
        pathInput.delegate = self
        pathInput.translatesAutoresizingMaskIntoConstraints = false

        let pathEditGesture = NSClickGestureRecognizer(target: self, action: #selector(activatePathInput))
        pathEditGesture.numberOfClicksRequired = 2
        pathStackView.addGestureRecognizer(pathEditGesture)

        let pathStack = pathStackView
        pathStack.translatesAutoresizingMaskIntoConstraints = false
        pathStack.addSubview(folderIcon)
        pathStack.addSubview(pathBar)
        pathStack.addSubview(pathInput)

        [backButton, forwardButton, newFolderButton].forEach { header.addSubview($0) }
        header.addSubview(pathStack)

        backButton.target = self
        backButton.action = #selector(goBack)
        forwardButton.target = self
        forwardButton.action = #selector(goForward)
        newFolderButton.target = self
        newFolderButton.action = #selector(createFolder)

        let searchPanel = FGGlassPanel(radius: 8,
                                       fill: FGTheme.isBlack
                                        ? NSColor.black.withAlphaComponent(0.86)
                                        : (FGTheme.isFrosted
                                            ? NSColor(white: 0.97, alpha: 0.56)
                                            : (FGTheme.isLight
                                                ? NSColor(white: 1.0, alpha: 0.82)
                                                : NSColor(srgbRed: 0.016, green: 0.024, blue: 0.033, alpha: 0.72))),
                                       border: FGTheme.overlay(0.055))
        searchPanel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(searchPanel)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.backgroundColor = .clear
        searchField.focusRingType = .none
        searchField.font = FGTheme.font(11.5)
        searchField.textColor = FGTheme.text
        searchField.placeholderString = "搜索文件与文件夹"
        searchField.delegate = self
        searchPanel.addSubview(searchField)

        searchScope.translatesAutoresizingMaskIntoConstraints = false
        searchScope.font = FGTheme.font(10.5)
        searchScope.contentTintColor = FGTheme.accent
        // 复选框标题在自定义外观下会退回黑色（1.0.10 截图里就几乎看不见），显式给浅色。
        searchScope.attributedTitle = NSAttributedString(
            string: "子文件夹",
            attributes: [.font: FGTheme.font(10.5), .foregroundColor: FGTheme.textDim])
        searchScope.state = .on
        searchScope.toolTip = "搜索当前文件夹及所有子文件夹"
        searchScope.target = self
        searchScope.action = #selector(searchScopeChanged)
        header.addSubview(searchScope)

        sortPopup.translatesAutoresizingMaskIntoConstraints = false
        sortPopup.isBordered = false
        sortPopup.font = FGTheme.font(11)
        let sortTitles = ["名称", "修改日期", "大小", "创建日期"]
        sortPopup.addItems(withTitles: sortTitles)
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged)
        sortPopup.wantsLayer = true
        sortPopup.layer?.cornerRadius = 7
        sortPopup.layer?.backgroundColor = FGTheme.overlay(0.05).cgColor
        header.addSubview(sortPopup)

        filterPopup.translatesAutoresizingMaskIntoConstraints = false
        filterPopup.isBordered = false
        filterPopup.font = FGTheme.font(11)
        let filterTitles = ["全部", "文件夹", "图片", "视频", "音频",
                            "文档", "压缩包", "今天", "最近 7 天", "> 100 MB"]
        filterPopup.addItems(withTitles: filterTitles)
        filterPopup.target = self
        filterPopup.action = #selector(filterChanged)
        filterPopup.wantsLayer = true
        filterPopup.layer?.cornerRadius = 7
        filterPopup.layer?.backgroundColor = FGTheme.overlay(0.05).cgColor
        filterPopup.toolTip = "按类型 / 日期 / 大小筛选"
        header.addSubview(filterPopup)

        directionButton.target = self
        directionButton.action = #selector(toggleDirection)
        header.addSubview(directionButton)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 78),

            headerWash.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerWash.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerWash.topAnchor.constraint(equalTo: header.topAnchor),
            headerWash.bottomAnchor.constraint(equalTo: header.bottomAnchor),

            activeBar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            activeBar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            activeBar.topAnchor.constraint(equalTo: header.topAnchor),
            activeBar.heightAnchor.constraint(equalToConstant: 2.5),

            hairline.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            backButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            backButton.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
            forwardButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),

            newFolderButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            newFolderButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),

            pathStack.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 10),
            pathStack.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            pathStack.trailingAnchor.constraint(equalTo: newFolderButton.leadingAnchor, constant: -8),
            pathStack.heightAnchor.constraint(equalToConstant: 26),

            folderIcon.leadingAnchor.constraint(equalTo: pathStack.leadingAnchor),
            folderIcon.centerYAnchor.constraint(equalTo: pathStack.centerYAnchor),
            folderIcon.widthAnchor.constraint(equalToConstant: 14),
            folderIcon.heightAnchor.constraint(equalToConstant: 14),

            pathBar.leadingAnchor.constraint(equalTo: folderIcon.trailingAnchor, constant: 6),
            pathBar.trailingAnchor.constraint(lessThanOrEqualTo: pathStack.trailingAnchor),
            pathBar.centerYAnchor.constraint(equalTo: pathStack.centerYAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: 20),

            pathInput.leadingAnchor.constraint(equalTo: folderIcon.trailingAnchor, constant: 6),
            pathInput.trailingAnchor.constraint(equalTo: pathStack.trailingAnchor),
            pathInput.centerYAnchor.constraint(equalTo: pathStack.centerYAnchor),
            pathInput.heightAnchor.constraint(equalToConstant: 22),

            searchPanel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            searchPanel.topAnchor.constraint(equalTo: header.topAnchor, constant: 46),
            searchPanel.heightAnchor.constraint(equalToConstant: 26),
            searchPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),

            searchField.leadingAnchor.constraint(equalTo: searchPanel.leadingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: searchPanel.trailingAnchor, constant: -6),
            searchField.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),

            directionButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            directionButton.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),

            sortPopup.trailingAnchor.constraint(equalTo: directionButton.leadingAnchor, constant: -6),
            sortPopup.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),
            sortPopup.widthAnchor.constraint(equalToConstant: Self.popupWidth(for: sortTitles, font: FGTheme.font(11))),
            sortPopup.heightAnchor.constraint(equalToConstant: 26),

            searchPanel.trailingAnchor.constraint(equalTo: filterPopup.leadingAnchor, constant: -5),
            filterPopup.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),
            filterPopup.trailingAnchor.constraint(equalTo: searchScope.leadingAnchor, constant: -5),
            searchScope.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),
            searchScope.trailingAnchor.constraint(equalTo: sortPopup.leadingAnchor, constant: -3)
        ])
        // 宽度按真实文字量算：固定 64pt 装不下 4 个汉字 + 复选框，会把「子文件夹」截断。
        searchScopeNaturalWidth = ceil(searchScope.fittingSize.width) + 4
        filterPopupNaturalWidth = Self.popupWidth(for: filterTitles, font: FGTheme.font(11))
        searchScopeWidth = searchScope.widthAnchor.constraint(equalToConstant: searchScopeNaturalWidth)
        searchScopeWidth.isActive = true
        filterPopupWidth = filterPopup.widthAnchor.constraint(equalToConstant: filterPopupNaturalWidth)
        filterPopupWidth.isActive = true
    }

    /// 下拉按钮：最长条目文字宽 + 右侧箭头与内边距。
    private static func popupWidth(for titles: [String], font: NSFont) -> CGFloat {
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return ceil(widest) + 36
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutBreadcrumb()
        // 窄窗格里长占位文案会被截成半句，换短文案更干净。
        searchField.placeholderString = searchField.frame.width < 120 ? "搜索" : "搜索文件与文件夹"
        let compact = view.bounds.width < 360
        guard compact != compactHeader else { return }
        compactHeader = compact
        searchScope.isHidden = compact
        searchScopeWidth.constant = compact ? 0 : searchScopeNaturalWidth
        filterPopup.isHidden = compact
        filterPopupWidth.constant = compact ? 0 : filterPopupNaturalWidth
    }

    private func buildBrowsers() {
        table.onDelete = { [weak self] in self?.trashSelection() }
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onCopy = { [weak self] in self?.copySelection(cut: false) }
        table.onCut = { [weak self] in self?.copySelection(cut: true) }
        table.onPaste = { [weak self] in self?.pasteClipboard() }
        table.onActivate = { [weak self] row in self?.activate(row: row) }
        table.onDropURLs = { [weak self] urls in self?.importDropped(urls) }
        table.onDropTransfer = { [weak self] urls, operation, sourceID in
            self?.handleDrop(urls, operation: operation, sourcePaneID: sourceID) ?? false
        }
        table.onQuickLook = { [weak self] in self?.quickLookSelection() }
        table.onSelectionChange = { [weak self] in self?.selectionDidChange() }
        table.menuProvider = { [weak self] _ in self?.buildContextMenu() }

        iconView.onDelete = { [weak self] in self?.trashSelection() }
        iconView.onOpen = { [weak self] in self?.openSelected() }
        iconView.onCopy = { [weak self] in self?.copySelection(cut: false) }
        iconView.onCut = { [weak self] in self?.copySelection(cut: true) }
        iconView.onPaste = { [weak self] in self?.pasteClipboard() }
        iconView.onActivate = { [weak self] row in self?.activate(row: row) }
        iconView.onDropURLs = { [weak self] urls in self?.importDropped(urls) }
        iconView.onDropTransfer = { [weak self] urls, operation, sourceID in
            self?.handleDrop(urls, operation: operation, sourcePaneID: sourceID) ?? false
        }
        iconView.onQuickLook = { [weak self] in self?.quickLookSelection() }
        iconView.onSelectionChange = { [weak self] in self?.selectionDidChange() }
        iconView.menuProvider = { [weak self] _ in self?.buildContextMenu() }

        columnView.onDelete = { [weak self] in self?.trashSelection() }
        columnView.onOpen = { [weak self] in self?.openSelected() }
        columnView.onCopy = { [weak self] in self?.copySelection(cut: false) }
        columnView.onCut = { [weak self] in self?.copySelection(cut: true) }
        columnView.onPaste = { [weak self] in self?.pasteClipboard() }
        columnView.onActivateItem = { [weak self] item in self?.activate(item: item) }
        columnView.onNavigate = { [weak self] url in
            guard let self else { return }
            self.delegate?.fileList(self, didActivate: FileItem(url: url))
        }
        columnView.onDropURLs = { [weak self] urls in self?.importDropped(urls) }
        columnView.onDropTransfer = { [weak self] urls, operation, sourceID in
            self?.handleDrop(urls, operation: operation, sourcePaneID: sourceID) ?? false
        }
        columnView.onQuickLook = { [weak self] in self?.quickLookSelection() }
        columnView.onSelectionChange = { [weak self] in self?.selectionDidChange() }
        columnView.menuProvider = { [weak self] _ in self?.buildContextMenu() }

        // 列头只属于列表视图；图标 / 分栏不显示，靠高度约束归零收掉占位。
        listHeader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listHeader)
        listHeader.onSort = { [weak self] key, ascending in
            self?.applySort(key, ascending: ascending)
        }
        listHeaderHeight = listHeader.heightAnchor.constraint(equalToConstant: FGFileColumns.headerHeight)
        NSLayoutConstraint.activate([
            listHeader.topAnchor.constraint(equalTo: header.bottomAnchor),
            listHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listHeaderHeight
        ])

        for browser in [table, iconView, columnView] as [NSView] {
            browser.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(browser)
            let top = browser === table
                ? browser.topAnchor.constraint(equalTo: listHeader.bottomAnchor)
                : browser.topAnchor.constraint(equalTo: header.bottomAnchor)
            NSLayoutConstraint.activate([
                top,
                browser.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                browser.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                browser.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30)
            ])
        }
        listHeader.update(sort: sortKey, ascending: ascending)
        table.paneID = paneID
        iconView.paneID = paneID
        columnView.paneID = paneID
        table.fileUndoManager = fileUndo
        iconView.fileUndoManager = fileUndo
        columnView.fileUndoManager = fileUndo
        table.onMarqueeFinished = { [weak self] in self?.setMarqueeMode(false) }
        iconView.onMarqueeFinished = { [weak self] in self?.setMarqueeMode(false) }
        iconView.isHidden = true
        columnView.isHidden = true
    }

    private func selectionDidChange() {
        if suppressSelectionNotification {
            updateStatus()
            return
        }
        updateStatus()
        notifyCurrentSelection()
        if let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self {
            panel.reloadData()
        }
    }

    private func buildFooter() {
        // 底栏本来就是贴边的一条信息带，用渐隐线收口，比通栏实线安静。
        let line = FGGradientView(colors: [NSColor.clear, FGTheme.strokeStrong, NSColor.clear])
        line.startPoint = CGPoint(x: 0.0, y: 0.5)
        line.endPoint = CGPoint(x: 1.0, y: 0.5)
        line.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(line)

        let footerFill = FGPassThroughView()
        footerFill.wantsLayer = true
        footerFill.layer?.backgroundColor = FGTheme.overlay(0.012).cgColor
        footerFill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footerFill)

        countLabel.font = FGTheme.mono(10)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.toolTip = "跨窗格拖拽：默认复制；按住 ⌥ 拖拽为移动"
        capacityLabel.translatesAutoresizingMaskIntoConstraints = false
        capacityLabel.alignment = .right
        capacityLabel.font = FGTheme.mono(10)
        view.addSubview(countLabel)
        view.addSubview(capacityLabel)

        trashManageButton.bezelStyle = .inline
        trashManageButton.isBordered = false
        trashManageButton.font = FGTheme.font(10.5)
        trashManageButton.contentTintColor = FGTheme.danger
        trashManageButton.target = self
        trashManageButton.action = #selector(emptyTrash)
        trashManageButton.isHidden = true
        trashManageButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(trashManageButton)

        viewSwitch.segmentCount = 3
        viewSwitch.segmentStyle = .capsule
        viewSwitch.trackingMode = .selectOne
        viewSwitch.selectedSegment = 0
        viewSwitch.setImage(FGTheme.symbol("list.bullet", size: 11), forSegment: 0)
        viewSwitch.setImage(FGTheme.symbol("square.grid.2x2", size: 11), forSegment: 1)
        viewSwitch.setImage(FGTheme.symbol("rectangle.split.3x1", size: 11), forSegment: 2)
        viewSwitch.toolTip = "视图模式（⌘1 列表 / ⌘2 图标 / ⌘3 分栏）"
        viewSwitch.target = self
        viewSwitch.action = #selector(viewModeChanged)
        viewSwitch.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(viewSwitch)

        marqueeButton.isBordered = false
        marqueeButton.bezelStyle = .inline
        marqueeButton.font = FGTheme.font(10.5, .medium)
        marqueeButton.contentTintColor = FGTheme.textDim
        marqueeButton.toolTip = "框选模式：也可直接按住 Ctrl 拖拽画框；Esc 取消"
        marqueeButton.target = self
        marqueeButton.action = #selector(toggleMarqueeMode)
        marqueeButton.wantsLayer = true
        marqueeButton.layer?.cornerRadius = 6
        marqueeButton.layer?.cornerCurve = .continuous
        marqueeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(marqueeButton)

        transferProgress.style = .bar
        transferProgress.isIndeterminate = false
        transferProgress.minValue = 0
        transferProgress.maxValue = 1
        transferProgress.doubleValue = 0
        transferProgress.controlSize = .small
        transferProgress.isHidden = true
        transferProgress.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(transferProgress)

        cancelTransferButton.bezelStyle = .inline
        cancelTransferButton.isBordered = false
        cancelTransferButton.font = FGTheme.font(10.5)
        cancelTransferButton.contentTintColor = FGTheme.accent
        cancelTransferButton.target = self
        cancelTransferButton.action = #selector(cancelTransfer)
        cancelTransferButton.isHidden = true
        cancelTransferButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cancelTransferButton)

        pauseTransferButton.bezelStyle = .inline
        pauseTransferButton.isBordered = false
        pauseTransferButton.font = FGTheme.font(10.5)
        pauseTransferButton.contentTintColor = FGTheme.accent
        pauseTransferButton.target = self
        pauseTransferButton.action = #selector(toggleTransferPause)
        pauseTransferButton.isHidden = true
        pauseTransferButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pauseTransferButton)

        transferSpeedPopup.addItems(withTitles: ["不限速", "1 MB/s", "5 MB/s", "10 MB/s", "30 MB/s"])
        transferSpeedPopup.selectItem(at: 0)
        transferSpeedPopup.font = FGTheme.font(10.5)
        transferSpeedPopup.isBordered = false
        transferSpeedPopup.wantsLayer = true
        transferSpeedPopup.layer?.cornerRadius = 5
        transferSpeedPopup.layer?.backgroundColor = FGTheme.overlay(0.05).cgColor
        transferSpeedPopup.target = self
        transferSpeedPopup.action = #selector(transferSpeedChanged)
        transferSpeedPopup.isHidden = true
        transferSpeedPopup.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(transferSpeedPopup)

        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30),
            line.heightAnchor.constraint(equalToConstant: 1),

            footerFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerFill.topAnchor.constraint(equalTo: line.topAnchor),
            footerFill.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            countLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            countLabel.centerYAnchor.constraint(equalTo: view.bottomAnchor, constant: -15),
            trashManageButton.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 12),
            trashManageButton.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
            trashManageButton.widthAnchor.constraint(equalToConstant: 76),
            viewSwitch.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            viewSwitch.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
            viewSwitch.widthAnchor.constraint(equalToConstant: 104),
            marqueeButton.leadingAnchor.constraint(equalTo: viewSwitch.trailingAnchor, constant: 8),
            marqueeButton.centerYAnchor.constraint(equalTo: viewSwitch.centerYAnchor),
            marqueeButton.widthAnchor.constraint(equalToConstant: 44),
            marqueeButton.heightAnchor.constraint(equalToConstant: 22),
            capacityLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            capacityLabel.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
            capacityLabel.leadingAnchor.constraint(greaterThanOrEqualTo: marqueeButton.trailingAnchor, constant: 8),

            transferProgress.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            transferProgress.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            transferProgress.bottomAnchor.constraint(equalTo: line.topAnchor),
            transferProgress.heightAnchor.constraint(equalToConstant: 2),

            cancelTransferButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            cancelTransferButton.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),

            pauseTransferButton.trailingAnchor.constraint(equalTo: cancelTransferButton.leadingAnchor, constant: -8),
            pauseTransferButton.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),

            transferSpeedPopup.trailingAnchor.constraint(equalTo: pauseTransferButton.leadingAnchor, constant: -6),
            transferSpeedPopup.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
            transferSpeedPopup.widthAnchor.constraint(equalToConstant: 78)
        ])
    }

    private func buildEmptyState() {
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyView)

        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.image = FGTheme.symbol("folder.badge.questionmark", size: 40)
        emptyIcon.contentTintColor = FGTheme.textFaint
        emptyTitle.translatesAutoresizingMaskIntoConstraints = false
        emptyTitle.alignment = .center
        emptyHint.translatesAutoresizingMaskIntoConstraints = false
        emptyHint.alignment = .center
        emptyHint.maximumNumberOfLines = 2
        emptyHint.lineBreakMode = .byWordWrapping

        [emptyIcon, emptyTitle, emptyHint].forEach { emptyView.addSubview($0) }

        emptyAction.title = "打开系统设置"
        emptyAction.bezelStyle = .rounded
        emptyAction.font = FGTheme.font(11, .medium)
        emptyAction.target = self
        emptyAction.action = #selector(openPrivacySettings)
        emptyAction.isHidden = true
        emptyAction.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [emptyIcon, emptyTitle, emptyHint, emptyAction])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyView.addSubview(stack)

        NSLayoutConstraint.activate([
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
            stack.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyView.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: emptyView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: emptyView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: emptyView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: emptyView.bottomAnchor),
            emptyIcon.widthAnchor.constraint(equalToConstant: 48),
            emptyIcon.heightAnchor.constraint(equalToConstant: 48)
        ])
        emptyView.isHidden = true
    }

    func show(directory url: URL, direction: FGNavDirection = .fade) {
        let changed = url.standardizedFileURL != currentURL.standardizedFileURL
        currentURL = url.standardizedFileURL
        query = ""
        if searchField.stringValue != query { searchField.stringValue = query }
        reloadItems(selecting: nil, notifySelection: true, direction: changed ? direction : nil)
        rebuildBreadcrumb()
        trashManageButton.isHidden = !isTrashDirectory
        syncActiveTabURL()
    }

    // MARK: - 面包屑

    private func rebuildBreadcrumb() {
        var urls: [URL] = []
        var accumulated = URL(fileURLWithPath: "/")
        for component in currentURL.pathComponents where component != "/" {
            accumulated.appendPathComponent(component)
            urls.append(accumulated)
        }
        if currentURL.path == "/" { urls = [URL(fileURLWithPath: "/")] }
        breadcrumbURLs = urls
        breadcrumbWidth = 0
        layoutBreadcrumb()
    }

    private func layoutBreadcrumb() {
        let available = max(pathStackView.bounds.width - 20, 60)
        guard available != breadcrumbWidth else { return }
        breadcrumbWidth = available

        pathBar.arrangedSubviews.forEach {
            pathBar.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard !breadcrumbURLs.isEmpty else { return }

        // 从右往左装箱：放不下的靠前层级收进省略号，保证当前层级永远可见。
        var visible: [URL] = []
        var used: CGFloat = 0
        for url in breadcrumbURLs.reversed() {
            let isLast = visible.isEmpty
            let width = segmentWidth(for: url, emphasized: isLast)
            let extra = width + (visible.isEmpty ? 0 : 15)
            if !visible.isEmpty, used + extra > available { break }
            used += extra
            visible.insert(url, at: 0)
        }
        let hidden = breadcrumbURLs.count - visible.count

        if hidden > 0 {
            let deepestHidden = breadcrumbURLs[hidden - 1]
            let ellipsis = segmentButton(title: "…", target: deepestHidden, tooltip: "跳到 \(deepestHidden.path)")
            pathBar.addArrangedSubview(ellipsis)
            pathBar.addArrangedSubview(separator())
        }

        for (index, url) in visible.enumerated() {
            let isLast = index == visible.count - 1
            // 家目录直接显示文件夹名（与标签页 / 侧栏一致），不再缩成一个小「~」让人误以为被截断。
            let title = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
            let button = segmentButton(title: title, target: url, tooltip: url.path, emphasized: isLast)
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: FGTheme.font(12, isLast ? .semibold : .regular),
                .foregroundColor: isLast ? FGTheme.text : FGTheme.textDim
            ])
            pathBar.addArrangedSubview(button)
            if !isLast { pathBar.addArrangedSubview(separator()) }
        }
    }

    private func segmentWidth(for url: URL, emphasized: Bool) -> CGFloat {
        let title = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        let attributes: [NSAttributedString.Key: Any] = [.font: FGTheme.font(12, emphasized ? .semibold : .regular)]
        return (title as NSString).size(withAttributes: attributes).width + 10
    }

    private func segmentButton(title: String, target: URL, tooltip: String?, emphasized: Bool = false) -> NSButton {
        let button = FGSegmentButton()
        button.isBordered = false
        button.bezelStyle = .inline
        button.focusRingType = .none
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: FGTheme.font(11.5, emphasized ? .semibold : .regular),
            .foregroundColor: emphasized ? FGTheme.text : FGTheme.textDim
        ])
        button.toolTip = tooltip
        button.target = self
        button.action = #selector(jumpToSegment(_:))
        button.identifier = NSUserInterfaceItemIdentifier(target.path)
        button.contentTintColor = emphasized ? FGTheme.text : FGTheme.textDim
        return button
    }

    private func separator() -> NSImageView {
        let view = NSImageView()
        view.image = FGTheme.symbol("chevron.right", size: 8)
        view.contentTintColor = FGTheme.textFaint.withAlphaComponent(0.7)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 9).isActive = true
        view.heightAnchor.constraint(equalToConstant: 10).isActive = true
        return view
    }

    // MARK: - 标签页

    private func ensureTabs() {
        if tabs.isEmpty { tabs = [PaneTab(url: currentURL)] }
        activeTabIndex = min(max(activeTabIndex, 0), tabs.count - 1)
    }

    private func syncActiveTabURL() {
        ensureTabs()
        tabs[activeTabIndex].url = currentURL
        // 只有标题 / 激活态变化：复用现有标签视图原地更新，不再整排拆掉重建（那会闪一下）。
        refreshTabBar()
        persistTabs()
    }

    private func persistTabs() {
        guard let key = tabPersistenceKey, !isRestoringTabs else { return }
        UserDefaults.standard.set(tabs.map { $0.url.path }, forKey: key + ".urls")
        UserDefaults.standard.set(activeTabIndex, forKey: key + ".active")
    }

    func restoreTabsFromDefaults() {
        guard !didRestoreTabs,
              let key = tabPersistenceKey,
              let paths = UserDefaults.standard.stringArray(forKey: key + ".urls"),
              !paths.isEmpty else { return }
        didRestoreTabs = true
        isRestoringTabs = true
        defer { isRestoringTabs = false }
        // 启动恢复时跳过 TCC 保护目录（桌面 / 文稿 / 下载 / 影片 / 图片 / 音乐），
        // 先回到主目录；等用户主动点侧栏再按需授权，避免一开 App 连弹授权框。
        var seen = Set<String>()
        let restored = paths.compactMap { path -> PaneTab? in
            let url = MainSplitViewController.launchSafeURL(URL(fileURLWithPath: path))
            guard seen.insert(url.path).inserted else { return nil }
            return PaneTab(url: url)
        }
        tabs = restored.isEmpty ? [PaneTab(url: FileManager.default.homeDirectoryForCurrentUser)] : restored
        activeTabIndex = min(max(UserDefaults.standard.integer(forKey: key + ".active"), 0), tabs.count - 1)
        rebuildTabBar()
        show(directory: tabs[activeTabIndex].url)
    }

    private func tabTitle(for url: URL) -> String {
        if url.path == "/" { return "Macintosh HD" }
        let name = url.lastPathComponent
        return name.isEmpty ? "Macintosh HD" : name
    }

    private func rebuildTabBar() {
        guard tabBar.superview != nil else { return }
        tabStack.arrangedSubviews.forEach {
            tabStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for (index, tab) in tabs.enumerated() {
            let item = FGFileTabView(title: tabTitle(for: tab.url), accent: paneAccent,
                                     active: index == activeTabIndex, index: index)
            item.onSelect = { [weak self] in self?.activateTab(index) }
            item.onClose = { [weak self] in self?.closeTab(index) }
            tabStack.addArrangedSubview(item)
        }
    }

    /// 标签数量和顺序没变时只原地刷新标题 / 激活态，避免每次进目录都重建整排标签造成闪动。
    private func refreshTabBar() {
        guard tabBar.superview != nil else { return }
        let existing = tabStack.arrangedSubviews.compactMap { $0 as? FGFileTabView }
        guard existing.count == tabs.count else {
            rebuildTabBar()
            return
        }
        for (index, tab) in tabs.enumerated() {
            let item = existing[index]
            item.tabIndex = index
            item.onSelect = { [weak self] in self?.activateTab(index) }
            item.onClose = { [weak self] in self?.closeTab(index) }
            item.update(title: tabTitle(for: tab.url), accent: paneAccent, active: index == activeTabIndex)
        }
    }

    @objc func addTab() {
        ensureTabs()
        tabs[activeTabIndex].url = currentURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        tabs.insert(PaneTab(url: home), at: activeTabIndex + 1)
        activeTabIndex += 1
        show(directory: home, direction: .fade)
    }

    private func activateTab(_ index: Int) {
        ensureTabs()
        guard tabs.indices.contains(index), index != activeTabIndex else { return }
        let direction: FGNavDirection = index > activeTabIndex ? .forward : .backward
        tabs[activeTabIndex].url = currentURL
        activeTabIndex = index
        show(directory: tabs[index].url, direction: direction)
    }

    @objc func closeActiveTab() { closeTab(activeTabIndex) }

    private func closeTab(_ index: Int) {
        ensureTabs()
        guard tabs.count > 1, tabs.indices.contains(index) else { NSSound.beep(); return }
        tabs.remove(at: index)
        if index < activeTabIndex {
            activeTabIndex -= 1
        } else if index == activeTabIndex {
            activeTabIndex = min(index, tabs.count - 1)
            show(directory: tabs[activeTabIndex].url, direction: .fade)
            return
        }
        rebuildTabBar()
        persistTabs()
    }

    private func moveTab(from: Int, to rawTarget: Int) {
        ensureTabs()
        guard tabs.indices.contains(from) else { return }
        var target = rawTarget
        if target > from { target -= 1 }
        target = min(max(target, 0), tabs.count - 1)
        guard target != from else { return }
        let moved = tabs.remove(at: from)
        tabs.insert(moved, at: target)
        if activeTabIndex == from {
            activeTabIndex = target
        } else if from < activeTabIndex && target >= activeTabIndex {
            activeTabIndex -= 1
        } else if from > activeTabIndex && target <= activeTabIndex {
            activeTabIndex += 1
        }
        rebuildTabBar()
        persistTabs()
    }

    func setNavigation(canGoBack: Bool, canGoForward: Bool) {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
    }

    func setShowHidden(_ hidden: Bool) {
        showHidden = hidden
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    func openRow(_ index: Int) {
        activate(row: index)
    }

    private var selectedIndexes: IndexSet {
        switch viewMode {
        case .list: return table.selectedRowIndexes
        case .icons: return iconView.selectedRowIndexes
        case .columns: return columnView.selectedIndexes
        }
    }

    var selectedFileItems: [FileItem] { selectedItems }

    private var selectedItems: [FileItem] {
        let indexes = selectedIndexes
        return indexes.compactMap { visibleItems.indices.contains($0) ? visibleItems[$0] : nil }
    }

    // MARK: - 锁定

    /// 锁定的项目禁止删除 / 改名 / 移动。系统层面用「用户不可变」标志拦一层，
    /// 这里再补一层提示，避免用户只看到一句「操作不被允许」。
    private func confirmUnlocked(_ items: [FileItem], action: String) -> Bool {
        let locked = items.filter { $0.isLocked || FileLock.isLocked($0.url) }
        guard !locked.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = locked.count == 1 ? "「\(locked[0].name)」已锁定" : "\(locked.count) 个项目已锁定"
        alert.informativeText = "已锁定的项目不能\(action)。先解锁再继续？"
        alert.addButton(withTitle: "解锁并继续")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        var failures: [String] = []
        for item in locked {
            if let reason = FileLock.setLocked(false, for: item.url) {
                failures.append("\(item.name)：\(reason)")
            }
        }
        if !failures.isEmpty {
            let error = NSAlert()
            error.alertStyle = .warning
            error.messageText = "部分项目解锁失败"
            error.informativeText = failures.joined(separator: "\n")
            error.runModal()
            return false
        }
        return true
    }

    var selectionLockState: (hasLocked: Bool, hasUnlocked: Bool) {
        let items = selectedItems
        return (items.contains { $0.isLocked }, items.contains { !$0.isLocked })
    }

    @objc func lockSelection() { applyLock(true) }
    @objc func unlockSelection() { applyLock(false) }

    /// 右键菜单里只放一个入口：全锁着就解锁，否则锁定。
    @objc func toggleLockSelection() {
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        applyLock(!items.allSatisfy { $0.isLocked })
    }

    private func applyLock(_ locked: Bool) {
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        var changed = 0
        var failures: [String] = []
        for item in items {
            if let reason = FileLock.setLocked(locked, for: item.url) {
                failures.append("\(item.name)：\(reason)")
            } else {
                changed += 1
            }
        }
        reloadItems(selecting: selectionURLs(), notifySelection: true)
        countLabel.stringValue = locked ? "已锁定 \(changed) 项" : "已解锁 \(changed) 项"
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = locked ? "部分项目无法锁定" : "部分项目无法解锁"
            alert.informativeText = failures.joined(separator: "\n")
            alert.runModal()
        }
    }

    func selectRow(_ index: Int) {        guard visibleItems.indices.contains(index) else { return }
        applySelection(IndexSet(integer: index), scroll: true)
        updateStatus()
        notifyCurrentSelection()
    }

    func selectSibling(offset: Int) {
        guard !visibleItems.isEmpty else { return }
        let current = selectedIndexes.first ?? 0
        var target = current + offset
        if target < 0 { target = 0 }
        if target >= visibleItems.count { target = visibleItems.count - 1 }
        applySelection(IndexSet(integer: target), scroll: true)
        notifyCurrentSelection()
    }

    private func selectionURLs() -> [URL] {
        selectedItems.map(\.url)
    }

    private var activeBrowser: NSView {
        switch viewMode {
        case .list: return table
        case .icons: return iconView
        case .columns: return columnView
        }
    }

    private func applySelection(_ indexes: IndexSet, scroll: Bool = false) {
        suppressSelectionNotification = true
        switch viewMode {
        case .list:
            table.selectRowIndexes(indexes, byExtendingSelection: false)
        case .icons:
            iconView.selectRowIndexes(indexes, byExtendingSelection: false)
        case .columns:
            let urls = indexes.compactMap { visibleItems.indices.contains($0) ? visibleItems[$0].url : nil }
            columnView.setSelectedURLs(urls)
        }
        if scroll, let first = indexes.first {
            switch viewMode {
            case .list: table.scrollRowToVisible(first)
            case .icons: iconView.scrollRowToVisible(first)
            case .columns: columnView.selectRow(first)
            }
        }
        suppressSelectionNotification = false
        updateStatus()
        updateEmptyState()
    }

    private static func filteredByType(_ items: [FileItem], index: Int) -> [FileItem] {
        guard index > 0 else { return items }
        let calendar = Calendar.current
        let now = Date()
        return items.filter { item in
            switch index {
            case 1: return item.isDirectory
            case 2: return item.isImage
            case 3: return item.isVideo
            case 4: return item.isAudio
            case 5: return item.isText || item.isPDF
            case 6: return ["zip", "tar", "gz", "bz2", "xz", "7z", "rar"].contains(item.url.pathExtension.lowercased())
            case 7:
                guard let date = item.modified else { return false }
                return calendar.isDateInToday(date)
            case 8:
                guard let date = item.modified else { return false }
                return calendar.dateInterval(of: .day, for: now).map { date >= $0.start - 6 * 86400 } ?? false
            case 9: return item.size > 100 * 1024 * 1024
            default: return true
            }
        }
    }

    /// 把「要选中的路径」换成列表下标。先做纯字符串比对（不碰磁盘）；
    /// 只有一条都没对上时才按同名候选解析一次符号链接兜底，避免给整个列表逐项 stat。
    private static func matchingIndexes(for urls: [URL], in items: [FileItem]) -> IndexSet {
        guard !urls.isEmpty else { return IndexSet() }
        let targets = Set(urls.map { $0.standardizedFileURL.path })
        var indexes = IndexSet()
        for (offset, item) in items.enumerated() where targets.contains(item.url.standardizedFileURL.path) {
            indexes.insert(offset)
        }
        guard indexes.isEmpty else { return indexes }
        var resolvedTargets = Set<String>()
        for url in urls { resolvedTargets.insert(url.resolvingSymlinksInPath().standardizedFileURL.path) }
        let names = Set(urls.map { $0.lastPathComponent })
        for (offset, item) in items.enumerated() where names.contains(item.name) {
            if resolvedTargets.contains(item.url.resolvingSymlinksInPath().standardizedFileURL.path) {
                indexes.insert(offset)
            }
        }
        return indexes
    }

    @objc private func filterChanged() {
        reloadItems(selecting: nil, notifySelection: true)
    }

    /// 目录加载全部放到后台队列：主线程只负责把结果贴上来。
    /// 以前在大目录里「点一下卡半拍」就是主线程同步列目录 + 逐项 stat + 顺带重建隐藏的分栏视图。
    private func reloadItems(selecting URLs: [URL]?, notifySelection: Bool, direction: FGNavDirection? = nil) {
        reloadGeneration += 1
        let generation = reloadGeneration
        let directory = currentURL
        let showHidden = self.showHidden
        let sortKey = self.sortKey
        let ascending = self.ascending
        let query = self.query
        let recursive = !query.isEmpty && searchRecursive
        let typeFilterIndex = filterPopup.indexOfSelectedItem

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let items: [FileItem]
            let error: Error?
            if recursive {
                items = FileScanner.listRecursive(directory: directory, showHidden: showHidden,
                                                  sort: sortKey, ascending: ascending, filter: query)
                error = nil
            } else {
                let result = FileScanner.listResult(directory: directory, showHidden: showHidden,
                                                    sort: sortKey, ascending: ascending, filter: query)
                items = result.items
                error = result.error
            }
            let filtered = FileListViewController.filteredByType(items, index: typeFilterIndex)
            let capacity = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity

            DispatchQueue.main.async {
                guard let self, self.reloadGeneration == generation else { return }
                self.visibleItems = filtered
                self.loadError = error
                self.capacityText = capacity.map {
                    "可用 " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? ""

                self.suppressSelectionNotification = true
                // 只刷新当前可见的浏览器；其他模式切过去时再按 visibleItems 重建。
                switch self.viewMode {
                case .list: self.table.reloadData(items: filtered)
                case .icons: self.iconView.reloadData(items: filtered)
                case .columns:
                    self.columnView.show(directory: directory, showHidden: showHidden, sort: sortKey,
                                         ascending: ascending, filter: query)
                }

                if let pending = self.pendingSelectURL {
                    let indexes = FileListViewController.matchingIndexes(for: [pending], in: filtered)
                    if !indexes.isEmpty {
                        self.pendingSelectURL = nil
                        self.applySelection(indexes, scroll: true)
                    } else {
                        self.applySelection(IndexSet())
                    }
                } else if let URLs {
                    let indexes = FileListViewController.matchingIndexes(for: URLs, in: filtered)
                    self.applySelection(indexes)
                } else {
                    self.applySelection(IndexSet())
                }
                self.suppressSelectionNotification = false
                self.updateStatus()
                self.updateEmptyState()
                if notifySelection { self.notifyCurrentSelection() }

                self.hasLoadedOnce = true
                if !self.loadCompletions.isEmpty {
                    let blocks = self.loadCompletions
                    self.loadCompletions.removeAll()
                    blocks.forEach { $0() }
                }
                if let direction {
                    fgPlayContentEntrance(self.activeBrowser, direction: direction)
                }
            }
        }
    }

    /// 首次目录加载完成后执行（已加载则立即执行）。
    func whenLoaded(_ block: @escaping () -> Void) {
        if hasLoadedOnce { block() } else { loadCompletions.append(block) }
    }

    /// 自检用：按当前视图模式把列表往下滚一点。
    func qaScrollBy(_ delta: CGFloat) {
        switch viewMode {
        case .list: table.qaScroll(by: delta)
        default: break
        }
    }

    func qaHoverAll(_ on: Bool) { table.qaHoverAll(on) }
    func qaHoverDebug() -> String { table.qaHoverDebug() }

    private func updateEmptyState() {
        emptyView.isHidden = !visibleItems.isEmpty
        guard visibleItems.isEmpty else { return }
        if let loadError {
            // 读不了 ≠ 空目录。以前这里统一说「这个文件夹是空的」，
            // 废纸篓这类受 TCC 保护的目录就会误导用户。
            emptyTitle.stringValue = "无法读取这个文件夹"
            emptyHint.stringValue = "系统拒绝了访问权限（\(loadError.localizedDescription)）。\n可在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」里允许 FileGent 后重试。"
            emptyIcon.image = FGTheme.symbol("lock.fill", size: 38)
            emptyAction.isHidden = false
            return
        }
        emptyAction.isHidden = true
        if !query.isEmpty {
            emptyTitle.stringValue = "没有匹配的项目"
            emptyHint.stringValue = "换个关键词试试"
            emptyIcon.image = FGTheme.symbol("magnifyingglass", size: 40)
        } else {
            emptyTitle.stringValue = "这个文件夹是空的"
            emptyHint.stringValue = "把文件拖到这里，或按 ⇧⌘N 新建文件夹"
            emptyIcon.image = FGTheme.symbol("folder.badge.questionmark", size: 40)
        }
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 窗格强调色：多窗格时每个窗格一种颜色，选中行、框选、顶部标识条都跟着变。
    var paneAccent: NSColor = FGTheme.accent {
        didSet { applyPaneAccent() }
    }
    private var isActivePane = false

    private func applyPaneAccent() {
        table.accentColor = paneAccent
        iconView.accentColor = paneAccent
        refreshActiveAppearance(animated: false)
        if tabBar.superview != nil { refreshTabBar() }
    }

    func setActivePane(_ active: Bool) {
        guard active != isActivePane else { return }
        isActivePane = active
        refreshActiveAppearance(animated: true)
    }

    private func refreshActiveAppearance(animated: Bool) {
        // 颜色只做「哪一格是当前格」的提示：细光条 + 头部极淡的向下渐变，
        // 不使用整块平涂，避免四个窗格并排时像四块色卡。
        activeBar.isHidden = false
        activeBar.colors = [paneAccent.withAlphaComponent(0.82), paneAccent]
        let applyAlpha: () -> Void = {
            self.activeBar.animator().alphaValue = self.isActivePane ? 1.0 : 0.68
            self.table.animator().alphaValue = self.isActivePane ? 1.0 : 0.92
            self.iconView.animator().alphaValue = self.isActivePane ? 1.0 : 0.92
        }
        if animated {
            fgAnimate(0.26, applyAlpha)
        } else {
            applyAlpha()
        }
        pathBar.alphaValue = isActivePane ? 1.0 : 0.74
        let washAlpha: CGFloat
        if FGTheme.isLight {
            washAlpha = isActivePane ? 0.24 : 0.15
        } else {
            washAlpha = isActivePane ? 0.20 : 0.10
        }
        headerWash.startPoint = CGPoint(x: 0.5, y: 0.0)
        headerWash.endPoint = CGPoint(x: 0.5, y: 1.0)
        headerWash.setColors([
            NSColor.clear,
            paneAccent.withAlphaComponent(washAlpha),
            NSColor.clear
        ], animated: animated)
        // 光晕颜色跟着活动窗格平滑过渡，而不是硬闪一下。
        backdrop.setAccent(paneAccent, animated: animated)
    }

    var selectedURLs: [URL] { selectionURLs() }

    func refreshContents() {
        let selection = selectedURLs
        reloadItems(selecting: selection.isEmpty ? nil : selection, notifySelection: false)
    }

    func qaAcceptDrop(_ urls: [URL], operation: NSDragOperation) {
        importDropped(urls, operation: operation)
    }

    func selectURL(_ url: URL) {
        let indexes = FileListViewController.matchingIndexes(for: [url], in: visibleItems)
        guard let index = indexes.first else {
            // 目录可能还在后台加载：记下来，结果回来后自动补选。
            pendingSelectURL = url
            return
        }
        pendingSelectURL = nil
        applySelection(IndexSet(integer: index), scroll: true)
        notifyCurrentSelection()
    }

    private func updateStatus() {
        if transferActive { return }
        let selected = selectedIndexes.count
        let count = visibleItems.count
        countLabel.stringValue = selected > 0 ? "\(count) 个项目 · 已选 \(selected) 项" : "\(count) 个项目"
        // 容量在后台随目录加载一起算好，这里不再每次选一下就读一次卷属性（那是一次磁盘查询）。
        if capacityLabel.stringValue != capacityText { capacityLabel.stringValue = capacityText }
    }

    private func notifyCurrentSelection() {
        delegate?.fileList(self, didSelect: selectedItems, siblings: visibleItems, directory: currentURL)
    }

    private func selectRows(_ indexes: [Int]) {
        applySelection(IndexSet(indexes))
        notifyCurrentSelection()
    }

    func qaBatchRename() {
        let plans = visibleItems.enumerated().map { index, item -> (URL, String) in
            let ns = item.name as NSString
            let ext = ns.pathExtension
            let newBase = String(format: "Batch_%02d", index + 1)
            let name = ext.isEmpty ? newBase : "\(newBase).\(ext)"
            return (item.url, name)
        }
        _ = applyBatchRenames(plans)
    }

    func selectAllForQA() {
        guard !visibleItems.isEmpty else { return }
        applySelection(IndexSet(integersIn: 0..<visibleItems.count))
        notifyCurrentSelection()
    }

    func qaUndo() { fileUndo.undo() }

    func qaCreateEmptyFile(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.contains("/") else { return }
        let destination = uniqueDestination(for: clean, in: currentURL, isDirectory: false)
        guard FileManager.default.createFile(atPath: destination.path, contents: Data(), attributes: nil) else { return }
        registerUndo("新建空文件") { [url = destination] target in target.undoTrash([url]) }
        reloadItems(selecting: [destination], notifySelection: true)
    }

    func qaDuplicateFirst() {
        guard !visibleItems.isEmpty else { return }
        selectRows([0])
        duplicateSelection()
    }

    func qaCompressFirst() {
        guard !visibleItems.isEmpty else { return }
        selectRows([0])
        compressSelection()
    }

    func qaDecompressFirst() {
        guard let index = visibleItems.firstIndex(where: { $0.url.pathExtension.lowercased() == "zip" }) else { return }
        selectRows([index])
        decompressSelection()
    }

    func qaShowInfoFirst() {
        guard !visibleItems.isEmpty else { return }
        selectRows([0])
        showInfo()
    }

    func qaQuickLookFirst() {
        guard !visibleItems.isEmpty else { return }
        selectRows([0])
        quickLookSelection()
    }

    func qaMoveFirst(to directory: URL) {
        guard let item = visibleItems.first else { return }
        let destination = directory.appendingPathComponent(item.name)
        startTransfer([FileTransferCenter.Job(source: item.url, destination: destination, isMove: true)],
                      isMove: true)
    }

    func qaCancelTransfer() { cancelTransfer() }

    func qaSearch(_ text: String) {
        searchField.stringValue = text
        query = text
        searchRecursive = true
        searchScope.state = .on
        reloadItems(selecting: nil, notifySelection: true)
    }

    func qaConflictPaste() {
        guard !visibleItems.isEmpty else { return }
        applySelection(IndexSet(integer: 0))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.wilkins.filegent.qaconflict"))
        copySelection(cut: false, pasteboard: pasteboard)
        pasteClipboard(pasteboard: pasteboard)
    }

    func showBatchRenamePanel() {
        batchRenameSelection()
    }

    func qaCopyPasteFirst() {
        guard !visibleItems.isEmpty else { return }
        applySelection(IndexSet(integer: 0))
        qaAutoKeepBoth = true
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.wilkins.filegent.qa"))
        copySelection(cut: false, pasteboard: pasteboard)
        pasteClipboard(pasteboard: pasteboard)
        qaAutoKeepBoth = false
    }

    private func copySelection(cut: Bool, pasteboard: NSPasteboard = .general) {
        let urls = selectionURLs()
        guard !urls.isEmpty else { return }
        if cut, !confirmUnlocked(selectedItems, action: "剪切") { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        if cut {
            pasteboard.setString("1", forType: Self.cutType)
            cutURLs = urls
        } else {
            cutURLs = []
        }
        countLabel.stringValue = cut ? "已剪切 \(urls.count) 项" : "已拷贝 \(urls.count) 项"
    }

    private func pasteClipboard(pasteboard: NSPasteboard = .general) {
        let pasteboard = pasteboard
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return }
        guard !transferCenter.isRunning else {
            NSSound.beep()
            countLabel.stringValue = "已有传输正在进行"
            return
        }
        let isCut = pasteboard.string(forType: Self.cutType) != nil
        let fm = FileManager.default
        var jobs: [FileTransferCenter.Job] = []
        var applyAll: ConflictChoice?

        for source in urls {
            let standardized = source.standardizedFileURL
            if isCut && standardized.deletingLastPathComponent().standardizedFileURL == currentURL.standardizedFileURL {
                continue
            }
            let isDirectory = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            var destination = currentURL.appendingPathComponent(standardized.lastPathComponent)

            if fm.fileExists(atPath: destination.path) {
                switch promptConflict(name: standardized.lastPathComponent, applyAll: &applyAll) {
                case .skip:
                    continue
                case .replace:
                    try? fm.removeItem(at: destination)
                case .keepBoth:
                    destination = uniqueDestination(for: standardized.lastPathComponent, in: currentURL,
                                                    isDirectory: isDirectory)
                }
            }
            jobs.append(FileTransferCenter.Job(source: standardized, destination: destination, isMove: isCut))
        }

        guard !jobs.isEmpty else {
            updateStatus()
            return
        }
        if isCut {
            cutURLs = []
            pasteboard.clearContents()
        }
        startTransfer(jobs, isMove: isCut)
    }

    func focusList() {
        switch viewMode {
        case .list: view.window?.makeFirstResponder(table)
        case .icons: view.window?.makeFirstResponder(iconView)
        case .columns: columnView.focusList()
        }
    }

    // MARK: - 地址栏输入

    @objc func activatePathInput() {
        guard !pathEditing else { return }
        pathEditing = true
        pathInput.stringValue = (currentURL.path as NSString).abbreviatingWithTildeInPath
        pathInput.isHidden = false
        pathBar.isHidden = true
        view.window?.makeFirstResponder(pathInput)
        pathInput.selectText(nil)
    }

    private func endPathInput() {
        pathEditing = false
        pathInput.isHidden = true
        pathBar.isHidden = false
    }

    @objc private func commitPathInput() {
        let raw = pathInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { endPathInput(); return }
        var path = (raw as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = currentURL.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "找不到这个文件夹"
            alert.informativeText = raw
            alert.runModal()
            view.window?.makeFirstResponder(pathInput)
            return
        }
        endPathInput()
        delegate?.fileList(self, didActivate: FileItem(url: url))
    }

    func goParent() {
        let parent = currentURL.deletingLastPathComponent().standardizedFileURL
        guard parent.path != currentURL.standardizedFileURL.path else { return }
        delegate?.fileList(self, didActivate: FileItem(url: parent))
    }

    @objc private func jumpToSegment(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, !raw.isEmpty else { return }
        delegate?.fileList(self, didActivate: FileItem(url: URL(fileURLWithPath: raw)))
    }

    @objc private func goBack() { delegate?.fileListDidRequestBack(self) }
    @objc private func goForward() { delegate?.fileListDidRequestForward(self) }

    @objc private func searchScopeChanged() {
        searchRecursive = searchScope.state == .on
        reloadItems(selecting: nil, notifySelection: true)
    }

    @objc private func sortChanged() {
        sortKey = FileSortKey(rawValue: sortPopup.indexOfSelectedItem) ?? .name
        ascending = sortKey == .name
        syncSortControls()
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    @objc private func toggleDirection() {
        ascending.toggle()
        syncSortControls()
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    /// 列头点击 / 菜单 / 工具条三条入口最后都落到这里。
    private func applySort(_ key: FileSortKey, ascending: Bool) {
        sortKey = key
        self.ascending = ascending
        syncSortControls()
        reloadItems(selecting: selectionURLs(), notifySelection: false)
    }

    private func syncSortControls() {
        directionButton.image = FGTheme.symbol(ascending ? "arrow.up" : "arrow.down", size: 12)
        if sortPopup.numberOfItems > sortKey.rawValue {
            sortPopup.selectItem(at: sortKey.rawValue)
        }
        listHeader.update(sort: sortKey, ascending: ascending)
    }

    private func activate(row: Int) {
        guard visibleItems.indices.contains(row) else { return }
        activate(item: visibleItems[row])
    }

    private func activate(item: FileItem) {
        if item.isArchive {
            openArchive(item)
        } else if item.isBrowsableDirectory {
            delegate?.fileList(self, didActivate: item)
        } else if item.isVideo {
            delegate?.fileList(self, didRequestPlay: item, siblings: visibleItems, directory: currentURL)
        } else {
            delegate?.fileList(self, didActivate: item)
        }
    }

    func openSelected() {
        guard let item = selectedItems.first else { return }
        if item.isArchive {
            openArchive(item)
            return
        }
        if item.isBrowsableDirectory || !item.isVideo {
            delegate?.fileList(self, didActivate: item)
        } else {
            delegate?.fileList(self, didRequestPlay: item, siblings: visibleItems, directory: currentURL)
        }
    }

    private func openArchive(_ item: FileItem) {
        archiveWindow?.close()
        let controller = ArchiveBrowserWindowController(url: item.url)
        controller.onClose = { [weak self] in self?.archiveWindow = nil }
        archiveWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
    }

    // MARK: - 废纸篓管理

    private var trashURL: URL? {
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
    }

    var isTrashDirectory: Bool {
        guard let trashURL else { return false }
        return currentURL.standardizedFileURL.path == trashURL.standardizedFileURL.path
    }

    private let trashOriginsKey = "FileGentTrashOrigins"
    private func trashOrigins() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: trashOriginsKey) as? [String: String] ?? [:]
    }

    /// 从废纸篓还原：FileGent 自己移入的项目记着原路径，直接放回去；
    /// Finder 放进去的项目不知道原路径，就让用户选一个目标文件夹。
    func restoreSelectionFromTrash() {
        guard isTrashDirectory else { return }
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        let fm = FileManager.default
        var origins = trashOrigins()
        var failures: [String] = []
        var unknown: [FileItem] = []
        var fallback: URL?

        for item in items {
            let key = item.url.standardizedFileURL.path
            guard let original = origins[key],
                  fm.fileExists(atPath: (original as NSString).deletingLastPathComponent) else {
                unknown.append(item)
                continue
            }
            let directory = URL(fileURLWithPath: (original as NSString).deletingLastPathComponent, isDirectory: true)
            let destination = uniqueDestination(for: item.name, in: directory, isDirectory: item.isDirectory)
            do {
                try fm.moveItem(at: item.url, to: destination)
                origins.removeValue(forKey: key)
            } catch {
                failures.append("\(item.name)：\(error.localizedDescription)")
            }
        }
        if !unknown.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.prompt = "还原到这里"
            panel.message = "这些项目没有记录原位置，请选择还原目标"
            if panel.runModal() == .OK, let directory = panel.url {
                fallback = directory
                for item in unknown {
                    let destination = uniqueDestination(for: item.name, in: directory, isDirectory: item.isDirectory)
                    do {
                        try fm.moveItem(at: item.url, to: destination)
                        origins.removeValue(forKey: item.url.standardizedFileURL.path)
                    } catch {
                        failures.append("\(item.name)：\(error.localizedDescription)")
                    }
                }
            }
        }
        UserDefaults.standard.set(origins, forKey: trashOriginsKey)
        reloadItems(selecting: nil, notifySelection: true)
        countLabel.stringValue = fallback == nil && unknown.isEmpty
            ? "已还原 \(items.count - failures.count) 项" : "已还原到所选文件夹"
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "部分项目还原失败"
            alert.informativeText = failures.joined(separator: "\n")
            alert.runModal()
        }
    }

    @objc func emptyTrash() {
        guard isTrashDirectory else { return }
        let items = FileScanner.list(directory: currentURL, showHidden: true, sort: .name,
                                     ascending: true, filter: "")
        guard !items.isEmpty else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "清空废纸篓？"
        alert.informativeText = "将永久删除 \(items.count) 个项目，此操作不可撤销。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let fm = FileManager.default
        var failures: [String] = []
        for item in items {
            do { try fm.removeItem(at: item.url) }
            catch { failures.append("\(item.name)：\(error.localizedDescription)") }
        }
        var origins = trashOrigins()
        origins = origins.filter { fm.fileExists(atPath: $0.key) }
        UserDefaults.standard.set(origins, forKey: trashOriginsKey)
        reloadItems(selecting: nil, notifySelection: true)
        countLabel.stringValue = "已清空 \(items.count - failures.count) 项"
        if !failures.isEmpty {
            let error = NSAlert()
            error.alertStyle = .warning
            error.messageText = "部分项目无法删除"
            error.informativeText = failures.joined(separator: "\n")
            error.runModal()
        }
    }

    func trashSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        guard confirmUnlocked(items, action: "移到废纸篓") else { return }
        var failures: [String] = []
        var trashed: [(trashed: URL, original: URL)] = []
        for item in items {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &resulting)
                if let resulting = resulting as URL? {
                    trashed.append((resulting, item.url))
                }
            } catch {
                failures.append("\(item.name)：\(error.localizedDescription)")
            }
        }
        if !trashed.isEmpty {
            registerUndo("移到废纸篓") { [pairs = trashed] target in target.undoRestoreTrash(pairs) }
            // 记下原位置，「还原」时就能直接放回，不必再问用户目标文件夹。
            var origins = trashOrigins()
            for pair in trashed { origins[pair.trashed.standardizedFileURL.path] = pair.original.path }
            UserDefaults.standard.set(origins, forKey: trashOriginsKey)
        }
        reloadItems(selecting: nil, notifySelection: true)
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "部分项目无法移到废纸篓"
            alert.informativeText = failures.joined(separator: "\n")
            alert.runModal()
        }
    }

    @objc func createFolder() {
        let alert = NSAlert()
        alert.messageText = "新建文件夹"
        alert.informativeText = "位置：\((currentURL.path as NSString).abbreviatingWithTildeInPath)"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = "新建文件夹"
        field.font = FGTheme.font(12)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let destination = uniqueDestination(for: name, in: currentURL, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            registerUndo("新建文件夹") { [url = destination] target in target.undoTrash([url]) }
            reloadItems(selecting: [destination], notifySelection: true)
        } catch {
            presentError(error, title: "无法创建文件夹")
        }
    }

    @objc func createEmptyFile() {
        let alert = NSAlert()
        alert.messageText = "新建空文件"
        alert.informativeText = "位置：\((currentURL.path as NSString).abbreviatingWithTildeInPath)"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = "未命名.txt"
        field.font = FGTheme.font(12)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        let destination = uniqueDestination(for: name, in: currentURL, isDirectory: false)
        guard FileManager.default.createFile(atPath: destination.path, contents: Data(), attributes: nil) else {
            presentError(NSError(domain: "FileGent", code: 4,
                                 userInfo: [NSLocalizedDescriptionKey: "无法创建文件"]), title: "无法创建文件")
            return
        }
        registerUndo("新建空文件") { [url = destination] target in target.undoTrash([url]) }
        reloadItems(selecting: [destination], notifySelection: true)
    }

    @objc func duplicateSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        var jobs: [FileTransferCenter.Job] = []
        for item in items {
            let ns = item.name as NSString
            let ext = item.isDirectory ? "" : ns.pathExtension
            let base = item.isDirectory || ext.isEmpty ? item.name : ns.deletingPathExtension
            let copyName = ext.isEmpty ? "\(base) 副本" : "\(base) 副本.\(ext)"
            let destination = uniqueDestination(for: copyName, in: currentURL, isDirectory: item.isDirectory)
            jobs.append(FileTransferCenter.Job(source: item.url, destination: destination, isMove: false))
        }
        startTransfer(jobs, isMove: false)
    }

    @objc func moveSelectionTo() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        guard confirmUnlocked(items, action: "移动") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "移动"
        panel.message = "选择要移动到的文件夹"
        panel.directoryURL = currentURL
        guard panel.runModal() == .OK, let targetDirectory = panel.url?.standardizedFileURL else { return }

        let destinationPath = targetDirectory.path
        let currentPath = currentURL.standardizedFileURL.path
        guard destinationPath != currentPath else { return }
        var jobs: [FileTransferCenter.Job] = []
        var applyAll: ConflictChoice?
        for item in items {
            let sourcePath = item.url.standardizedFileURL.path
            if destinationPath == sourcePath || destinationPath.hasPrefix(sourcePath + "/") { continue }
            var destination = targetDirectory.appendingPathComponent(item.name)
            if FileManager.default.fileExists(atPath: destination.path) {
                switch promptConflict(name: item.name, applyAll: &applyAll) {
                case .skip: continue
                case .replace: try? FileManager.default.removeItem(at: destination)
                case .keepBoth:
                    destination = uniqueDestination(for: item.name, in: targetDirectory, isDirectory: item.isDirectory)
                }
            }
            jobs.append(FileTransferCenter.Job(source: item.url, destination: destination, isMove: true))
        }
        guard !jobs.isEmpty else { return }
        startTransfer(jobs, isMove: true)
    }

    @objc func compressSelection() {
        guard !archiveRunning else { NSSound.beep(); return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        let archiveName: String
        if items.count == 1 {
            let ns = items[0].name as NSString
            let base = items[0].isDirectory || ns.pathExtension.isEmpty ? items[0].name : ns.deletingPathExtension
            archiveName = "\(base).zip"
        } else {
            archiveName = "归档.zip"
        }
        let destination = uniqueDestination(for: archiveName, in: currentURL, isDirectory: false)
        archiveRunning = true
        countLabel.stringValue = "正在压缩 \(archiveName)…"
        capacityLabel.isHidden = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-r", "-q", destination.path] + items.map { "./\($0.name)" }
        process.currentDirectoryURL = currentURL
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.archiveRunning = false
                self.archiveProcess = nil
                self.capacityLabel.isHidden = false
                if proc.terminationStatus == 0 {
                    self.registerUndo("压缩") { [url = destination] target in target.undoTrash([url]) }
                    self.reloadItems(selecting: [destination], notifySelection: true)
                } else {
                    try? FileManager.default.removeItem(at: destination)
                    self.updateStatus()
                    self.presentError(NSError(domain: "FileGent", code: 5,
                                             userInfo: [NSLocalizedDescriptionKey: "zip 退出码 \(proc.terminationStatus)"]),
                                      title: "压缩失败")
                }
            }
        }
        do {
            try process.run()
            archiveProcess = process
        } catch {
            archiveRunning = false
            capacityLabel.isHidden = false
            presentError(error, title: "无法启动压缩")
        }
    }

    @objc func decompressSelection() {
        guard !archiveRunning else { NSSound.beep(); return }
        guard selectedItems.count == 1, let item = selectedItems.first,
              !item.isDirectory, item.url.pathExtension.lowercased() == "zip" else { return }
        let ns = item.name as NSString
        let base = ns.deletingPathExtension
        let target = uniqueDestination(for: base, in: currentURL, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } catch {
            presentError(error, title: "无法创建解压目录")
            return
        }
        archiveRunning = true
        countLabel.stringValue = "正在解压 \(item.name)…"
        capacityLabel.isHidden = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", item.url.path, target.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.archiveRunning = false
                self.archiveProcess = nil
                self.capacityLabel.isHidden = false
                if proc.terminationStatus == 0 {
                    self.registerUndo("解压") { [url = target] target in target.undoTrash([url]) }
                    self.reloadItems(selecting: [target], notifySelection: true)
                } else {
                    try? FileManager.default.removeItem(at: target)
                    self.updateStatus()
                    self.presentError(NSError(domain: "FileGent", code: 6,
                                             userInfo: [NSLocalizedDescriptionKey: "ditto 退出码 \(proc.terminationStatus)"]),
                                      title: "解压失败")
                }
            }
        }
        do {
            try process.run()
            archiveProcess = process
        } catch {
            archiveRunning = false
            capacityLabel.isHidden = false
            try? FileManager.default.removeItem(at: target)
            presentError(error, title: "无法启动解压")
        }
    }

    @objc func showInfo() {
        let items = selectedItems
        let targetItems = items.isEmpty ? [FileItem(url: currentURL)] : items
        let controller = FileInfoWindowController(items: targetItems, directory: currentURL)
        controller.onClose = { [weak self] in self?.infoWindow = nil }
        infoWindow = controller
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
        fgPresentWindow(controller.window)
    }

    @objc func quickLookSelection() {
        guard !selectedItems.isEmpty else { NSSound.beep(); return }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func renameSelection() {
        guard selectedItems.count == 1, let item = selectedItems.first else { return }
        guard confirmUnlocked([item], action: "重命名") else { return }
        let alert = NSAlert()
        alert.messageText = "重命名"
        alert.informativeText = item.name
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = item.name
        field.font = FGTheme.font(12)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != item.name else { return }
        let destination = currentURL.appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: item.url, to: destination)
            registerUndo("重命名") { [pairs = [(destination, item.url)]] target in target.undoMoves(pairs) }
            reloadItems(selecting: [destination], notifySelection: true)
        } catch {
            presentError(error, title: "无法重命名")
        }
    }

    private func revealSelection() {
        let urls = selectionURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func copyPath() {
        let urls = selectionURLs()
        guard let first = urls.first else { return }
        let text = urls.count == 1 ? first.path : urls.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func playSelection() {
        guard let item = selectedItems.first, item.isVideo else { return }
        delegate?.fileList(self, didRequestPlay: item, siblings: visibleItems, directory: currentURL)
    }

    private enum ConflictChoice { case replace, keepBoth, skip }

    private func promptConflict(name: String, applyAll: inout ConflictChoice?) -> ConflictChoice {
        if qaAutoKeepBoth { return .keepBoth }
        if let applyAll { return applyAll }
        let alert = NSAlert()
        alert.messageText = "“\(name)”已存在"
        alert.informativeText = "目标位置已有同名项目，请选择处理方式。"
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "跳过")
        let remember = NSButton(checkboxWithTitle: "后续冲突都这样处理", target: nil, action: nil)
        remember.font = FGTheme.font(10.5)
        alert.accessoryView = remember
        let response = alert.runModal()
        let choice: ConflictChoice
        switch response {
        case .alertFirstButtonReturn: choice = .replace
        case .alertSecondButtonReturn: choice = .keepBoth
        default: choice = .skip
        }
        if remember.state == .on { applyAll = choice }
        return choice
    }

    private func registerUndo(_ name: String, _ block: @escaping (FileListViewController) -> Void) {
        fileUndo.registerUndo(withTarget: self) { target in
            block(target)
        }
        fileUndo.setActionName(name)
    }

    private func undoMoves(_ pairs: [(from: URL, to: URL)]) {
        let fm = FileManager.default
        for pair in pairs {
            guard fm.fileExists(atPath: pair.from.path) else { continue }
            let target = fm.fileExists(atPath: pair.to.path)
                ? uniqueDestination(for: pair.to.lastPathComponent, in: pair.to.deletingLastPathComponent(),
                                    isDirectory: (try? pair.from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
                : pair.to
            try? fm.moveItem(at: pair.from, to: target)
        }
    }

    private func undoTrash(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    private func undoRestoreTrash(_ pairs: [(trashed: URL, original: URL)]) {
        let fm = FileManager.default
        for pair in pairs where fm.fileExists(atPath: pair.trashed.path) {
            let target = fm.fileExists(atPath: pair.original.path)
                ? uniqueDestination(for: pair.original.lastPathComponent, in: pair.original.deletingLastPathComponent(),
                                    isDirectory: (try? pair.trashed.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
                : pair.original
            try? fm.moveItem(at: pair.trashed, to: target)
        }
    }

    private func presentError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func uniqueDestination(for name: String, in directory: URL, isDirectory: Bool) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }

        let base = isDirectory ? name : (name as NSString).deletingPathExtension
        let ext = isDirectory ? "" : (name as NSString).pathExtension
        for index in 2...999 {
            let nextName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970))")
    }

    private func handleDrop(_ urls: [URL], operation: NSDragOperation, sourcePaneID: String?) -> Bool {
        guard !urls.isEmpty else { return false }
        if let sourcePaneID, sourcePaneID == paneID {
            NSSound.beep()
            return false
        }
        importDropped(urls, operation: operation)
        return true
    }

    private func importDropped(_ urls: [URL], operation: NSDragOperation = .copy) {
        guard !transferCenter.isRunning else {
            NSSound.beep()
            return
        }
        let isMove = operation == .move
        let fm = FileManager.default
        var jobs: [FileTransferCenter.Job] = []
        var applyAll: ConflictChoice?
        for source in urls {
            let sourceURL = source.standardizedFileURL
            guard sourceURL != currentURL.standardizedFileURL else { continue }
            let isDirectory = (try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            var destination = currentURL.appendingPathComponent(sourceURL.lastPathComponent)
            guard destination.standardizedFileURL != sourceURL else { continue }
            if isDirectory {
                let sourcePath = sourceURL.path
                guard !destination.standardizedFileURL.path.hasPrefix(sourcePath + "/") else { continue }
            }
            if fm.fileExists(atPath: destination.path) {
                switch promptConflict(name: sourceURL.lastPathComponent, applyAll: &applyAll) {
                case .skip: continue
                case .replace: try? fm.removeItem(at: destination)
                case .keepBoth:
                    destination = uniqueDestination(for: sourceURL.lastPathComponent, in: currentURL,
                                                    isDirectory: isDirectory)
                }
            }
            jobs.append(FileTransferCenter.Job(source: sourceURL, destination: destination, isMove: isMove))
        }
        if !jobs.isEmpty {
            startTransfer(jobs, isMove: isMove)
        }
    }

    private func startTransfer(_ jobs: [FileTransferCenter.Job], isMove: Bool) {
        guard !jobs.isEmpty else { return }
        transferActive = true
        transferIsMove = isMove
        transferDestinations = []
        transferPairs = []
        transferProgress.doubleValue = 0
        transferProgress.isHidden = false
        cancelTransferButton.isHidden = false
        cancelTransferButton.isEnabled = true
        pauseTransferButton.isHidden = false
        pauseTransferButton.isEnabled = true
        pauseTransferButton.title = "暂停"
        transferSpeedPopup.isHidden = false
        transferSpeedPopup.isEnabled = true
        transferCenter.setSpeedLimit(selectedSpeedLimit)
        capacityLabel.isHidden = true
        let verb = isMove ? "移动中" : "复制中"
        countLabel.stringValue = "\(verb) 准备…"

        transferCenter.onProgress = { [weak self] snapshot in
            guard let self, self.transferActive else { return }
            self.transferProgress.doubleValue = (Double(snapshot.index) + snapshot.fraction) / Double(max(1, snapshot.count))
            let percent = Int(snapshot.fraction * 100)
            let size = ByteCountFormatter.string(fromByteCount: snapshot.bytesDone, countStyle: .file)
            self.countLabel.stringValue = "\(verb) \(snapshot.index + 1)/\(snapshot.count) · \(percent)% · \(size) · \(snapshot.name)"
        }
        transferCenter.onJobCompleted = { [weak self] job in
            guard let self else { return }
            self.transferDestinations.append(job.destination)
            self.transferPairs.append((job.destination, job.source))
            self.reloadItems(selecting: [job.destination], notifySelection: true)
        }
        transferCenter.onFinished = { [weak self] errors, cancelled in
            guard let self else { return }
            let destinations = self.transferDestinations
            let pairs = self.transferPairs
            let moved = self.transferIsMove
            self.transferActive = false
            self.transferProgress.isHidden = true
            self.cancelTransferButton.isHidden = true
            self.pauseTransferButton.isHidden = true
            self.transferSpeedPopup.isHidden = true
            self.capacityLabel.isHidden = false
            if !destinations.isEmpty {
                if moved {
                    self.registerUndo("移动") { [pairs] target in target.undoMoves(pairs) }
                } else {
                    self.registerUndo("拷贝") { [destinations] target in target.undoTrash(destinations) }
                }
            }
            self.reloadItems(selecting: destinations.isEmpty ? nil : destinations, notifySelection: true)
            self.onDirectoryMayHaveChanged?()
            if cancelled {
                self.countLabel.stringValue = "已取消传输 · 保留已完成的 \(destinations.count) 项"
            }
            if !errors.isEmpty {
                self.presentError(NSError(domain: "FileGent", code: 3,
                                          userInfo: [NSLocalizedDescriptionKey: errors.joined(separator: "\n")]),
                                  title: "部分项目传输失败")
            }
        }
        transferCenter.enqueue(jobs)
    }

    @objc private func cancelTransfer() {
        guard transferActive else { return }
        transferCenter.cancel()
        transferCenter.resume()
        cancelTransferButton.isEnabled = false
        pauseTransferButton.isEnabled = false
        countLabel.stringValue = "正在取消传输…"
    }

    private var selectedSpeedLimit: Int64 {
        switch transferSpeedPopup.indexOfSelectedItem {
        case 1: return 1_000_000
        case 2: return 5_000_000
        case 3: return 10_000_000
        case 4: return 30_000_000
        default: return 0
        }
    }

    @objc private func toggleTransferPause() {
        guard transferActive else { return }
        if transferCenter.isPaused {
            transferCenter.resume()
            pauseTransferButton.title = "暂停"
        } else {
            transferCenter.pause()
            pauseTransferButton.title = "继续"
            countLabel.stringValue = "已暂停传输"
        }
    }

    func qaSetTransferSpeed(_ index: Int) {
        transferSpeedPopup.selectItem(at: max(0, min(index, transferSpeedPopup.numberOfItems - 1)))
        transferCenter.setSpeedLimit(selectedSpeedLimit)
        UserDefaults.standard.set(selectedSpeedLimit, forKey: "filegent.transfer.speed")
    }

    func qaToggleTransferPause() { toggleTransferPause() }

    @objc private func transferSpeedChanged() {
        guard transferActive else { return }
        transferCenter.setSpeedLimit(selectedSpeedLimit)
    }

    @objc private func viewModeChanged() {
        setViewMode(ViewMode(rawValue: viewSwitch.selectedSegment) ?? .list)
    }

    @objc func toggleMarqueeMode() {
        guard viewMode != .columns else { return }
        setMarqueeMode(!table.marqueeMode)
    }

    /// 框选是临时模式：开启后底栏按钮高亮，完成一次选择 / 按 Esc 自动收起。
    private func setMarqueeMode(_ active: Bool) {
        if active, viewMode == .columns {
            setMarqueeMode(false)
            return
        }
        table.marqueeMode = active
        iconView.marqueeMode = active
        marqueeButton.title = active ? "框选中" : "框选"
        marqueeButton.contentTintColor = active ? FGTheme.accent : FGTheme.textDim
        marqueeButton.layer?.backgroundColor = active
            ? FGTheme.accent.withAlphaComponent(0.13).cgColor
            : NSColor.clear.cgColor
        if active, viewMode != .columns {
            let target: NSView = viewMode == .icons ? iconView : table
            // 菜单快捷键触发时菜单还在 tracking，立即改第一响应者可能失败；
            // 等这次事件结束后再聚焦，保证紧接着的拖拽落在列表 / 图标视图上。
            DispatchQueue.main.async { [weak self, weak target] in
                guard let self, let target, self.table.marqueeMode || self.iconView.marqueeMode else { return }
                self.view.window?.makeFirstResponder(target)
            }
        }
    }

    private func endMarqueeMode() {
        setMarqueeMode(false)
    }

    var currentViewMode: ViewMode { viewMode }

    func setViewMode(_ mode: ViewMode) {
        let preserved = selectedIndexes
        let changed = mode != viewMode
        viewMode = mode
        // 隐藏的浏览器平时不跟着刷新，切过去时按当前 visibleItems 补建一次。
        switch mode {
        case .list: table.reloadData(items: visibleItems)
        case .icons: iconView.reloadData(items: visibleItems)
        case .columns:
            columnView.show(directory: currentURL, showHidden: showHidden, sort: sortKey,
                            ascending: ascending, filter: query)
        }
        viewSwitch.selectedSegment = mode.rawValue
        if mode == .columns { setMarqueeMode(false) }
        marqueeButton.isHidden = mode == .columns
        table.isHidden = mode != .list
        iconView.isHidden = mode != .icons
        columnView.isHidden = mode != .columns
        listHeader.isHidden = mode != .list
        listHeaderHeight.constant = mode == .list ? FGFileColumns.headerHeight : 0
        applySelection(preserved)
        updateStatus()
        notifyCurrentSelection()
        focusList()
        if changed {
            fgPlayContentEntrance(activeBrowser, direction: .fade, duration: 0.2)
        }
    }

    func qaRegexRename() {
        guard !selectedItems.isEmpty else { return }
        let panel = BatchRenameViewController(items: selectedItems, directory: currentURL)
        panel.loadViewIfNeeded()
        panel.qaSetRegexRules(find: "IMG_(\\d+)", replace: "photo_$1")
        panel.onApply = { [weak self, weak panel] plans in
            guard let self else { return false }
            let ok = self.applyBatchRenames(plans)
            if ok, let panel { self.dismiss(panel) }
            return ok
        }
        panel.onCancel = { }
        presentAsSheet(panel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak panel] in panel?.qaApply() }
    }

    func qaAdvancedRename() {
        guard !selectedItems.isEmpty else { return }
        let panel = BatchRenameViewController(items: selectedItems, directory: currentURL)
        panel.loadViewIfNeeded()
        panel.qaSetRules(template: "{mtime}_{n}_{ext}", caseIndex: 1, extIndex: 1)
        panel.onApply = { [weak self, weak panel] plans in
            guard let self else { return false }
            let ok = self.applyBatchRenames(plans)
            if ok, let panel { self.dismiss(panel) }
            return ok
        }
        panel.onCancel = { }
        presentAsSheet(panel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak panel] in panel?.qaApply() }
    }

    func batchRenameSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        guard confirmUnlocked(items, action: "批量改名") else { return }
        let panel = BatchRenameViewController(items: items, directory: currentURL)
        panel.onApply = { [weak self, weak panel] plans in
            guard let self else { return false }
            let ok = self.applyBatchRenames(plans)
            if ok, let panel { self.dismiss(panel) }
            return ok
        }
        panel.onCancel = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.dismiss(panel)
        }
        presentAsSheet(panel)
    }

    private func applyBatchRenames(_ plans: [(URL, String)]) -> Bool {
        guard !plans.isEmpty else { return false }
        let fm = FileManager.default
        let sourcePaths = Set(plans.map { $0.0.resolvingSymlinksInPath().standardizedFileURL.path })
        var targetPaths = Set<String>()
        var targets: [(URL, URL)] = []

        for (source, newName) in plans {
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
                presentError(NSError(domain: "FileGent", code: 2,
                                     userInfo: [NSLocalizedDescriptionKey: "名称不能为空，也不能包含 /"]),
                             title: "名称无效")
                return false
            }
            let destination = currentURL.appendingPathComponent(trimmed)
            let standardized = destination.resolvingSymlinksInPath().standardizedFileURL.path
            if targetPaths.contains(standardized) {
                presentError(NSError(domain: "FileGent", code: 2,
                                     userInfo: [NSLocalizedDescriptionKey: "批量名称重复：\(trimmed)"]),
                             title: "无法批量重命名")
                return false
            }
            targetPaths.insert(standardized)
            if fm.fileExists(atPath: destination.path) && !sourcePaths.contains(standardized) {
                presentError(NSError(domain: "FileGent", code: 2,
                                     userInfo: [NSLocalizedDescriptionKey: "目标已存在：\(trimmed)"]),
                             title: "无法批量重命名")
                return false
            }
            targets.append((source, destination))
        }

        // 两段式改名：先全部移到临时名，避免 A↔B 互换时相互覆盖。
        var staged: [(temp: URL, target: URL, original: URL)] = []
        do {
            for entry in targets {
                let temp = currentURL.appendingPathComponent(".filegent-rn-\(UUID().uuidString)")
                try fm.moveItem(at: entry.0, to: temp)
                staged.append((temp, entry.1, entry.0))
            }
            for entry in staged {
                try fm.moveItem(at: entry.temp, to: entry.target)
            }
        } catch {
            for entry in staged.reversed() {
                if fm.fileExists(atPath: entry.target.path) {
                    try? fm.moveItem(at: entry.target, to: entry.original)
                } else if fm.fileExists(atPath: entry.temp.path) {
                    try? fm.moveItem(at: entry.temp, to: entry.original)
                }
            }
            presentError(error, title: "批量重命名失败，已尽量回滚")
            return false
        }

        registerUndo("批量重命名") { [pairs = targets.map { (from: $0.1, to: $0.0) }] target in
            target.undoMoves(pairs)
        }
        reloadItems(selecting: targets.map(\.1), notifySelection: true)
        return true
    }

    private func buildContextMenu() -> NSMenu {
        let selection = selectedItems
        let menu = NSMenu()
        menu.addItem(withTitle: "打开", action: #selector(ctxOpen), keyEquivalent: "")
        if selection.count == 1, selection[0].isArchive {
            menu.addItem(withTitle: "浏览压缩包", action: #selector(ctxBrowseArchive), keyEquivalent: "")
        }
        if selection.count == 1, selection[0].isBrowsableDirectory {
            menu.addItem(withTitle: "在新窗口中打开", action: #selector(ctxOpenNewWindow), keyEquivalent: "")
        }
        let playItem = menu.addItem(withTitle: "播放（选集）", action: #selector(ctxPlay), keyEquivalent: "")
        playItem.isHidden = !(selectionURLs().count == 1 && visibleItems.first(where: { $0.url == selectionURLs().first })?.isVideo ?? false)
        menu.addItem(.separator())
        menu.addItem(withTitle: "拷贝", action: #selector(ctxCopy), keyEquivalent: "c")
        menu.addItem(withTitle: "剪切", action: #selector(ctxCut), keyEquivalent: "x")
        let pasteItem = menu.addItem(withTitle: "粘贴", action: #selector(ctxPaste), keyEquivalent: "v")
        pasteItem.isEnabled = NSPasteboard.general.availableType(from: [.fileURL]) != nil
        menu.addItem(.separator())
        menu.addItem(withTitle: "快速预览", action: #selector(ctxQuickLook), keyEquivalent: "")
        menu.addItem(withTitle: "显示简介", action: #selector(ctxInfo), keyEquivalent: "")
        menu.addItem(withTitle: "创建副本", action: #selector(ctxDuplicate), keyEquivalent: "")
        menu.addItem(withTitle: "移动到…", action: #selector(ctxMoveTo), keyEquivalent: "")
        menu.addItem(withTitle: "压缩为 ZIP", action: #selector(ctxCompress), keyEquivalent: "")
        let decompress = menu.addItem(withTitle: "解压 ZIP", action: #selector(ctxDecompress), keyEquivalent: "")
        let onlyZip = selectedItems.count == 1 && selectedItems[0].url.pathExtension.lowercased() == "zip"
        decompress.isHidden = !onlyZip
        menu.addItem(.separator())
        menu.addItem(withTitle: "新建空文件", action: #selector(ctxNewFile), keyEquivalent: "")
        menu.addItem(withTitle: "在 Finder 中显示", action: #selector(ctxReveal), keyEquivalent: "")
        if let first = selectedItems.first, first.isBrowsableDirectory {
            menu.addItem(withTitle: "在终端中打开", action: #selector(ctxOpenTerminal), keyEquivalent: "")
        }
        menu.addItem(withTitle: "重命名", action: #selector(ctxRename), keyEquivalent: "")
        menu.addItem(withTitle: "批量 / 规则改名…", action: #selector(ctxBatchRename), keyEquivalent: "")
        menu.addItem(withTitle: "拷贝路径", action: #selector(ctxCopyPath), keyEquivalent: "")
        menu.addItem(.separator())
        let starred = !selection.isEmpty && selection.allSatisfy { FGMarks.isFavorite($0.url) }
        menu.addItem(withTitle: starred ? "取消星标" : "加星标（加入侧栏收藏）",
                     action: #selector(ctxToggleStar), keyEquivalent: "")
        let pinned = !selection.isEmpty && selection.allSatisfy { FGMarks.isPinned($0.url) }
        menu.addItem(withTitle: pinned ? "取消置顶" : "置顶到文件夹顶部",
                     action: #selector(ctxTogglePin), keyEquivalent: "")
        menu.addItem(.separator())
        let lockState = selectionLockState
        let lockItem = menu.addItem(withTitle: "锁定（防误删）", action: #selector(ctxLock), keyEquivalent: "")
        lockItem.isEnabled = lockState.hasUnlocked
        let unlockItem = menu.addItem(withTitle: "解除锁定", action: #selector(ctxUnlock), keyEquivalent: "")
        unlockItem.isEnabled = lockState.hasLocked
        menu.addItem(withTitle: "移到废纸篓", action: #selector(ctxTrash), keyEquivalent: "")
        if isTrashDirectory {
            menu.addItem(withTitle: "还原所选项目", action: #selector(ctxRestoreFromTrash), keyEquivalent: "")
            menu.addItem(withTitle: "清空废纸篓…", action: #selector(emptyTrash), keyEquivalent: "")
        }
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func ctxBrowseArchive() {
        guard let item = selectedItems.first, item.isArchive else { return }
        openArchive(item)
    }

    @objc private func ctxOpen() { openSelected() }
    @objc private func ctxOpenNewWindow() { openSelectionInNewWindow() }

    func openSelectionInNewWindow() {
        guard let item = selectedItems.first, item.isBrowsableDirectory else { NSSound.beep(); return }
        NotificationCenter.default.post(name: .fgOpenInNewWindow, object: item.url)
    }
    @objc private func ctxQuickLook() { quickLookSelection() }
    @objc private func ctxInfo() { showInfo() }
    @objc private func ctxDuplicate() { duplicateSelection() }
    @objc private func ctxMoveTo() { moveSelectionTo() }
    @objc private func ctxCompress() { compressSelection() }
    @objc private func ctxDecompress() { decompressSelection() }
    @objc private func ctxNewFile() { createEmptyFile() }
    @objc private func ctxCopy() { copySelection(cut: false) }
    @objc private func ctxCut() { copySelection(cut: true) }
    @objc private func ctxPaste() { pasteClipboard() }
    @objc private func ctxPlay() { playSelection() }
    @objc private func ctxOpenTerminal() {
        guard let item = selectedItems.first, item.isBrowsableDirectory else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", item.url.path]
        do { try process.run() } catch { NSSound.beep() }
    }

    @objc private func ctxReveal() { revealSelection() }
    @objc private func ctxRename() { renameSelection() }
    @objc private func ctxBatchRename() { batchRenameSelection() }
    @objc private func ctxCopyPath() { copyPath() }
    @objc private func ctxTrash() { trashSelection() }
    @objc private func ctxRestoreFromTrash() { restoreSelectionFromTrash() }
    @objc private func ctxLock() { lockSelection() }
    @objc private func ctxUnlock() { unlockSelection() }

    @objc private func ctxToggleStar() { toggleStarSelection() }
    @objc private func ctxTogglePin() { togglePinSelection() }

    func toggleStarSelection() {
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        let shouldAdd = !items.allSatisfy { FGMarks.isFavorite($0.url) }
        for item in items where FGMarks.isFavorite(item.url) != shouldAdd {
            FGMarks.toggleFavorite(item.url)
        }
        countLabel.stringValue = shouldAdd ? "已加星标 \(items.count) 项" : "已取消星标 \(items.count) 项"
    }

    func togglePinSelection() {
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        let shouldPin = !items.allSatisfy { FGMarks.isPinned($0.url) }
        for item in items where FGMarks.isPinned(item.url) != shouldPin {
            FGMarks.togglePinned(item.url)
        }
        countLabel.stringValue = shouldPin ? "已置顶 \(items.count) 项" : "已取消置顶 \(items.count) 项"
    }
}

extension FileListViewController: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === searchField else { return }
        query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        searchWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reloadItems(selecting: nil, notifySelection: true)
        }
        searchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === pathInput, commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endPathInput()
        return true
    }
}

extension FileListViewController: QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        selectedItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard selectedItems.indices.contains(index) else { return nil }
        return selectedItems[index].url as NSURL
    }
}

extension FileListViewController: QLPreviewPanelDelegate {}

extension NSPasteboard.PasteboardType {
    static let fgTabMove = NSPasteboard.PasteboardType("com.wilkins.filegent.tab-move")
}

/// 标签条的落点：拖到哪个标签的左右侧就插到哪个位置。
final class FGTabStackView: NSStackView {
    var onMoveTab: ((Int, Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fgTabMove])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func targetIndex(for sender: NSDraggingInfo) -> Int {
        let point = convert(sender.draggingLocation, from: nil)
        for (index, view) in arrangedSubviews.enumerated() where point.x < view.frame.midX {
            return index
        }
        return arrangedSubviews.count
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .move
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let raw = sender.draggingPasteboard.string(forType: .fgTabMove),
              let from = Int(raw) else { return false }
        onMoveTab?(from, targetIndex(for: sender))
        return true
    }
}

/// 单个标签页：名字 + 关闭按钮；点击切换，关闭按钮不触发切换，拖动可换位。
final class FGFileTabView: NSView, NSDraggingSource {
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var active = false
    private var accent = FGTheme.accent
    var tabIndex = 0
    private var mouseDownPoint: NSPoint?
    private var didDrag = false
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    init(title: String, accent: NSColor, active: Bool, index: Int) {
        tabIndex = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = FGTheme.font(11, active ? .semibold : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        closeButton.image = FGTheme.symbol("xmark", size: 7)
        closeButton.contentTintColor = FGTheme.textFaint
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.focusRingType = .none
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        let preferredWidth = widthAnchor.constraint(equalToConstant: 96)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidth,
            widthAnchor.constraint(greaterThanOrEqualToConstant: 74),
            heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -3),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 12),
            closeButton.heightAnchor.constraint(equalToConstant: 12)
        ])
        update(title: title, accent: accent, active: active)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String, accent: NSColor, active: Bool) {
        let wasActive = self.active
        self.active = active
        self.accent = accent
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        let font = FGTheme.font(11, active ? .semibold : .regular)
        if titleLabel.font != font { titleLabel.font = font }
        titleLabel.textColor = active ? FGTheme.text : FGTheme.textDim
        let bg = active ? accent.withAlphaComponent(0.18) : FGTheme.overlay(0.035)
        let border = (active ? accent.withAlphaComponent(0.42) : FGTheme.overlay(0.06)).cgColor
        // 激活态切换时底色 / 描边平滑过渡一下，不要硬切；同一状态刷新时直接给值，避免重复动画。
        if wasActive != active || !(layer?.borderColor == border) {
            fgTransitionBackground(layer, to: bg, duration: 0.20)
            if let layer {
                let anim = CABasicAnimation(keyPath: "borderColor")
                anim.fromValue = layer.borderColor
                anim.toValue = border
                anim.duration = fgReduceMotion ? 0 : 0.20
                anim.timingFunction = fgNativeTiming
                layer.borderColor = border
                if !fgReduceMotion { layer.add(anim, forKey: "borderColor") }
            }
        } else {
            layer?.backgroundColor = bg.cgColor
        }
        closeButton.contentTintColor = active ? FGTheme.textDim : FGTheme.textFaint
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !closeButton.isHidden, closeButton.frame.contains(local) { return closeButton }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseUp(with event: NSEvent) {
        if !didDrag { onSelect?() }
        mouseDownPoint = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        didDrag = true
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(String(tabIndex), forType: .fgTabMove)
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        draggingItem.setDraggingFrame(bounds, contents: dragImage())
        beginDraggingSession(with: [draggingItem], event: event, source: self)
        mouseDownPoint = nil
    }

    private func dragImage() -> NSImage {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return NSImage(size: bounds.size)
        }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    @objc private func closeClicked() { onClose?() }
}
