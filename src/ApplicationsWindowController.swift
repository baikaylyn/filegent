import AppKit

private struct FGAppEntry {
    let url: URL
    let location: String
    let version: String
    let modified: Date?

    var name: String { url.deletingPathExtension().lastPathComponent }

    init(url: URL) {
        self.url = url
        self.location = url.deletingLastPathComponent().path
        self.version = Bundle(path: url.path)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        self.modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

private enum AppSort: Int {
    case name = 0, location = 1, modified = 2
}

/// 独立的「应用程序」清单窗口。侧栏那个「应用程序」只是打开 /Applications 文件夹，
/// 这里汇总全部已安装 App（系统 + 用户 + 工具），能搜索、排序、直接打开。
final class ApplicationsWindowController: NSWindowController {
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let search = NSSearchField()
    private let sortPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let countLabel = FGTheme.label("", size: 10.5, color: FGTheme.textFaint)
    private let header = NSView()

    private var allApps: [FGAppEntry] = []
    private var visibleApps: [FGAppEntry] = []
    private var sortKey: AppSort = .name
    private var ascending = true

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 590),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "应用程序"
        window.backgroundColor = FGTheme.opaqueBG
        window.minSize = NSSize(width: 660, height: 420)
        window.center()
        self.init(window: window)
        buildUI()
        loadApps()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = FGTheme.opaqueBG.cgColor

        header.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)

        search.translatesAutoresizingMaskIntoConstraints = false
        search.isBordered = false
        search.drawsBackground = false
        search.font = FGTheme.font(12)
        search.placeholderString = "搜索应用程序"
        search.delegate = self
        let searchPanel = FGGlassPanel(radius: 7)
        searchPanel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(searchPanel)
        searchPanel.addSubview(search)

        sortPopup.translatesAutoresizingMaskIntoConstraints = false
        sortPopup.isBordered = false
        sortPopup.font = FGTheme.font(11)
        sortPopup.addItems(withTitles: ["名称", "位置", "修改日期"])
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged)
        header.addSubview(sortPopup)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(countLabel)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        content.addSubview(scroll)

        table.dataSource = self
        table.delegate = self
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 34
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.doubleAction = #selector(openSelected)
        table.target = self

        let contextMenu = NSMenu()
        contextMenu.addItem(withTitle: "打开", action: #selector(openSelected), keyEquivalent: "").target = self
        contextMenu.addItem(withTitle: "在 Finder 中显示", action: #selector(revealSelected), keyEquivalent: "").target = self
        contextMenu.addItem(withTitle: "拷贝路径", action: #selector(copyPath), keyEquivalent: "").target = self
        table.menu = contextMenu

        for (identifier, title, width) in [
            ("name", "名称", CGFloat(340)), ("location", "位置", CGFloat(250)),
            ("version", "版本", CGFloat(90)), ("modified", "修改日期", CGFloat(150))
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = 70
            table.addTableColumn(column)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),

            searchPanel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            searchPanel.trailingAnchor.constraint(equalTo: sortPopup.leadingAnchor, constant: -10),
            searchPanel.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            searchPanel.heightAnchor.constraint(equalToConstant: 28),
            search.leadingAnchor.constraint(equalTo: searchPanel.leadingAnchor, constant: 7),
            search.trailingAnchor.constraint(equalTo: searchPanel.trailingAnchor, constant: -7),
            search.centerYAnchor.constraint(equalTo: searchPanel.centerYAnchor),

            sortPopup.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            sortPopup.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            sortPopup.widthAnchor.constraint(equalToConstant: 92),
            sortPopup.heightAnchor.constraint(equalToConstant: 28),

            countLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            countLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 41),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
    }

    private func loadApps() {
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
        ]
        var seen = Set<String>()
        var apps: [FGAppEntry] = []
        for root in roots {
            guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { continue }
            for url in children where url.pathExtension.lowercased() == "app" {
                let standardized = url.standardizedFileURL
                guard seen.insert(standardized.path).inserted else { continue }
                apps.append(FGAppEntry(url: standardized))
            }
        }
        allApps = apps
        applyFilter()
    }

    private func applyFilter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = query.isEmpty ? allApps : allApps.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.location.localizedCaseInsensitiveContains(query)
        }
        visibleApps = matched.sorted { lhs, rhs in
            let result: ComparisonResult
            switch sortKey {
            case .name: result = lhs.name.localizedStandardCompare(rhs.name)
            case .location: result = lhs.location.localizedStandardCompare(rhs.location)
            case .modified:
                let l = lhs.modified ?? .distantPast
                let r = rhs.modified ?? .distantPast
                result = l == r ? lhs.name.localizedStandardCompare(rhs.name)
                                : (l < r ? .orderedAscending : .orderedDescending)
            }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
        countLabel.stringValue = "\(visibleApps.count) 个应用程序（共 \(allApps.count) 个）"
        table.reloadData()
    }

    private var selectedApp: FGAppEntry? {
        let row = table.selectedRow
        return visibleApps.indices.contains(row) ? visibleApps[row] : nil
    }

    @objc private func sortChanged() {
        sortKey = AppSort(rawValue: sortPopup.indexOfSelectedItem) ?? .name
        ascending = sortKey != .modified
        applyFilter()
    }

    @objc private func openSelected() {
        guard let app = selectedApp else { return }
        NSWorkspace.shared.open(app.url)
    }

    @objc private func revealSelected() {
        guard let app = selectedApp else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
    }

    @objc private func copyPath() {
        guard let app = selectedApp else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(app.url.path, forType: .string)
    }


}

extension ApplicationsWindowController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { applyFilter() }
}

extension ApplicationsWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { visibleApps.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, visibleApps.indices.contains(row) else { return nil }
        let app = visibleApps[row]
        let identifier = tableColumn.identifier
        let cell: FGAppTableCell
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? FGAppTableCell {
            cell = reused
        } else {
            cell = FGAppTableCell()
            cell.identifier = identifier
        }
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        switch identifier.rawValue {
        case "name":
            cell.setIcon(NSWorkspace.shared.icon(forFile: app.url.path), size: 20)
            cell.setText(app.name, color: FGTheme.text, font: FGTheme.font(12, .medium))
        case "location":
            cell.setIcon(nil, size: 0)
            cell.setText(app.location, color: FGTheme.textDim, font: FGTheme.font(11))
        case "version":
            cell.setIcon(nil, size: 0)
            cell.setText(app.version, color: FGTheme.textDim, font: FGTheme.font(11))
        default:
            cell.setIcon(nil, size: 0)
            cell.setText(app.modified.map { dateFormatter.string(from: $0) } ?? "—",
                         color: FGTheme.textDim, font: FGTheme.font(11))
        }
        return cell
    }
}

private final class FGAppTableCell: NSTableCellView {
    private let icon = NSImageView()
    private let text = FGTheme.label("", size: 12)
    private var iconWidth: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingMiddle
        addSubview(icon)
        addSubview(text)
        iconWidth = icon.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            text.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setIcon(_ image: NSImage?, size: CGFloat) {
        icon.image = image
        iconWidth.constant = size
    }

    func setText(_ value: String, color: NSColor, font: NSFont) {
        text.stringValue = value
        text.textColor = color
        text.font = font
    }
}
