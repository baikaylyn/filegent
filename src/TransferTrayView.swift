import AppKit

extension Notification.Name {
    static let fgTransferTrayChanged = Notification.Name("FGTransferTrayChanged")
}

/// 应用内的临时中转站：拖进来的文件先寄存在这里，再复制 / 移动到当前目录。
/// 只存 URL，不复制文件本身；切换窗格、切外观都不会丢。
final class FGTrayStore {
    static let shared = FGTrayStore()

    private(set) var urls: [URL] = []

    private func notify() {
        NotificationCenter.default.post(name: .fgTransferTrayChanged, object: nil)
    }

    func add(_ newURLs: [URL]) {
        let fm = FileManager.default
        var changed = false
        for url in newURLs {
            let standardized = url.standardizedFileURL
            guard fm.fileExists(atPath: standardized.path) else { continue }
            guard !urls.contains(where: { $0.standardizedFileURL.path == standardized.path }) else { continue }
            urls.append(standardized)
            changed = true
        }
        if changed { notify() }
    }

    func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        let before = urls.count
        urls.removeAll { $0.standardizedFileURL.path == path }
        if urls.count != before { notify() }
    }

    func remove(_ urlsToRemove: [URL]) {
        let paths = Set(urlsToRemove.map { $0.standardizedFileURL.path })
        let before = urls.count
        urls.removeAll { paths.contains($0.standardizedFileURL.path) }
        if urls.count != before { notify() }
    }

    func clear() {
        guard !urls.isEmpty else { return }
        urls.removeAll()
        notify()
    }
}

/// 检查器底部的「文件中转站」卡片。
final class FGTransferTrayView: NSView {
    var onCopy: (() -> Void)?
    var onMove: (() -> Void)?
    var onClear: (() -> Void)?
    var onRemove: ((URL) -> Void)?

    private let card = FGCardView(radius: 12, fill: FGTheme.overlay(0.042), border: FGTheme.overlay(0.065))
    private let titleLabel = FGTheme.label("文件中转站", size: 11.5, weight: .semibold, color: FGTheme.text)
    private let countLabel = FGTheme.label("", size: 9.5, weight: .medium, color: FGTheme.accent)
    private let subtitleLabel = FGTheme.label("拖文件到这里，稍后放到当前目录", size: 9.5, color: FGTheme.textFaint)
    private let dropZone = FGTransferDropZone()
    private let scroll = NSScrollView()
    private let rowsStack = NSStackView()
    private let emptyLabel = FGTheme.label("拖文件到这里", size: 10, color: FGTheme.textFaint)
    private let clearButton = FGButton(symbol: "trash", tooltip: "清空中转站", size: 22,
                                       tint: FGTheme.textFaint, hoverTint: FGTheme.danger)
    private let copyButton = FGSmallActionButton(title: "复制到当前目录", tint: FGTheme.accent, filled: true)
    private let moveButton = FGSmallActionButton(title: "移动到当前目录", tint: FGTheme.textDim, filled: false)

    private var items: [URL] = []
    private var destination: URL?
    private var busy = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        build()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        dropZone.translatesAutoresizingMaskIntoConstraints = false
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        moveButton.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [titleLabel, countLabel, spacer, clearButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        let buttons = NSStackView(views: [copyButton, moveButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 6
        buttons.distribution = .fillEqually
        buttons.translatesAutoresizingMaskIntoConstraints = false

        [header, subtitleLabel, dropZone, buttons].forEach { card.addSubview($0) }

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        dropZone.addSubview(scroll)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 2
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        let document = FGFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rowsStack)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: document.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        dropZone.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            header.heightAnchor.constraint(equalToConstant: 22),

            subtitleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 1),

            dropZone.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            dropZone.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            dropZone.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 7),
            dropZone.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -7),

            scroll.leadingAnchor.constraint(equalTo: dropZone.leadingAnchor, constant: 7),
            scroll.trailingAnchor.constraint(equalTo: dropZone.trailingAnchor, constant: -7),
            scroll.topAnchor.constraint(equalTo: dropZone.topAnchor, constant: 5),
            scroll.bottomAnchor.constraint(equalTo: dropZone.bottomAnchor, constant: -5),

            emptyLabel.centerXAnchor.constraint(equalTo: dropZone.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: dropZone.centerYAnchor),

            buttons.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            buttons.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            buttons.heightAnchor.constraint(equalToConstant: 24)
        ])

        clearButton.target = self
        clearButton.action = #selector(clearTapped)
        copyButton.target = self
        copyButton.action = #selector(copyTapped)
        moveButton.target = self
        moveButton.action = #selector(moveTapped)
        dropZone.onDrop = { [weak self] urls in
            FGTrayStore.shared.add(urls)
            self?.reload()
        }
    }

    func setDestination(_ url: URL?) {
        destination = url
        subtitleLabel.stringValue = url.map { "拖文件到这里，稍后放到「\($0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent)」" }
            ?? "拖文件到这里，稍后放到当前目录"
    }

    func setBusy(_ value: Bool) {
        busy = value
        refreshButtons()
    }

    func reload() {
        items = FGTrayStore.shared.urls
        countLabel.stringValue = items.isEmpty ? "" : "\(items.count) 项"
        emptyLabel.isHidden = !items.isEmpty
        scroll.isHidden = items.isEmpty

        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for url in items {
            let row = FGTransferRowView(url: url)
            row.onRemove = { [weak self] url in
                FGTrayStore.shared.remove(url)
                self?.reload()
            }
            rowsStack.addArrangedSubview(row)
            row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        refreshButtons()
    }

    private func refreshButtons() {
        copyButton.isEnabled = !items.isEmpty && destination != nil && !busy
        moveButton.isEnabled = !items.isEmpty && destination != nil && !busy
        clearButton.isEnabled = !items.isEmpty && !busy
        alphaValue = busy ? 0.72 : 1.0
    }

    @objc private func clearTapped() { FGTrayStore.shared.clear() }
    @objc private func copyTapped() { onCopy?() }
    @objc private func moveTapped() { onMove?() }
}

/// 虚线拖放区：只负责接收文件 URL，视觉上比普通 input 更像一个「托盘」。
final class FGTransferDropZone: NSView {
    var onDrop: (([URL]) -> Void)?

    private var highlighted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 8
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        (highlighted ? FGTheme.accent.withAlphaComponent(0.10) : FGTheme.overlay(0.018)).setFill()
        path.fill()

        let border = highlighted ? FGTheme.accent.withAlphaComponent(0.65) : FGTheme.strokeStrong
        border.setStroke()
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        path.stroke()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard urls(from: sender).isEmpty == false else { return [] }
        highlighted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlighted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        urls(from: sender).isEmpty == false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropped = urls(from: sender)
        highlighted = false
        guard !dropped.isEmpty else { return false }
        onDrop?(dropped)
        return true
    }

    private func urls(from sender: NSDraggingInfo) -> [URL] {
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            return urls
        }
        return []
    }
}

/// 中转站里的一行：图标 + 文件名 + 删除；按住行拖出去可把文件复制到 Finder / 其他窗格。
final class FGTransferRowView: NSView, NSDraggingSource {
    var onRemove: ((URL) -> Void)?
    private let url: URL
    private let icon = NSImageView()
    private let nameLabel: NSTextField
    private let removeButton = NSButton()
    private var mouseDownPoint: NSPoint?
    private var hovering = false {
        didSet { updateBackground() }
    }

    init(url: URL) {
        self.url = url
        self.nameLabel = FGTheme.label(url.lastPathComponent, size: 10.5, color: FGTheme.textDim)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous

        icon.image = FGTheme.paddedIcon(NSWorkspace.shared.icon(forFile: url.path), size: 18, inset: 2)
        icon.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.isBordered = false
        removeButton.bezelStyle = .inline
        removeButton.image = FGTheme.symbol("xmark.circle.fill", size: 11)
        removeButton.contentTintColor = FGTheme.textFaint
        removeButton.toolTip = "从中转站移除"
        removeButton.target = self
        removeButton.action = #selector(removeTapped)

        [icon, nameLabel, removeButton].forEach { addSubview($0) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -4),

            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 16),
            removeButton.heightAnchor.constraint(equalToConstant: 16)
        ])
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func updateBackground() {
        layer?.backgroundColor = hovering ? FGTheme.overlay(0.055).cgColor : NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        mouseDownPoint = nil

        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let size: CGFloat = 32
        let image = FGTheme.paddedIcon(NSWorkspace.shared.icon(forFile: url.path), size: size, inset: 3)
        item.setDraggingFrame(NSRect(x: 0, y: 0, width: size, height: size), contents: image)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    @objc private func removeTapped() { onRemove?(url) }
}

/// 小号文字按钮：用于中转站的复制 / 移动，系统圆角按钮在深色玻璃上太抢。
final class FGSmallActionButton: NSButton {
    private let tint: NSColor
    private let filled: Bool
    private var tracking: NSTrackingArea?

    init(title: String, tint: NSColor, filled: Bool) {
        self.tint = tint
        self.filled = filled
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: FGTheme.font(10.5, .medium),
            .foregroundColor: tint
        ])
        applyBackground(hover: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1.0 : 0.55 }
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 20, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { applyBackground(hover: true) }
    override func mouseExited(with event: NSEvent) { applyBackground(hover: false) }

    private func applyBackground(hover: Bool) {
        layer?.backgroundColor = (filled
            ? tint.withAlphaComponent(hover ? 0.26 : 0.16)
            : FGTheme.overlay(hover ? 0.09 : 0.04)).cgColor
        layer?.borderWidth = filled ? 0 : 1
        layer?.borderColor = FGTheme.stroke.cgColor
    }
}

/// 让滚动内容从顶部开始排版。
final class FGFlippedView: NSView {
    override var isFlipped: Bool { true }
}
