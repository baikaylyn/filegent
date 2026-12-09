import AppKit

/// 侧栏内部重排用：只有「侧栏自己拖出来的收藏行」才带这个类型，
/// 用它和「从文件列表 / Finder 拖进来的文件夹」区分开——
/// 前者在侧栏内落下是调整顺序，后者是加入收藏。
let fgSidebarFavoriteType = NSPasteboard.PasteboardType("com.wilkins.filegent.sidebar-favorite")

protocol SidebarDelegate: AnyObject {
    func sidebar(_ sidebar: SidebarViewController, didPick url: URL)
}

final class SidebarViewController: NSViewController {
    weak var delegate: SidebarDelegate?

    private struct Entry {
        let title: String
        let symbol: String
        let url: URL
        /// 磁盘卷才有的使用率（0~1），其它条目为 nil。
        var usage: Double? = nil
        var capacityDescription: String? = nil
        /// 最近使用条目不参与「当前目录」高亮推导，避免选中同级文件把父目录的选中抢走。
        var reflectable: Bool = true
    }

    private enum Row {
        case header(String, collapsed: Bool)
        case entry(Entry)
    }

    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private var rows: [Row] = []
    private var volumeObservers: [NSObjectProtocol] = []
    private let favoritesKey = FGMarks.favoritesKey
    private var reflectedURL: URL?
    private var preserveSelectionDepth = 0
    private var isRebuilding = false
    private var suppressSelection = false
    private let collapsedSectionsKey = "FileGentSidebarCollapsedSections"
    private var favoriteURLs: [URL] {
        (UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
            .map { URL(fileURLWithPath: $0) }
    }

    override func loadView() {
        // 侧栏与检查器用同一套材质玻璃，只是色调深浅不同。
        // 左右两块侧板用同一个主强调色，避免左边偏绿、右边偏紫像两套皮肤。
        view = FGGlassBackground(material: .underWindowBackground,
                                 tint: FGTheme.overlay(0.03),
                                 accent: FGTheme.accent)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHeader()
        buildTable()
        table.menuProvider = { [weak self] row in self?.sidebarMenu(for: row) }
        table.isFavoriteProvider = { [weak self] path in
            guard let self else { return false }
            return self.favoriteURLs.contains { $0.standardizedFileURL.path == path }
        }
        table.urlProvider = { [weak self] row in
            guard let self, self.rows.indices.contains(row),
                  case .entry(let entry) = self.rows[row], entry.url.isFileURL else { return nil }
            return entry.url
        }
        table.headerClickHandler = { [weak self] row in
            guard let self, self.rows.indices.contains(row),
                  case .header(let title, _) = self.rows[row] else { return false }
            self.toggleSection(title)
            return true
        }
        rebuildRows()
        observeVolumes()
        NotificationCenter.default.addObserver(self, selector: #selector(marksChanged),
                                               name: FGMarks.changedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recentChanged),
                                               name: RecentItemsStore.changedNotification, object: nil)
    }

    @objc private func marksChanged() {
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    @objc private func recentChanged() {
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    deinit {
        volumeObservers.forEach { NotificationCenter.default.removeObserver($0) }
        NotificationCenter.default.removeObserver(self, name: FGMarks.changedNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: RecentItemsStore.changedNotification, object: nil)
    }

    private func buildHeader() {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage ?? FGTheme.symbol("folder.fill", size: 26)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = FGTheme.label("FileGent", size: 16, weight: .semibold)
        title.attributedStringValue = NSAttributedString(string: "FileGent", attributes: [
            .font: FGTheme.font(16, .semibold),
            .foregroundColor: FGTheme.text,
            .kern: -0.2
        ])
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let subtitle = FGTheme.label("文件管理器 · v\(version)", size: 10, color: FGTheme.textFaint)

        let addButton = FGButton(symbol: "plus", tooltip: "添加文件夹到侧栏")
        addButton.target = self
        addButton.action = #selector(addFavoriteFolder)
        addButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(addButton)

        let textStack = NSStackView(views: [title, subtitle])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(icon)
        view.addSubview(textStack)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            icon.topAnchor.constraint(equalTo: view.topAnchor, constant: 50),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),

            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            textStack.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -6),

            addButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            addButton.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 26),
            addButton.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func buildTable() {
        table.dataSource = self
        table.delegate = self
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.rowHeight = 33
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.registerForDraggedTypes([.fileURL, fgSidebarFavoriteType])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        scroll.documentView = table
        scroll.drawsBackground = false
        // 侧栏不需要常驻滚动条：滚轮照常工作，视觉上少一根竖线。
        scroll.hasVerticalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 10, right: 0)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        // 标题区和列表之间用一条渐隐线分开，替代硬边。
        let headerLine = FGGradientView(colors: [NSColor.clear, FGTheme.strokeStrong, NSColor.clear])
        headerLine.startPoint = CGPoint(x: 0.0, y: 0.5)
        headerLine.endPoint = CGPoint(x: 1.0, y: 0.5)
        headerLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLine)

        NSLayoutConstraint.activate([
            headerLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            headerLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            headerLine.topAnchor.constraint(equalTo: view.topAnchor, constant: 86),
            headerLine.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 88),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10)
        ])

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = FGTheme.stroke.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)
        NSLayoutConstraint.activate([
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.topAnchor.constraint(equalTo: view.topAnchor),
            divider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.rebuildRows()
            }
            volumeObservers.append(token)
        }
    }

    private func rebuildRows() {
        let fileManager = FileManager.default

        var common: [Entry] = []
        // 主目录放最前：相当于 Windows 的「我的电脑」入口，用户随时能回自己家目录。
        // 这里直接拼家目录下的标准路径，不用 FileManager.urls(for:in:)：
        // 后者会为了解析目录去碰 TCC 保护目录，启动时连弹文稿 / 音乐 / 照片 / 桌面 / 下载授权框。
        let home = fileManager.homeDirectoryForCurrentUser
        let homeName = FileManager.default.displayName(atPath: home.path)
        common.append(Entry(title: homeName.isEmpty ? "个人文件夹" : homeName,
                            symbol: "house.fill", url: home))
        func homeFolder(_ name: String) -> URL {
            home.appendingPathComponent(name, isDirectory: true)
        }
        common.append(Entry(title: "桌面", symbol: "menubar.dock.rectangle", url: homeFolder("Desktop")))
        common.append(Entry(title: "下载", symbol: "arrow.down.circle", url: homeFolder("Downloads")))
        common.append(Entry(title: "文稿", symbol: "doc.text", url: homeFolder("Documents")))
        if let url = fileManager.urls(for: .applicationDirectory, in: .userDomainMask).first {
            common.append(Entry(title: "应用程序", symbol: "square.grid.2x2", url: url))
        }
        common.append(Entry(title: "影片", symbol: "film", url: homeFolder("Movies")))
        common.append(Entry(title: "图片", symbol: "photo", url: homeFolder("Pictures")))
        common.append(Entry(title: "音乐", symbol: "music.note", url: homeFolder("Music")))
        common.append(Entry(title: "废纸篓", symbol: "trash", url: homeFolder(".Trash")))

        var mounts: [Entry] = []
        // 不在枚举时预取卷容量：预取会让系统对每个外接卷做访问判定，
        // 启动就弹「可移除卷」授权框。根卷容量安全可读，外接卷先只列名称，
        // 用户点进去后再由文件列表按需读容量。
        // mountedVolumeURLs 会为外接卷做访问判定，启动就弹「可移除卷」。
        // 改成直接列 /Volumes 的名字（根卷另加），只构造 URL，不读卷元数据。
        var volumeURLs: [URL] = [URL(fileURLWithPath: "/")]
        if let names = try? fileManager.contentsOfDirectory(atPath: "/Volumes") {
            let rootName = fileManager.displayName(atPath: "/")
            volumeURLs.append(contentsOf: names
                .filter { !$0.hasPrefix(".") && $0 != rootName }
                .map { URL(fileURLWithPath: "/Volumes/" + $0, isDirectory: true) })
        }
        if !volumeURLs.isEmpty {
            for url in volumeURLs {
                if url.path == "/" {
                    let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey,
                                                     .volumeAvailableCapacityKey]
                    let values = try? url.resourceValues(forKeys: keys)
                    let total = Double(values?.volumeTotalCapacity ?? 0)
                    let available = Double(values?.volumeAvailableCapacity ?? 0)
                    var usage: Double? = nil
                    var description: String? = nil
                    if total > 0 {
                        let used = max(0, total - available)
                        usage = min(1, used / total)
                        description = "已用 \(ByteCountFormatter.string(fromByteCount: Int64(used), countStyle: .file)) / " +
                                      "共 \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))"
                    }
                    let title = values?.volumeName ?? "Macintosh HD"
                    mounts.append(Entry(title: title, symbol: "internaldrive", url: url,
                                        usage: usage, capacityDescription: description))
                } else {
                    let title = url.lastPathComponent
                    mounts.append(Entry(title: title.isEmpty ? "磁盘" : title,
                                        symbol: "externaldrive", url: url))
                }
            }
        }

        var cloud: [Entry] = []
        let cloudRoot = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/CloudStorage", isDirectory: true)
        if let children = try? fileManager.contentsOfDirectory(at: cloudRoot, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles]) {
            for url in children where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                cloud.append(Entry(title: url.lastPathComponent, symbol: "cloud.fill", url: url))
            }
        }
        let icloud = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if fileManager.fileExists(atPath: icloud.path) {
            cloud.insert(Entry(title: "iCloud Drive", symbol: "icloud.fill", url: icloud), at: 0)
        }

        var favoriteEntries = favoriteURLs.compactMap { url -> Entry? in
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return Entry(title: url.lastPathComponent,
                         symbol: isDirectory ? "folder.fill" : "doc.fill", url: url)
        }
        // 置顶项在自己分组内排到最前，收藏的手动拖拽顺序照旧保留。
        common = FGMarks.pinnedFirst(common) { $0.url }
        mounts = FGMarks.pinnedFirst(mounts) { $0.url }
        cloud = FGMarks.pinnedFirst(cloud) { $0.url }
        favoriteEntries = FGMarks.pinnedFirst(favoriteEntries) { $0.url }

        // 最近使用：只取仍然存在的本地路径，最多 8 条；已经在收藏里的路径不重复出现。
        let favoritePaths = Set(favoriteEntries.map { $0.url.standardizedFileURL.path })
        let recentEntries: [Entry] = RecentItemsStore.shared.urls
            .filter { !favoritePaths.contains($0.standardizedFileURL.path) }
            .prefix(8)
            .map { url in
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return Entry(title: url.lastPathComponent,
                             symbol: isDirectory ? "clock.arrow.circlepath" : "doc.fill",
                             url: url,
                             reflectable: false)
            }

        // 收藏里已经放了主目录，就别在「常用」里再来一行同名同路径的，
        // 否则同一个 wilkins- 出现两遍，用户分不清点的是哪一行。
        let homePath = home.standardizedFileURL.path
        if favoriteEntries.contains(where: { $0.url.standardizedFileURL.path == homePath }) {
            common.removeAll { $0.url.standardizedFileURL.path == homePath }
        }

        rows = []
        let collapsed = collapsedSections

        rows.append(.header("收藏", collapsed: collapsed.contains("收藏")))
        if !collapsed.contains("收藏") {
            if favoriteEntries.isEmpty {
                rows.append(.entry(Entry(title: "添加文件夹…", symbol: "plus.circle",
                                         url: URL(string: "filegent-add-favorite://")!)))
            } else {
                rows.append(contentsOf: favoriteEntries.map { .entry($0) })
            }
        }

        rows.append(.header("常用", collapsed: collapsed.contains("常用")))
        if !collapsed.contains("常用") {
            rows.append(contentsOf: common.map { .entry($0) })
        }

        if !recentEntries.isEmpty {
            rows.append(.header("最近使用", collapsed: collapsed.contains("最近使用")))
            if !collapsed.contains("最近使用") {
                rows.append(contentsOf: recentEntries.map { .entry($0) })
            }
        }

        if !mounts.isEmpty {
            rows.append(.header("位置", collapsed: collapsed.contains("位置")))
            if !collapsed.contains("位置") {
                rows.append(contentsOf: mounts.map { .entry($0) })
            }
        }

        rows.append(.header("网络与云盘", collapsed: collapsed.contains("网络与云盘")))
        if !collapsed.contains("网络与云盘") {
            rows.append(.entry(Entry(title: "连接服务器…", symbol: "network.badge.globe",
                                     url: URL(string: "filegent-connect://")!)))
            rows.append(.entry(Entry(title: "115 网盘", symbol: "cloud.fill",
                                     url: URL(string: "filegent-connect://115")!)))
            rows.append(.entry(Entry(title: "百度网盘", symbol: "cloud.fill",
                                     url: URL(string: "filegent-connect://baidu")!)))
            rows.append(.entry(Entry(title: "夸克网盘", symbol: "cloud.fill",
                                     url: URL(string: "filegent-connect://quark")!)))
            rows.append(contentsOf: cloud.map { .entry($0) })
        }
        isRebuilding = true
        table.deselectAll(nil)
        table.reloadData()
        isRebuilding = false
        syncRowSelection()
    }

    private var collapsedSections: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: collapsedSectionsKey) ?? [])
    }

    private func toggleSection(_ title: String) {
        var sections = collapsedSections
        if sections.contains(title) {
            sections.remove(title)
        } else {
            sections.insert(title)
        }
        UserDefaults.standard.set(Array(sections).sorted(), forKey: collapsedSectionsKey)
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    @objc func addFavoriteFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = "添加到侧栏"
        panel.message = "选择一个或多个文件夹，加入左侧收藏"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK else { return }
        addFavorites(panel.urls)
    }

    private func acceptSidebarDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        suppressSelection = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.addFavorites(urls)
            self.table.deselectAll(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.suppressSelection = false
            }
        }
    }

    func addFavorites(_ urls: [URL]) {
        let fm = FileManager.default
        var paths = favoriteURLs.map { $0.standardizedFileURL.path }
        var added = false
        for raw in urls {
            let url = raw.standardizedFileURL
            var isDirectory: ObjCBool = false
            // 收藏只收文件夹：拖进单个文件时静默忽略，避免侧栏里出现一堆文件行。
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard !paths.contains(url.path) else { continue }
            paths.append(url.path)
            added = true
        }
        guard added else { NSSound.beep(); return }
        UserDefaults.standard.set(paths, forKey: favoritesKey)
        // 往收藏里加东西时自动展开「收藏」分组，否则新加的文件夹看不见。
        var sections = collapsedSections
        if sections.remove("收藏") != nil {
            UserDefaults.standard.set(Array(sections).sorted(), forKey: collapsedSectionsKey)
        }
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    private func removeFavorite(_ url: URL) {
        let path = url.standardizedFileURL.path
        let paths = favoriteURLs.map { $0.standardizedFileURL.path }.filter { $0 != path }
        UserDefaults.standard.set(paths, forKey: favoritesKey)
        rebuildRows()
        // 移除后把高亮还给当前浏览目录，避免选中态停在已消失的那一行上。
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    // MARK: - 收藏排序

    /// 收藏分组在侧栏里的起始行号（第 0 行是「收藏」分组标题）。
    private var favoriteRowStart: Int { 1 }
    /// 收藏分组末尾的插入位置。
    private var favoriteInsertionEndRow: Int { favoriteRowStart + favoriteURLs.count }
    /// 收藏分组内的合法插入行，超出范围时夹到两端。
    private func clampFavoriteRow(_ row: Int) -> Int {
        // 拖到列表最下方时 NSTableView 可能给 -1，按「放到末尾」处理。
        if row < 0 { return favoriteInsertionEndRow }
        return min(max(row, favoriteRowStart), favoriteInsertionEndRow)
    }

    /// 拖拽重排：把 path 对应的收藏挪到侧栏第 row 行之前。
    func reorderFavorite(path: String, beforeRow row: Int) {
        var paths = favoriteURLs.map { $0.standardizedFileURL.path }
        guard let from = paths.firstIndex(of: path) else { return }
        var target = clampFavoriteRow(row) - favoriteRowStart
        if target > paths.count { target = paths.count }
        // 落在自己原位或紧邻的下一位，等于没动
        if target == from || target == from + 1 { return }
        let item = paths.remove(at: from)
        if target > from { target -= 1 }
        paths.insert(item, at: min(target, paths.count))
        UserDefaults.standard.set(paths, forKey: favoritesKey)
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    /// 右键「向上移动 / 向下移动」，给不想拖拽的场景留一条路。
    func moveFavorite(path: String, offset: Int) {
        var paths = favoriteURLs.map { $0.standardizedFileURL.path }
        guard let index = paths.firstIndex(of: path) else { return }
        let target = index + offset
        guard paths.indices.contains(target) else { NSSound.beep(); return }
        paths.swapAt(index, target)
        UserDefaults.standard.set(paths, forKey: favoritesKey)
        rebuildRows()
        if let reflectedURL { reflect(currentURL: reflectedURL) }
    }

    private func sidebarMenu(for row: Int) -> NSMenu? {
        guard rows.indices.contains(row), case .entry(let entry) = rows[row],
              entry.url.isFileURL else { return nil }
        let menu = NSMenu()
        let add = NSMenuItem(title: "添加文件夹…", action: #selector(addFavoriteFolder), keyEquivalent: "")
        add.target = self
        menu.addItem(add)
        let isFolder = (try? entry.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isFolder {
            let newWindow = NSMenuItem(title: "在新窗口中打开",
                                       action: #selector(openInNewWindowMenu(_:)), keyEquivalent: "")
            newWindow.target = self
            newWindow.representedObject = entry.url
            menu.addItem(newWindow)
        }
        menu.addItem(.separator())
        let star = NSMenuItem(title: FGMarks.isFavorite(entry.url) ? "取消星标" : "加星标",
                              action: #selector(toggleStar(_:)), keyEquivalent: "")
        star.target = self
        star.representedObject = entry.url
        menu.addItem(star)
        let pin = NSMenuItem(title: FGMarks.isPinned(entry.url) ? "取消置顶" : "置顶到分组顶部",
                             action: #selector(togglePin(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = entry.url
        menu.addItem(pin)
        menu.addItem(.separator())
        if favoriteURLs.contains(where: { $0.standardizedFileURL.path == entry.url.standardizedFileURL.path }) {
            let up = NSMenuItem(title: "向上移动", action: #selector(moveFavoriteUp(_:)), keyEquivalent: "")
            up.target = self
            up.representedObject = entry.url
            menu.addItem(up)
            let down = NSMenuItem(title: "向下移动", action: #selector(moveFavoriteDown(_:)), keyEquivalent: "")
            down.target = self
            down.representedObject = entry.url
            menu.addItem(down)
            menu.addItem(.separator())
            let remove = NSMenuItem(title: "从侧栏移除", action: #selector(removeFavoriteMenu(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = entry.url
            menu.addItem(remove)
        }
        if RecentItemsStore.shared.contains(entry.url) {
            menu.addItem(.separator())
            let recentRemove = NSMenuItem(title: "从最近使用移除",
                                          action: #selector(removeRecentMenu(_:)), keyEquivalent: "")
            recentRemove.target = self
            recentRemove.representedObject = entry.url
            menu.addItem(recentRemove)
        }
        return menu
    }

    @objc private func removeRecentMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        RecentItemsStore.shared.remove(url)
    }

    @objc private func openInNewWindowMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NotificationCenter.default.post(name: .fgOpenInNewWindow, object: url)
    }

    @objc private func toggleStar(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        FGMarks.toggleFavorite(url)
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        FGMarks.togglePinned(url)
    }

    @objc private func moveFavoriteUp(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        moveFavorite(path: url.standardizedFileURL.path, offset: -1)
    }

    @objc private func moveFavoriteDown(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        moveFavorite(path: url.standardizedFileURL.path, offset: 1)
    }

    @objc private func removeFavoriteMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        removeFavorite(url)
    }

    func withSuppressedSelectionReflect(_ body: () -> Void) {
        preserveSelectionDepth += 1
        body()
        preserveSelectionDepth -= 1
    }

    func reflect(currentURL: URL) {
        reflectedURL = currentURL
        if preserveSelectionDepth > 0 { return }
        let path = currentURL.standardizedFileURL.path
        var bestIndex: Int?
        var bestLength = -1
        for (index, row) in rows.enumerated() {
            guard case .entry(let entry) = row, entry.url.isFileURL, entry.reflectable else { continue }
            let entryPath = entry.url.standardizedFileURL.path
            let prefix = entryPath == "/" ? "/" : entryPath + "/"
            if path == entryPath || (entryPath != "/" && path.hasPrefix(prefix)) {
                if entryPath.count > bestLength {
                    bestLength = entryPath.count
                    bestIndex = index
                }
            }
        }
        if let bestIndex {
            table.selectRowIndexes(IndexSet(integer: bestIndex), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        syncRowSelection()
    }

    private func syncRowSelection() {
        table.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? FGRowView else { return }
            rowView.isSelected = table.selectedRowIndexes.contains(row)
            rowView.needsDisplay = true
        }
    }
}

extension SidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 30 }
        return 33
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet,
                   to pboard: NSPasteboard) -> Bool {
        guard let row = rowIndexes.first, rows.indices.contains(row),
              case .entry(let entry) = rows[row], entry.url.isFileURL else { return false }
        pboard.declareTypes([.fileURL, fgPanePathsType], owner: nil)
        pboard.writeObjects([entry.url as NSURL])
        pboard.setString(entry.url.path, forType: fgPanePathsType)
        return true
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        // 侧栏自己拖出来的收藏行：在收藏分组内重排，落点吸附到行间。
        if info.draggingPasteboard.string(forType: fgSidebarFavoriteType) != nil {
            tableView.setDropRow(clampFavoriteRow(row), dropOperation: .above)
            return .move
        }
        guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
              options: [.urlReadingFileURLsOnly: true]) else { return [] }
        // 外部拖进来的文件夹：追加到收藏末尾，不按落点插队。
        tableView.setDropRow(favoriteInsertionEndRow, dropOperation: .above)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if let path = info.draggingPasteboard.string(forType: fgSidebarFavoriteType) {
            reorderFavorite(path: path, beforeRow: row)
            return true
        }
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                     options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        acceptSidebarDrop(urls)
        return true
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        FGRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title, let collapsed):
            let identifier = NSUserInterfaceItemIdentifier("group")
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let label = FGTheme.sectionLabel("")
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                cell.textField = label

                let chevron = NSImageView()
                chevron.imageScaling = .scaleProportionallyUpOrDown
                chevron.contentTintColor = FGTheme.textFaint
                chevron.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(chevron)
                cell.imageView = chevron
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -6),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2),

                    chevron.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
                    chevron.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2),
                    chevron.widthAnchor.constraint(equalToConstant: 10),
                    chevron.heightAnchor.constraint(equalToConstant: 10)
                ])
            }
            cell.textField?.stringValue = title.uppercased()
            cell.imageView?.image = FGTheme.symbol(collapsed ? "chevron.right" : "chevron.down", size: 9)
            return cell

        case .entry(let entry):
            let identifier = NSUserInterfaceItemIdentifier("entry")
            let cell: SidebarEntryCell
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarEntryCell {
                cell = reused
            } else {
                cell = SidebarEntryCell()
                cell.identifier = identifier
            }
            cell.configure(entry.title, symbol: entry.symbol,
                           starred: FGMarks.isFavorite(entry.url),
                           pinned: FGMarks.isPinned(entry.url),
                           usage: entry.usage, capacityDescription: entry.capacityDescription)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let userInitiated = table.selectionIsUserInitiated
        table.selectionIsUserInitiated = false
        guard userInitiated, !isRebuilding, !suppressSelection else { return }
        let indexes = table.selectedRowIndexes
        if indexes.count > 1, let first = indexes.first {
            table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            return
        }
        let row = table.selectedRow
        guard row >= 0, case .entry(let entry) = rows[row] else { return }
        syncRowSelection()
        delegate?.sidebar(self, didPick: entry.url.standardizedFileURL)
    }
}

final class SidebarTableView: NSTableView {
    var menuProvider: ((Int) -> NSMenu?)?
    var urlProvider: ((Int) -> URL?)?
    /// 返回 true 表示这行是分组标题、已经处理掉点击，不再走选中逻辑。
    var headerClickHandler: ((Int) -> Bool)?
    /// 判断某个路径是不是当前收藏项：只有收藏行才带「重排」类型。
    var isFavoriteProvider: ((String) -> Bool)?
    var selectionIsUserInitiated = false

    private var pressPoint: NSPoint?
    private var pressRow = -1
    private var draggingStarted = false

    override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        let single = indexes.first.map { IndexSet(integer: $0) } ?? IndexSet()
        super.selectRowIndexes(single, byExtendingSelection: false)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        if clicked >= 0, headerClickHandler?(clicked) == true { return }
        if clicked == -1 {
            deselectAll(nil)
            window?.makeFirstResponder(self)
            return
        }
        pressPoint = point
        pressRow = clicked
        draggingStarted = false
        selectionIsUserInitiated = true
        if !selectedRowIndexes.contains(clicked) {
            selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        super.mouseDown(with: event)
        // 选中变化在 super.mouseDown 内同步完成，之后立刻收旗。
        // 否则「点已选中行」不会触发变化，旗子会一直留着，
        // 把后续程序态选中（reflect）误判成用户点击而多跳一次。
        selectionIsUserInitiated = false
    }

    override func keyDown(with event: NSEvent) {
        selectionIsUserInitiated = true
        super.keyDown(with: event)
        selectionIsUserInitiated = false
    }

    override func mouseDragged(with event: NSEvent) {
        if !draggingStarted, pressRow >= 0, let start = pressPoint,
           let url = urlProvider?(pressRow), url.isFileURL {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) >= 4 {
                draggingStarted = true
                beginSidebarDrag(url: url, event: event)
                return
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        pressPoint = nil
        pressRow = -1
        draggingStarted = false
        super.mouseUp(with: event)
    }

    private func beginSidebarDrag(url: URL, event: NSEvent) {
        let pbItem = NSPasteboardItem()
        pbItem.setString(url.absoluteString, forType: .fileURL)
        pbItem.setString(url.path, forType: fgPanePathsType)
        // 收藏行额外带一个私有类型：落回侧栏时是「调整顺序」，
        // 而不是重复添加收藏。
        if isFavoriteProvider?(url.path) == true {
            pbItem.setString(url.path, forType: fgSidebarFavoriteType)
        }
        let dragging = NSDraggingItem(pasteboardWriter: pbItem)
        let icon = fgDragIcon(for: url, size: 32)
        let point = convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: icon)
        let session = beginDraggingSession(with: [dragging], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        if let menu = menuProvider?(clicked) { return menu }
        return super.menu(for: event)
    }
}

extension SidebarTableView {
    override func draggingSession(_ session: NSDraggingSession,
                                  sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // 侧栏收藏代表的是真实目录：拖到 App 外（Finder）只给 copy，
        // 否则 Finder 会按 move 把用户的原文件夹搬走。
        context == .withinApplication ? [.copy, .move] : .copy
    }
}

final class SidebarEntryCell: NSTableCellView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private let tile = NSView()
    private let icon = NSImageView()
    private let label = FGTheme.label("", size: 12.5, weight: .medium)
    private let starBadge = NSImageView()
    private let pinBadge = NSImageView()
    private let capacityBar = NSView()
    private let capacityFill = NSView()
    private var capacityWidth: NSLayoutConstraint!
    private var labelTrailing: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.translatesAutoresizingMaskIntoConstraints = false
        starBadge.translatesAutoresizingMaskIntoConstraints = false
        pinBadge.translatesAutoresizingMaskIntoConstraints = false
        starBadge.image = FGTheme.symbol("star.fill", size: 9)
        starBadge.contentTintColor = FGTheme.warn
        pinBadge.image = FGTheme.symbol("pin.fill", size: 9)
        pinBadge.contentTintColor = FGTheme.accent
        starBadge.isHidden = true
        pinBadge.isHidden = true

        capacityBar.wantsLayer = true
        capacityBar.layer?.backgroundColor = FGTheme.overlay(0.07).cgColor
        capacityBar.layer?.cornerRadius = 1.5
        capacityBar.translatesAutoresizingMaskIntoConstraints = false
        capacityBar.isHidden = true
        capacityFill.wantsLayer = true
        capacityFill.layer?.backgroundColor = FGTheme.accent.withAlphaComponent(0.75).cgColor
        capacityFill.layer?.cornerRadius = 1.5
        capacityFill.translatesAutoresizingMaskIntoConstraints = false
        capacityBar.addSubview(capacityFill)
        capacityWidth = capacityFill.widthAnchor.constraint(equalToConstant: 0)

        // 图标统一放进 24pt 圆角小方块，侧栏成列时重心更稳。
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 7
        tile.layer?.cornerCurve = .continuous
        tile.layer?.backgroundColor = FGTheme.overlay(0.045).cgColor
        tile.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tile)
        addSubview(icon)
        addSubview(label)
        addSubview(starBadge)
        addSubview(pinBadge)
        addSubview(capacityBar)
        textField = label
        labelTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18)
        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 24),
            tile.heightAnchor.constraint(equalToConstant: 24),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
            label.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 10),
            labelTrailing,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            pinBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            pinBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            pinBadge.widthAnchor.constraint(equalToConstant: 12),
            pinBadge.heightAnchor.constraint(equalToConstant: 12),
            starBadge.trailingAnchor.constraint(equalTo: pinBadge.leadingAnchor, constant: -3),
            starBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            starBadge.widthAnchor.constraint(equalToConstant: 12),
            starBadge.heightAnchor.constraint(equalToConstant: 12),

            capacityBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            capacityBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            capacityBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            capacityBar.heightAnchor.constraint(equalToConstant: 3),
            capacityFill.leadingAnchor.constraint(equalTo: capacityBar.leadingAnchor),
            capacityFill.topAnchor.constraint(equalTo: capacityBar.topAnchor),
            capacityFill.bottomAnchor.constraint(equalTo: capacityBar.bottomAnchor),
            capacityWidth
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ title: String, symbol: String, starred: Bool = false, pinned: Bool = false,
                   usage: Double? = nil, capacityDescription: String? = nil) {
        label.stringValue = title
        icon.image = FGTheme.symbol(symbol, size: 13, weight: .medium)
        icon.contentTintColor = FGTheme.accent.withAlphaComponent(0.85)
        starBadge.isHidden = !starred
        pinBadge.isHidden = !pinned
        toolTip = capacityDescription
        capacityBar.isHidden = usage == nil
        if let usage {
            // 行宽在 configure 时可能还是 0，用比例约束让它跟着栏宽自动伸缩。
            capacityWidth.isActive = false
            capacityWidth = capacityFill.widthAnchor.constraint(equalTo: capacityBar.widthAnchor,
                                                                multiplier: CGFloat(min(max(usage, 0), 1)))
            capacityWidth.isActive = true
        }
        labelTrailing.constant = starred && pinned ? -50 : (starred || pinned ? -34 : -18)
    }
}
