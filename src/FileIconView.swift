import AppKit
import QuickLookThumbnailing

/// 图标视图：自绘网格，沿用与列表相同的选择 / 剪贴板 / 键盘行为。
final class FileIconView: NSView {
    static let cellWidth: CGFloat = 116
    static let cellHeight: CGFloat = 122

    private let content = NSView()
    private var cellViews: [Int: FileIconCellView] = [:]
    private var recycledCells: [FileIconCellView] = []
    private(set) var items: [FileItem] = []
    private var offset: CGFloat = 0
    private var scrollTarget: CGFloat = 0
    private var scrollTimer: Timer?
    /// 底部 6% 渐隐，最后一行不会硬切在边上；露出的是窗格自己的极光底。
    private let bottomFade = CAGradientLayer()
    private var bandView: NSView?
    private var bandOrigin: NSPoint?
    private var bandBaseSelection = IndexSet()
    private var pressPoint: NSPoint?
    private var pressIndex = -1
    private var draggingStarted = false

    var paneID = ""
    /// 窗格强调色：多窗格时每个窗格一种颜色。
    var accentColor: NSColor = FGTheme.accent { didSet { needsDisplay = true } }
    var fileUndoManager: UndoManager?
    override var undoManager: UndoManager? { fileUndoManager }
    private(set) var selectedRowIndexes = IndexSet()
    var selectedRow: Int { selectedRowIndexes.first ?? -1 }
    private(set) var clickedRow = -1

    var onDelete: (() -> Void)?
    var onOpen: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCut: (() -> Void)?
    var onPaste: (() -> Void)?
    var onActivate: ((Int) -> Void)?
    var onDropURLs: (([URL]) -> Void)?
    var onDropTransfer: (([URL], NSDragOperation, String?) -> Bool)?
    var onSelectionChange: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        bottomFade.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor]
        bottomFade.locations = [0, 0.06, 1]
        bottomFade.startPoint = CGPoint(x: 0.5, y: 0.0)
        bottomFade.endPoint = CGPoint(x: 0.5, y: 1.0)
        // 不再用整层 mask 做底部渐隐：它会把这层的子视图（尤其是文字）重复合成一次，
        // 浅色模式下看起来就是名字下面拖着一层灰影。
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var columnCount: Int {
        max(1, Int(floor((bounds.width - 12) / Self.cellWidth)))
    }

    private var rowCount: Int {
        guard !items.isEmpty else { return 0 }
        return Int(ceil(Double(items.count) / Double(columnCount)))
    }

    func reloadData(items: [FileItem]) {
        self.items = items
        cellViews.values.forEach { $0.removeFromSuperview() }
        cellViews.removeAll()
        selectedRowIndexes = IndexSet()
        offset = 0
        scrollTarget = 0
        scrollTimer?.invalidate()
        scrollTimer = nil
        needsLayout = true
        updateSelectionAppearance()
    }

    func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        selectedRowIndexes = extend ? selectedRowIndexes.union(indexes) : indexes
        updateSelectionAppearance()
        onSelectionChange?()
    }

    func deselectAll(_ sender: Any?) {
        selectedRowIndexes = IndexSet()
        updateSelectionAppearance()
        onSelectionChange?()
    }

    func scrollRowToVisible(_ row: Int) {
        guard row >= 0 else { return }
        let gridRow = row / columnCount
        let top = CGFloat(gridRow) * Self.cellHeight
        if top < offset {
            offset = top
        } else if top + Self.cellHeight > offset + bounds.height {
            offset = top + Self.cellHeight - bounds.height
        }
        clampOffset()
        scrollTarget = offset
        needsLayout = true
    }

    override func layout() {
        super.layout()
        bottomFade.frame = bounds
        let columns = columnCount
        syncVisibleCells()
        for (index, cell) in cellViews {
            let column = index % columns
            let row = index / columns
            cell.frame = NSRect(x: 6 + CGFloat(column) * Self.cellWidth,
                                y: CGFloat(row) * Self.cellHeight - offset,
                                width: Self.cellWidth, height: Self.cellHeight)
        }
        clampOffset()
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        scrollTarget = min(max(0, scrollTarget - delta), maximumOffset)
        startScrollAnimation()
    }

    private var maximumOffset: CGFloat {
        max(0, CGFloat(rowCount) * Self.cellHeight - bounds.height)
    }

    private func startScrollAnimation() {
        guard scrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let distance = self.scrollTarget - self.offset
            if abs(distance) < 0.6 {
                self.offset = self.scrollTarget
                self.scrollTimer?.invalidate()
                self.scrollTimer = nil
            } else {
                self.offset += distance * 0.20
            }
            self.clampOffset()
            self.needsLayout = true
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
    }

    deinit {
        scrollTimer?.invalidate()
    }

    private func syncVisibleCells() {
        guard !items.isEmpty else {
            cellViews.values.forEach { $0.removeFromSuperview() }
            cellViews.removeAll()
            return
        }
        let columns = columnCount
        let firstRow = max(0, Int(floor(offset / Self.cellHeight)) - 1)
        let lastRow = Int(ceil((offset + bounds.height) / Self.cellHeight)) + 1
        let first = firstRow * columns
        let last = min(items.count - 1, (lastRow + 1) * columns - 1)
        guard first <= last else { return }

        for key in cellViews.keys where key < first || key > last {
            if let cell = cellViews.removeValue(forKey: key) {
                cell.removeFromSuperview()
                recycledCells.append(cell)
            }
        }
        for index in first...last {
            if let cell = cellViews[index] {
                cell.update(item: items[index])
                cell.accentColor = accentColor
                continue
            }
            let cell: FileIconCellView
            if let reused = recycledCells.popLast() {
                cell = reused
                cell.update(item: items[index])
            } else {
                cell = FileIconCellView(item: items[index])
            }
            cell.accentColor = accentColor
            cellViews[index] = cell
            addSubview(cell)
        }
        updateSelectionAppearance()
    }

    private func clampOffset() {
        offset = min(max(0, offset), maximumOffset)
        scrollTarget = min(max(0, scrollTarget), maximumOffset)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressPoint = nil
        pressIndex = -1
        draggingStarted = false
        let point = convert(event.locationInWindow, from: nil)
        let index = index(at: point)
        guard index >= 0 else {
            bandBaseSelection = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
                ? selectedRowIndexes : IndexSet()
            if !event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.command) {
                selectedRowIndexes = IndexSet()
                updateSelectionAppearance()
            }
            bandOrigin = point
            let band = NSView(frame: NSRect(origin: point, size: .zero))
            band.wantsLayer = true
            band.layer?.backgroundColor = accentColor.withAlphaComponent(0.07).cgColor
            band.layer?.borderColor = accentColor.withAlphaComponent(0.55).cgColor
            band.layer?.borderWidth = 1
            band.layer?.cornerRadius = 3
            addSubview(band, positioned: .above, relativeTo: nil)
            bandView = band
            return
        }
        pressPoint = point
        pressIndex = index
        if event.clickCount >= 2 {
            pressPoint = nil
            pressIndex = -1
            selectedRowIndexes = IndexSet(integer: index)
            updateSelectionAppearance()
            onSelectionChange?()
            onActivate?(index)
            return
        }
        if event.modifierFlags.contains(.command) {
            if selectedRowIndexes.contains(index) { selectedRowIndexes.remove(index) }
            else { selectedRowIndexes.insert(index) }
        } else if event.modifierFlags.contains(.shift), let anchor = selectedRowIndexes.first {
            selectedRowIndexes = IndexSet(integersIn: min(anchor, index)...max(anchor, index))
        } else {
            selectedRowIndexes = IndexSet(integer: index)
        }
        updateSelectionAppearance()
        onSelectionChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        if bandOrigin == nil, !draggingStarted, pressIndex >= 0, let start = pressPoint {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) >= 4,
               selectedRowIndexes.contains(pressIndex) {
                draggingStarted = true
                beginDragSession(with: event)
                return
            }
        }
        guard let origin = bandOrigin, let band = bandView else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let rect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                          width: abs(point.x - origin.x), height: abs(point.y - origin.y))
        band.frame = rect
        var hits = IndexSet()
        for (index, cell) in cellViews where cell.frame.intersects(rect) {
            hits.insert(index)
        }
        selectedRowIndexes = bandBaseSelection.union(hits)
        updateSelectionAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        pressPoint = nil
        pressIndex = -1
        draggingStarted = false
        if bandOrigin != nil {
            bandView?.removeFromSuperview()
            bandView = nil
            bandOrigin = nil
            onSelectionChange?()
            return
        }
        super.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = index(at: point)
        guard index >= 0 else { return }
        clickedRow = index
        if !selectedRowIndexes.contains(index) {
            selectedRowIndexes = IndexSet(integer: index)
            updateSelectionAppearance()
            onSelectionChange?()
        }
        if let menu = menuProvider?(index) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: onDelete?()
        case 36, 76: onOpen?()
        case 49: onQuickLook?()
        case 126: moveSelection(by: -columnCount)
        case 125: moveSelection(by: columnCount)
        case 123: moveSelection(by: -1)
        case 124: moveSelection(by: 1)
        default: super.keyDown(with: event)
        }
    }

    private func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        let current = selectedRow >= 0 ? selectedRow : 0
        let target = min(max(current + delta, 0), items.count - 1)
        selectedRowIndexes = IndexSet(integer: target)
        updateSelectionAppearance()
        onSelectionChange?()
        scrollRowToVisible(target)
    }

    private func index(at point: NSPoint) -> Int {
        for (index, cell) in cellViews where cell.frame.contains(point) {
            return index
        }
        return -1
    }

    private func updateSelectionAppearance() {
        for (index, cell) in cellViews {
            cell.isSelected = selectedRowIndexes.contains(index)
        }
    }

    private func restoreFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    @objc func copy(_ sender: Any?) { onCopy?(); restoreFocus() }
    @objc func cut(_ sender: Any?) { onCut?(); restoreFocus() }
    @objc func paste(_ sender: Any?) { onPaste?(); restoreFocus() }

    @objc func undo(_ sender: Any?) { fileUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { fileUndoManager?.redo() }

    override func selectAll(_ sender: Any?) {
        guard !items.isEmpty else { return }
        selectedRowIndexes = IndexSet(integersIn: 0..<items.count)
        updateSelectionAppearance()
        onSelectionChange?()
    }

    private func dropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        let hasSource = sender.draggingPasteboard.string(forType: fgPaneSourceType) != nil
        if hasSource, NSEvent.modifierFlags.contains(.option),
           sender.draggingSourceOperationMask.contains(.move) {
            return .move
        }
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fgReadDropURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let sourceID = sender.draggingPasteboard.string(forType: fgPaneSourceType)
        let operation: NSDragOperation = (sourceID != nil && NSEvent.modifierFlags.contains(.option))
            ? .move : .copy
        if let onDropTransfer {
            return onDropTransfer(urls, operation, sourceID)
        }
        onDropURLs?(urls)
        return true
    }

    private func dragFrame(for index: Int) -> NSRect {
        if let cell = cellViews[index] { return cell.frame }
        let columns = columnCount
        let column = index % columns
        let row = index / columns
        return NSRect(x: 6 + CGFloat(column) * Self.cellWidth,
                      y: CGFloat(row) * Self.cellHeight - offset,
                      width: Self.cellWidth, height: Self.cellHeight)
    }

    private func beginDragSession(with event: NSEvent) {
        let indexes = selectedRowIndexes
        let items = indexes.compactMap { index -> NSDraggingItem? in
            guard self.items.indices.contains(index) else { return nil }
            let url = self.items[index].url
            let pbItem = NSPasteboardItem()
            pbItem.setString(url.absoluteString, forType: .fileURL)
            pbItem.setString(url.path, forType: fgPanePathsType)
            if !paneID.isEmpty { pbItem.setString(paneID, forType: fgPaneSourceType) }
            let dragging = NSDraggingItem(pasteboardWriter: pbItem)
            let icon = fgDragIcon(for: url, size: 42)
            let cellFrame = dragFrame(for: index)
            let iconFrame = NSRect(x: cellFrame.midX - 21, y: cellFrame.midY - 21, width: 42, height: 42)
            dragging.setDraggingFrame(iconFrame, contents: icon)
            return dragging
        }
        guard !items.isEmpty else { return }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
}

extension FileIconView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move]
    }
}

final class FileIconCellView: NSView {
    /// 窗格强调色：由 FileIconView 下发。
    var accentColor: NSColor = FGTheme.accent { didSet { updateBackground(); if let item { configureIcon() } } }

    private let icon = NSImageView()
    private let nameLabel = FGTheme.label("", size: 11.5, weight: .regular)
    private var trackingArea: NSTrackingArea?
    private var hovering = false

    private var item: FileItem?

    var isSelected = false {
        didSet { updateBackground() }
    }

    init(item: FileItem) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10

        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(nameLabel)

        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 52),
            icon.heightAnchor.constraint(equalToConstant: 52),

            nameLabel.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            nameLabel.heightAnchor.constraint(lessThanOrEqualToConstant: 32)
        ])
        update(item: item)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(item: FileItem) {
        self.item = item
        nameLabel.stringValue = item.name
        icon.image = nil
        icon.contentTintColor = nil
        configureIcon()
    }

    private func configureIcon() {
        guard let item else { return }
        if item.isBrowsableDirectory {
            icon.image = FGTheme.symbol("folder.fill", size: 44)
            icon.contentTintColor = accentColor
            return
        }
        if item.isPackage {
            icon.image = FGTheme.paddedIcon(NSWorkspace.shared.icon(forFile: item.url.path), size: 52, inset: 7)
            return
        }
        let symbol: String
        let tint: NSColor
        switch true {
        case item.isImage: symbol = "photo.fill"; tint = FGTheme.fileImage
        case item.isVideo: symbol = "play.rectangle.fill"; tint = FGTheme.fileVideo
        case item.isAudio: symbol = "music.note"; tint = FGTheme.fileAudio
        case item.isPDF: symbol = "doc.richtext.fill"; tint = FGTheme.filePDF
        case item.isText: symbol = "doc.text.fill"; tint = FGTheme.textDim
        default:
            icon.image = FGTheme.paddedIcon(NSWorkspace.shared.icon(forFile: item.url.path), size: 52, inset: 7)
            return
        }
        icon.image = FGTheme.symbol(symbol, size: 40)
        icon.contentTintColor = tint

        if item.isImage || item.isVideo {
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: NSSize(width: 104, height: 104),
                                                       scale: 2, representationTypes: .thumbnail)
            let requestedURL = item.url
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
                guard let self, let image = representation?.nsImage else { return }
                DispatchQueue.main.async {
                    guard self.item?.url == requestedURL else { return }
                    self.icon.image = FGTheme.paddedIcon(image, size: 52, inset: 5)
                    self.icon.contentTintColor = nil
                }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateBackground() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateBackground() }

    private func updateLift() {
        let scale: CGFloat = (hovering && !isSelected) ? 1.035 : 1.0
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0))
        layer?.transform = CATransform3DMakeScale(scale, scale, 1)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = hovering ? 0.34 : 0
        layer?.shadowRadius = 13
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        CATransaction.commit()
    }

    private func updateBackground() {
        updateLift()
        if isSelected {
            layer?.backgroundColor = accentColor.withAlphaComponent(0.18).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = accentColor.withAlphaComponent(0.35).cgColor
        } else if hovering {
            layer?.backgroundColor = FGTheme.overlay(0.05).cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
        }
    }
}

extension FileIconView: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(cut(_:)):
            return !selectedRowIndexes.isEmpty
        case #selector(paste(_:)):
            return NSPasteboard.general.availableType(from: [.fileURL]) != nil
        case #selector(selectAll(_:)):
            return !items.isEmpty
        default:
            return true
        }
    }
}
