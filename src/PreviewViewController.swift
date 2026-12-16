import AppKit
import AVFoundation
import ImageIO
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

final class PreviewViewController: NSViewController {
    var onPlay: ((FileItem, [FileItem]) -> Void)?
    var onStep: ((Int) -> Void)?

    private let iconTile = FGCardView(radius: 12, fill: FGTheme.overlay(0.045),
                                      border: FGTheme.overlay(0.07))
    private let iconView = NSImageView()
    private let nameLabel = FGTheme.label("", size: 15, weight: .semibold)
    private let metaLabel = FGTheme.label("", size: 10.5, color: FGTheme.textFaint)
    private let openButton = FGButton(symbol: "arrow.up.forward.app", tooltip: "用默认应用打开", size: 26)
    private let revealButton = FGButton(symbol: "folder", tooltip: "在 Finder 中显示", size: 26)
    private let contentHost = NSView()
    private let transferTray = FGTransferTrayView()

    private var items: [FileItem] = []
    private var siblings: [FileItem] = []
    private var directory: URL?
    private var loadToken = 0
    private var lastShowSignature = ""
    private var lastShowTime: CFAbsoluteTime = 0

    var selectedURLs: [URL] { items.map(\.url) }

    override func loadView() {
        // 右侧说明栏和左侧菜单栏同一套材质玻璃：能透出背后内容，又保持深色阅读对比。
        // 和左侧栏保持同一块冷色玻璃，左右边框视觉上是一体的。
        view = FGGlassBackground(material: .underWindowBackground,
                                 tint: FGTheme.overlay(0.03),
                                 accent: FGTheme.accent)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHeader()
        buildTransferTray()
        buildContentHost()
        showPlaceholder()
        NotificationCenter.default.addObserver(self, selector: #selector(transferTrayChanged),
                                               name: .fgTransferTrayChanged, object: nil)
    }

    private func buildHeader() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 8
        iconView.layer?.cornerCurve = .continuous

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.maximumNumberOfLines = 2
        metaLabel.lineBreakMode = .byTruncatingTail

        openButton.target = self
        openButton.action = #selector(openExternally)
        revealButton.target = self
        revealButton.action = #selector(reveal)

        // 图标坐在一枚小小的玻璃底座上，和左侧栏的图标方块同一套语言。
        iconTile.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(iconTile)
        [iconView, nameLabel, metaLabel, openButton, revealButton].forEach { view.addSubview($0) }

        let headerLine = FGGradientView(colors: [NSColor.clear, FGTheme.strokeStrong, NSColor.clear])
        headerLine.startPoint = CGPoint(x: 0.0, y: 0.5)
        headerLine.endPoint = CGPoint(x: 1.0, y: 0.5)
        headerLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLine)

        NSLayoutConstraint.activate([
            iconTile.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            iconTile.topAnchor.constraint(equalTo: view.topAnchor, constant: 13),
            iconTile.widthAnchor.constraint(equalToConstant: 52),
            iconTile.heightAnchor.constraint(equalToConstant: 52),

            iconView.leadingAnchor.constraint(equalTo: iconTile.leadingAnchor, constant: 6),
            iconView.topAnchor.constraint(equalTo: iconTile.topAnchor, constant: 6),
            iconView.widthAnchor.constraint(equalToConstant: 40),
            iconView.heightAnchor.constraint(equalToConstant: 40),

            headerLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            headerLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            headerLine.topAnchor.constraint(equalTo: view.topAnchor, constant: 78),
            headerLine.heightAnchor.constraint(equalToConstant: 1),

            nameLabel.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: 11),
            nameLabel.topAnchor.constraint(equalTo: iconTile.topAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -8),

            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -8),
            metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),

            revealButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            revealButton.topAnchor.constraint(equalTo: iconTile.topAnchor, constant: 4),
            openButton.trailingAnchor.constraint(equalTo: revealButton.leadingAnchor, constant: -4),
            openButton.centerYAnchor.constraint(equalTo: revealButton.centerYAnchor)
        ])
    }

    private func buildTransferTray() {
        view.addSubview(transferTray)
        NSLayoutConstraint.activate([
            transferTray.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            transferTray.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            transferTray.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            transferTray.heightAnchor.constraint(equalToConstant: 186)
        ])
        transferTray.onCopy = { [weak self] in self?.flushTransferTray(move: false) }
        transferTray.onMove = { [weak self] in self?.flushTransferTray(move: true) }
        transferTray.reload()
    }

    private func buildContentHost() {
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.wantsLayer = true
        // 窗口很矮时卡片内容会高过可用区，必须裁掉，不能画到下方「文件中转站」上。
        contentHost.layer?.masksToBounds = true
        view.addSubview(contentHost)
        NSLayoutConstraint.activate([
            contentHost.topAnchor.constraint(equalTo: view.topAnchor, constant: 92),
            contentHost.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            contentHost.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            contentHost.bottomAnchor.constraint(equalTo: transferTray.topAnchor, constant: -10)
        ])
    }

    @objc private func transferTrayChanged() {
        transferTray.reload()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func clear() {
        lastShowSignature = ""
        items = []
        siblings = []
        iconView.image = nil
        iconView.contentTintColor = nil
        nameLabel.stringValue = ""
        metaLabel.stringValue = ""
        transferTray.setDestination(nil)
        showPlaceholder()
    }

    func show(selection: [FileItem], siblings: [FileItem], directory: URL) {
        // 同一次点击可能从「激活窗格」和「选区变化」两路各通知一次：
        // 80ms 内完全相同的选区直接跳过重建，避免检查器无谓地闪一下。
        let now = CFAbsoluteTimeGetCurrent()
        let signature = directory.standardizedFileURL.path + "|"
            + selection.map { "\($0.url.path):\($0.size):\($0.modified?.timeIntervalSince1970 ?? 0)" }.joined(separator: "\n")
        if signature == lastShowSignature && now - lastShowTime < 0.08 { return }
        lastShowSignature = signature
        lastShowTime = now

        self.items = selection
        self.siblings = siblings
        self.directory = directory
        transferTray.setDestination(directory)
        loadToken += 1

        // 没选中任何东西时，右侧不该是空白——直接介绍当前所在文件夹。
        guard let first = selection.first else {
            showFolderDetails(url: directory)
            return
        }
        if first.isBrowsableDirectory {
            iconView.image = FGTheme.symbol("folder.fill", size: 40)
            iconView.contentTintColor = FGTheme.accent
        } else {
            iconView.image = FGIconCache.shared.rawFileIcon(for: first.url)
            iconView.contentTintColor = nil
        }

        if selection.count > 1 {
            nameLabel.stringValue = "\(selection.count) 个项目"
            metaLabel.stringValue = selection.prefix(3).map(\.name).joined(separator: "、")
            showMultiple(selection)
            return
        }

        nameLabel.stringValue = first.name
        metaLabel.stringValue = metaText(for: first)
        showSingle(first)
    }

    private func metaText(for item: FileItem) -> String {
        if item.isBrowsableDirectory {
            return "文件夹 · 修改于 \(item.modifiedDescription)"
        }
        var parts = [item.kindDescription]
        if item.size > 0 { parts.append(item.sizeDescription) }
        if let modified = item.modified { parts.append(FileItem.dateFormatter.string(from: modified)) }
        return parts.joined(separator: " · ")
    }

    private func showSingle(_ item: FileItem) {
        if item.isBrowsableDirectory {
            showDirectory(item)
        } else if item.isVideo {
            showVideo(item)
        } else if item.isImage {
            showImage(item)
        } else if item.isPDF {
            showPDF(item)
        } else if item.isText {
            showText(item)
        } else {
            showGeneric(item)
        }
    }

    private func replaceContent(with newView: NSView, pinBottom: Bool = true) {
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        newView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(newView)
        var constraints = [
            newView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            newView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            newView.topAnchor.constraint(equalTo: contentHost.topAnchor)
        ]
        if pinBottom {
            constraints.append(newView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        newView.alphaValue = 0
        fgAnimate(0.18) { newView.animator().alphaValue = 1 }
    }

    /// 把中转站里的项目复制 / 移动到当前检查器对应的目录。
    private func flushTransferTray(move: Bool) {
        guard let destination = directory else { return }
        let urls = FGTrayStore.shared.urls
        guard !urls.isEmpty else { return }
        let destinationPath = destination.standardizedFileURL.path
        transferTray.setBusy(true)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            var errors: [String] = []
            var completed: [URL] = []

            for source in urls {
                let sourcePath = source.standardizedFileURL.path
                let name = source.lastPathComponent
                if sourcePath == destinationPath || destinationPath.hasPrefix(sourcePath + "/") {
                    errors.append("\(name)：不能放到它自己或它的子目录里")
                    continue
                }
                if source.deletingLastPathComponent().standardizedFileURL.path == destinationPath {
                    errors.append("\(name)：已经在这个目录里")
                    continue
                }
                let target = PreviewViewController.uniqueDestination(for: source, in: destination)
                do {
                    if move {
                        try fm.moveItem(at: source, to: target)
                    } else {
                        try fm.copyItem(at: source, to: target)
                    }
                    completed.append(source)
                } catch {
                    errors.append("\(name)：\(error.localizedDescription)")
                }
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.transferTray.setBusy(false)
                if move { FGTrayStore.shared.remove(completed) }
                if !completed.isEmpty {
                    // 让所有窗格重新读一次目录，刚复制 / 移动进来的项目立刻出现。
                    NotificationCenter.default.post(name: FGMarks.changedNotification, object: nil)
                }
                if !errors.isEmpty {
                    self.presentTransferErrors(errors)
                }
            }
        }
    }

    private static func uniqueDestination(for source: URL, in directory: URL) -> URL {
        let fm = FileManager.default
        let first = directory.appendingPathComponent(source.lastPathComponent)
        guard fm.fileExists(atPath: first.path) else { return first }
        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    private func presentTransferErrors(_ errors: [String]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = errors.count == 1 ? "有 1 项没有完成" : "有 \(errors.count) 项没有完成"
        alert.informativeText = errors.prefix(6).joined(separator: "\n")
            + (errors.count > 6 ? "\n…还有 \(errors.count - 6) 项" : "")
        alert.addButton(withTitle: "好")
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func showPlaceholder() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10

        // 一枚会缓慢呼吸的柔光球：空态不该是一块死掉的黑色。
        let orb = FGOrbView(tint: FGTheme.accent, size: 86)
        let image = NSImageView()
        image.image = FGTheme.symbol("square.stack.3d.up.fill", size: 28, weight: .regular)
        image.contentTintColor = FGTheme.accent.withAlphaComponent(0.55)
        image.translatesAutoresizingMaskIntoConstraints = false
        image.widthAnchor.constraint(equalToConstant: 32).isActive = true
        image.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let orbHolder = NSView()
        orbHolder.translatesAutoresizingMaskIntoConstraints = false
        orbHolder.addSubview(orb)
        orbHolder.addSubview(image)
        NSLayoutConstraint.activate([
            orb.centerXAnchor.constraint(equalTo: orbHolder.centerXAnchor),
            orb.centerYAnchor.constraint(equalTo: orbHolder.centerYAnchor),
            orbHolder.widthAnchor.constraint(equalToConstant: 86),
            orbHolder.heightAnchor.constraint(equalToConstant: 86),
            image.centerXAnchor.constraint(equalTo: orbHolder.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: orbHolder.centerYAnchor)
        ])
        fgStartBreathing(orb)

        let title = FGTheme.label("选择一个项目", size: 13.5, weight: .medium, color: FGTheme.textDim)
        let hint = FGTheme.label("单击预览，双击打开；视频会打开内置播放器", size: 10, color: FGTheme.textFaint)
        hint.maximumNumberOfLines = 2
        hint.alignment = .center
        hint.lineBreakMode = .byWordWrapping

        [orbHolder, title, hint].forEach { stack.addArrangedSubview($0) }
        replaceContent(with: stack)
    }

    private func showDirectory(_ item: FileItem) {
        showFolderDetails(url: item.url)
    }

    // MARK: - 文件夹信息

    private struct FolderSummary {
        var directCount = 0
        var directFolders = 0
        var directFiles = 0
        var totalSize: Int64?
        var modified: Date?
        var created: Date?
        var recent: [(name: String, date: Date)] = []
        var readable = true
    }

    /// 直接子项做计数，递归做体积统计；递归封顶 20 万项，避免超大目录把检查器卡住。
    private static func folderSummary(for url: URL) -> FolderSummary {
        var summary = FolderSummary()
        let fm = FileManager.default
        if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]) {
            summary.modified = values.contentModificationDate
            summary.created = values.creationDate
        }
        // 不预取 keys，也不让系统枚举器判断隐藏状态；隐藏项在下面手动过滤。
        let allChildren = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                       options: [])) ?? []
        let children = allChildren.filter { !$0.lastPathComponent.hasPrefix(".") }
        summary.readable = (try? fm.contentsOfDirectory(atPath: url.path)) != nil
        summary.directCount = children.count
        var recent: [(name: String, date: Date)] = []
        for child in children {
            let item = FileItem(url: child)
            if item.isBrowsableDirectory {
                summary.directFolders += 1
            } else {
                summary.directFiles += 1
            }
            if let date = item.modified {
                recent.append((child.lastPathComponent, date))
            }
        }
        summary.recent = Array(recent.sorted { $0.date > $1.date }.prefix(5))
        summary.totalSize = FolderSizeCenter.canAutoMeasure(url)
            ? FolderSizeCenter.measuredSize(for: url) : nil
        return summary
    }

    /// 检查器里的信息分组：一张深色玻璃卡 + 小标题 + 若干行。
    /// 和左侧栏的「分组小标题 + 图标行」保持同一套节奏。
    private func infoCard(title: String, rows: NSStackView, footnote: NSView? = nil) -> NSView {
        let card = FGCardView(radius: 12, fill: FGTheme.overlay(0.042),
                              border: FGTheme.overlay(0.065))
        let titleLabel = FGTheme.sectionLabel(title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let body = NSStackView(views: [titleLabel, rows])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 9
        body.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            body.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        if let footnote {
            footnote.translatesAutoresizingMaskIntoConstraints = false
            body.addArrangedSubview(footnote)
        }
        return card
    }

    private func makeInfoRow(_ title: String, _ value: String) -> NSView {
        let valueLabel = FGTheme.label(value, size: 11, color: FGTheme.textDim)
        valueLabel.maximumNumberOfLines = 3
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return makeInfoRow(title, valueView: valueLabel)
    }

    private func makeInfoRow(_ title: String, valueView: NSView, alignTop: Bool = false) -> NSView {
        let titleLabel = FGTheme.label(title, size: 10, color: FGTheme.textFaint)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let row = NSStackView(views: [titleLabel, valueView])
        row.orientation = .horizontal
        row.alignment = alignTop ? .top : .firstBaseline
        row.spacing = 10
        return row
    }

    private func makeRecentRow(name: String, date: Date) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = FGTheme.accent.withAlphaComponent(0.55).cgColor
        dot.layer?.cornerRadius = 2
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 4).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 4).isActive = true
        let nameLabel = FGTheme.label(name, size: 10.5, color: FGTheme.textDim)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let dateLabel = FGTheme.label(FileItem.dateFormatter.string(from: date), size: 9.5,
                                      color: FGTheme.textFaint)
        dateLabel.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [dot, nameLabel, dateLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    /// 文件夹信息卡：既用于「选中一个文件夹」，也用于「当前目录没选中任何东西」。
    private func showFolderDetails(url: URL) {
        let folderName = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        iconView.image = FGTheme.symbol("folder.fill", size: 40)
        iconView.contentTintColor = FGTheme.accent
        nameLabel.stringValue = folderName
        metaLabel.stringValue = "文件夹 · 统计中…"

        loadToken += 1
        let token = loadToken

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10

        let itemsValue = FGTheme.label("统计中…", size: 11, color: FGTheme.textDim)
        itemsValue.maximumNumberOfLines = 3
        itemsValue.lineBreakMode = .byTruncatingMiddle
        let sizeValue = FGTheme.label("统计中…", size: 11, color: FGTheme.textDim)
        sizeValue.maximumNumberOfLines = 2
        sizeValue.lineBreakMode = .byTruncatingMiddle

        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 7
        rows.addArrangedSubview(makeInfoRow("种类", "文件夹"))
        rows.addArrangedSubview(makeInfoRow("项目", valueView: itemsValue))
        rows.addArrangedSubview(makeInfoRow("大小", valueView: sizeValue))
        rows.addArrangedSubview(makeInfoRow("位置", url.deletingLastPathComponent().path))
        // 选中磁盘卷根时给出总容量 / 可用空间；普通目录读不到这些属性。
        var capacityFootnote: NSView?
        if let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = values.volumeTotalCapacity, total > 0 {
            let available = Int64(values.volumeAvailableCapacity ?? 0)
            let used = Int64(total) - available
            let format: (Int64) -> String = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let ratio = CGFloat(used) / CGFloat(max(total, 1))
            let capacityText = FGTheme.label("已用 \(format(used)) / 共 \(format(Int64(total)))",
                                             size: 11, color: FGTheme.textDim)
            capacityText.lineBreakMode = .byTruncatingTail
            let bar = FGBarView(fraction: ratio, tint: FGTheme.lavender)
            bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
            let capacityStack = NSStackView(views: [capacityText, bar])
            capacityStack.orientation = .vertical
            capacityStack.alignment = .leading
            capacityStack.spacing = 6
            bar.widthAnchor.constraint(equalTo: capacityText.widthAnchor).isActive = true
            rows.addArrangedSubview(makeInfoRow("容量", valueView: capacityStack, alignTop: true))
            let free = FGTheme.label("可用 \(format(available))", size: 10, color: FGTheme.textFaint)
            free.font = FGTheme.mono(10)
            capacityFootnote = free
        }
        let overviewCard = infoCard(title: "概览", rows: rows, footnote: capacityFootnote)
        stack.addArrangedSubview(overviewCard)
        overviewCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let times = NSStackView()
        times.orientation = .vertical
        times.alignment = .leading
        times.spacing = 7
        let timeCard = infoCard(title: "时间", rows: times)
        stack.addArrangedSubview(timeCard)
        timeCard.widthAnchor.constraint(equalTo: overviewCard.widthAnchor).isActive = true

        let recentStack = NSStackView()
        recentStack.orientation = .vertical
        recentStack.alignment = .leading
        recentStack.spacing = 6
        let placeholder = FGTheme.label("统计中…", size: 10.5, color: FGTheme.textFaint)
        recentStack.addArrangedSubview(placeholder)
        let recentCard = infoCard(title: "内容速览", rows: recentStack,
                                  footnote: FGTheme.label("最近修改的 5 项", size: 9.5, color: FGTheme.textFaint))
        stack.addArrangedSubview(recentCard)
        recentCard.widthAnchor.constraint(equalTo: overviewCard.widthAnchor).isActive = true

        let hint = FGTheme.label("双击进入；在右侧列表选中文件可预览内容", size: 10, color: FGTheme.textFaint)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        stack.addArrangedSubview(hint)

        // 顶部对齐：信息卡不该被拉伸到底部，留白交给容器。
        replaceContent(with: stack, pinBottom: false)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = PreviewViewController.folderSummary(for: url)
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                if summary.readable {
                    itemsValue.stringValue = "\(summary.directCount) 项（\(summary.directFolders) 个文件夹 / \(summary.directFiles) 个文件）"
                    sizeValue.stringValue = summary.totalSize.map {
                        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + "（含子文件夹）"
                    } ?? "—"
                    self.metaLabel.stringValue = "文件夹 · \(summary.directCount) 项"
                } else {
                    itemsValue.stringValue = "无法读取（可能需要授权）"
                    sizeValue.stringValue = "—"
                    self.metaLabel.stringValue = "文件夹"
                }
                if let modified = summary.modified {
                    times.addArrangedSubview(self.makeInfoRow("修改",
                        FileItem.dateFormatter.string(from: modified)))
                }
                if let created = summary.created {
                    times.addArrangedSubview(self.makeInfoRow("创建",
                        FileItem.dateFormatter.string(from: created)))
                }
                recentStack.arrangedSubviews.forEach {
                    recentStack.removeArrangedSubview($0)
                    $0.removeFromSuperview()
                }
                if summary.recent.isEmpty {
                    recentStack.addArrangedSubview(FGTheme.label("没有可显示的最近项目", size: 10.5, color: FGTheme.textFaint))
                } else {
                    for entry in summary.recent {
                        recentStack.addArrangedSubview(self.makeRecentRow(name: entry.name, date: entry.date))
                    }
                }
            }
        }
    }

    private func showMultiple(_ selection: [FileItem]) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        for item in selection.prefix(8) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let icon = NSImageView()
            icon.image = FGIconCache.shared.rawFileIcon(for: item.url)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
            let label = FGTheme.label(item.name, size: 11, color: FGTheme.textDim)
            row.addArrangedSubview(icon)
            row.addArrangedSubview(label)
            stack.addArrangedSubview(row)
        }
        if selection.count > 8 {
            stack.addArrangedSubview(FGTheme.label("还有 \(selection.count - 8) 项…", size: 10.5, color: FGTheme.textFaint))
        }
        let summary = FGTheme.label("共 \(selection.count) 项 · 多选模式", size: 10, color: FGTheme.textFaint)
        let card = infoCard(title: "已选择", rows: stack, footnote: summary)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            card.topAnchor.constraint(equalTo: container.topAnchor)
        ])
        replaceContent(with: container)
    }

    private func showVideo(_ item: FileItem) {
        let videos = siblings.filter(\.isVideo)
        let index = videos.firstIndex(of: item) ?? 0

        let card = FGGlassPanel(radius: 10, fill: FGTheme.shade(0.55))
        card.translatesAutoresizingMaskIntoConstraints = false

        let thumb = NSImageView()
        thumb.translatesAutoresizingMaskIntoConstraints = false
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 9
        thumb.layer?.masksToBounds = true

        let playButton = NSButton()
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.isBordered = false
        playButton.bezelStyle = .regularSquare
        playButton.title = ""
        playButton.image = FGTheme.symbol("play.fill", size: 26, weight: .bold)
        playButton.contentTintColor = .white
        playButton.wantsLayer = true
        playButton.layer?.backgroundColor = FGTheme.accentDeep.withAlphaComponent(0.88).cgColor
        playButton.layer?.cornerRadius = 24
        playButton.layer?.borderWidth = 1
        playButton.layer?.borderColor = FGTheme.overlay(0.28).cgColor
        playButton.target = self
        playButton.action = #selector(playCurrent)

        let badge = FGTheme.label("", size: 10, weight: .medium, color: FGTheme.textDim)
        badge.translatesAutoresizingMaskIntoConstraints = false
        let playlistCount = videos.count
        badge.stringValue = playlistCount > 1
            ? "内置播放器 · \(playlistCount) 个视频 · 第 \(index + 1) 集"
            : "内置播放器 · 同目录仅 1 个视频"

        let hint = FGTheme.label("双击文件或点播放，打开独立播放器窗口；右侧可直接选集", size: 10, color: FGTheme.textFaint)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping

        card.addSubview(thumb)
        card.addSubview(playButton)
        card.addSubview(badge)
        card.addSubview(hint)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            card.topAnchor.constraint(equalTo: container.topAnchor),
            card.heightAnchor.constraint(equalToConstant: 250),

            thumb.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            thumb.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            thumb.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            thumb.heightAnchor.constraint(equalToConstant: 172),

            playButton.centerXAnchor.constraint(equalTo: thumb.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: thumb.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 48),
            playButton.heightAnchor.constraint(equalToConstant: 48),

            badge.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            badge.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            hint.topAnchor.constraint(equalTo: badge.bottomAnchor, constant: 3)
        ])
        replaceContent(with: container)

        let token = loadToken
        loadThumbnail(for: item.url, size: CGSize(width: 640, height: 360), token: token) { image in
            thumb.image = image
        }
    }

    @objc private func playCurrent() {
        guard let item = items.first else { return }
        onPlay?(item, siblings)
    }

    private func showImage(_ item: FileItem) {
        let preview = FGImagePreview()
        preview.translatesAutoresizingMaskIntoConstraints = false

        let toolbar = NSView()
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let prev = FGButton(symbol: "chevron.left", tooltip: "上一张", size: 26)
        let next = FGButton(symbol: "chevron.right", tooltip: "下一张", size: 26)
        let fit = FGButton(symbol: "arrow.up.left.and.arrow.down.right", tooltip: "适应窗口", size: 26)
        let actual = FGButton(symbol: "1.magnifyingglass", tooltip: "实际大小", size: 26)
        let rotate = FGButton(symbol: "rotate.right", tooltip: "向右旋转", size: 26)
        prev.target = self; prev.action = #selector(prevItem)
        next.target = self; next.action = #selector(nextItem)
        fit.target = preview; fit.action = #selector(FGImagePreview.fitToWindow)
        actual.target = preview; actual.action = #selector(FGImagePreview.actualSize)
        rotate.target = preview; rotate.action = #selector(FGImagePreview.rotateRight)

        let controls = NSStackView(views: [prev, next, fit, actual, rotate])
        controls.orientation = .horizontal
        controls.spacing = 5
        controls.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(controls)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(preview)
        container.addSubview(toolbar)
        let barHeight: CGFloat = 38

        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            preview.topAnchor.constraint(equalTo: container.topAnchor),
            preview.bottomAnchor.constraint(equalTo: toolbar.topAnchor),

            toolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: barHeight),

            controls.centerXAnchor.constraint(equalTo: toolbar.centerXAnchor),
            controls.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: 6)
        ])
        replaceContent(with: container)

        let token = loadToken
        preview.load(url: item.url, token: token) { [weak self] image, pixelSize in
            guard let self, self.loadToken == token else { return }
            preview.apply(image: image)
            if let pixelSize, let exif = self.exifSummary(url: item.url, pixelSize: pixelSize) {
                self.metaLabel.stringValue = self.metaText(for: item) + " · " + exif
            }
        }
    }

    @objc private func prevItem() { onStep?(-1) }
    @objc private func nextItem() { onStep?(1) }

    private func exifSummary(url: URL, pixelSize: CGSize) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return "\(Int(pixelSize.width))×\(Int(pixelSize.height))"
        }
        var parts = ["\(Int(pixelSize.width))×\(Int(pixelSize.height))"]
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let focal = exif[kCGImagePropertyExifFocalLength] as? Double { parts.append("\(Int(focal))mm") }
            if let fNumber = exif[kCGImagePropertyExifFNumber] as? Double { parts.append(String(format: "f/%.1f", fNumber)) }
            if let exposure = exif[kCGImagePropertyExifExposureTime] as? Double {
                parts.append(exposure < 1 ? "1/\(Int(1 / max(exposure, 0.0001)))s" : String(format: "%.1fs", exposure))
            }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { parts.append("ISO \(iso)") }
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let model = tiff[kCGImagePropertyTIFFModel] as? String {
            parts.append(model)
        }
        return parts.joined(separator: " · ")
    }

    private func showPDF(_ item: FileItem) {
        let token = loadToken
        let url = item.url
        // PDFDocument 解析大文件可能要几十毫秒：放到后台队列，别在方向键切换时卡主线程。
        DispatchQueue.global(qos: .userInitiated).async {
            let document = PDFDocument(url: url)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadToken == token else { return }
                guard let document else {
                    self.showGeneric(item)
                    return
                }
                let pdf = PDFView()
                pdf.translatesAutoresizingMaskIntoConstraints = false
                pdf.document = document
                pdf.autoScales = true
                pdf.displayMode = .singlePageContinuous
                pdf.displaysPageBreaks = false
                pdf.backgroundColor = FGTheme.bgLift.withAlphaComponent(0.5)
                pdf.wantsLayer = true
                pdf.layer?.cornerRadius = 10
                pdf.layer?.masksToBounds = true
                self.replaceContent(with: pdf)

                let pageCount = document.pageCount
                self.metaLabel.stringValue = self.metaText(for: item) + " · \(pageCount) 页"
            }
        }
    }

    private func showText(_ item: FileItem) {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textColor = FGTheme.text
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        replaceContent(with: scroll)

        let token = loadToken
        let url = item.url
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? Data(contentsOf: url, options: .mappedIfSafe))?.prefix(2_000_000) ?? Data()
            let text = String(data: data, encoding: .utf8)
                ?? String(data: Data(data), encoding: .isoLatin1)
                ?? "（无法以文本方式读取）"
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadToken == token else { return }
                textView.string = String(text)
                self.metaLabel.stringValue = self.metaText(for: item) + " · \(text.count) 字符"
            }
        }
    }

    private func showGeneric(_ item: FileItem) {
        let card = FGGlassPanel(radius: 10, fill: FGTheme.shade(0.50))
        card.translatesAutoresizingMaskIntoConstraints = false

        let thumb = NSImageView()
        thumb.translatesAutoresizingMaskIntoConstraints = false
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 9
        thumb.layer?.masksToBounds = true

        let hint = FGTheme.label("此类型没有内建预览，可用 Quick Look 缩略图或默认应用打开。", size: 10, color: FGTheme.textFaint)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping

        let open = FGButton(symbol: "arrow.up.forward.app", tooltip: "用默认应用打开", size: 26)
        open.target = self
        open.action = #selector(openExternally)

        card.addSubview(thumb)
        card.addSubview(hint)
        card.addSubview(open)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            card.topAnchor.constraint(equalTo: container.topAnchor),
            card.heightAnchor.constraint(equalToConstant: 246),

            thumb.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            thumb.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            thumb.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            thumb.heightAnchor.constraint(equalToConstant: 170),

            open.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            open.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),

            hint.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: open.leadingAnchor, constant: -8),
            hint.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 10)
        ])
        replaceContent(with: container)

        let token = loadToken
        loadThumbnail(for: item.url, size: CGSize(width: 600, height: 340), token: token) { image in
            thumb.image = image
        }
    }

    private func loadThumbnail(for url: URL, size: CGSize, token: Int, completion: @escaping (NSImage?) -> Void) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                completion(representation?.nsImage)
            }
        }
    }

    @objc private func openExternally() {
        guard let item = items.first else { return }
        NSWorkspace.shared.open(item.url)
    }

    @objc private func reveal() {
        guard let item = items.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}

final class FGImagePreview: NSView {
    private let scroll = NSScrollView()
    private let imageView = NSImageView()
    private var baseImage: NSImage?
    private var rotation: CGFloat = 0
    private var autoFit = true
    private var lastFitSize = CGSize.zero
    private var loadToken = 0
    private var lastShowSignature = ""
    private var lastShowTime: CFAbsoluteTime = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = FGTheme.shade(0.55).cgColor
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 8
        scroll.backgroundColor = .clear

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageFrameStyle = .none
        scroll.documentView = imageView
        addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        if autoFit, bounds.size != lastFitSize, baseImage != nil {
            lastFitSize = bounds.size
            fitToWindow()
        }
    }

    func load(url: URL, token: Int, completion: @escaping (NSImage?, CGSize?) -> Void) {
        loadToken = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = NSImage(contentsOf: url)
            var pixelSize: CGSize?
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = props[kCGImagePropertyPixelWidth] as? Int,
               let height = props[kCGImagePropertyPixelHeight] as? Int {
                pixelSize = CGSize(width: width, height: height)
            }
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                self.baseImage = image
                completion(image, pixelSize)
            }
        }
    }

    func apply(image: NSImage?) {
        imageView.image = image
        guard let image else { return }
        let size = image.size
        imageView.frame = NSRect(origin: .zero, size: size)
        autoFit = true
        lastFitSize = .zero
        fitToWindow()
    }

    @objc func fitToWindow() {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0,
              bounds.width > 20, bounds.height > 20 else { return }
        let scale = min((bounds.width - 20) / image.size.width, (bounds.height - 20) / image.size.height)
        scroll.magnification = min(max(scale, 0.05), 1.6)
        autoFit = true
        centerDocument()
    }

    @objc func actualSize() {
        guard imageView.image != nil else { return }
        autoFit = false
        scroll.magnification = 1
        centerDocument()
    }

    @objc func rotateRight() {
        guard let base = baseImage else { return }
        rotation += .pi / 2
        let size = abs(sin(rotation)) > 0.5
            ? NSSize(width: base.size.height, height: base.size.width)
            : base.size
        let rotated = NSImage(size: size)
        rotated.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: rotation)
            base.draw(in: NSRect(x: -base.size.width / 2, y: -base.size.height / 2,
                                 width: base.size.width, height: base.size.height))
        }
        rotated.unlockFocus()
        imageView.image = rotated
        imageView.frame = NSRect(origin: .zero, size: size)
        lastFitSize = .zero
        fitToWindow()
    }

    private func centerDocument() {
        guard let image = imageView.image else { return }
        let clip = scroll.contentView.bounds.size
        let scale = scroll.magnification
        let visibleW = clip.width / scale
        let visibleH = clip.height / scale
        let x = max(0, (image.size.width - visibleW) / 2)
        let y = max(0, (image.size.height - visibleH) / 2)
        scroll.contentView.scroll(to: NSPoint(x: x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

final class RemotePreviewWindowController: NSWindowController {
    init(item: FileItem, title: String) {
        let preview = PreviewViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.appearance = FGTheme.windowAppearance
        window.backgroundColor = FGTheme.opaqueBG
        window.minSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.contentViewController = preview
        super.init(window: window)
        window.center()
        preview.show(selection: [item], siblings: [item], directory: item.url.deletingLastPathComponent())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
