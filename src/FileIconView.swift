import AppKit
import QuartzCore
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
    /// 普通滚轮的落点；触控板精确滚动直接 1:1 跟手。
    private var wheelTarget: CGFloat = 0
    private var glideTarget: CGFloat?
    private var glideRate: Double = 17
    private var displayLink: CADisplayLink?
    private var lastTickTime: CFTimeInterval = 0
    private let maxOverscroll: CGFloat = 56
    /// 底部 6% 渐隐，最后一行不会硬切在边上；露出的是窗格自己的极光底。
    private let bottomFade = CAGradientLayer()
    private var bandView: NSView?
    private var bandOrigin: NSPoint?
    private var bandBaseSelection = IndexSet()
    private var pressPoint: NSPoint?
    private var pressIndex = -1
    private var draggingStarted = false
    private var marqueeCurrent: NSPoint?
    private var marqueeDidDrag = false
    private var marqueeScrollTimer: Timer?
    /// 框选过程中已经碰到的格子；滚出可视区也要保留。
    private var marqueeHits = IndexSet()
    /// Ctrl+右键按下后先挂起，拖动超过阈值才真正开始框选；没拖动仍按右键菜单处理。
    private var ctrlPendingPoint: NSPoint?

    /// 框选模式：从任意位置（包括文件格子）拖拽都画框，不再触发文件拖拽。
    var marqueeMode = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var onMarqueeFinished: (() -> Void)?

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
        cellViews.values.forEach {
            $0.resetForReuse()
            $0.removeFromSuperview()
        }
        cellViews.removeAll()
        recycledCells.forEach { $0.resetForReuse() }
        selectedRowIndexes = IndexSet()
        offset = 0
        wheelTarget = 0
        stopGlide()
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
        stopGlide()
        let gridRow = row / columnCount
        let top = CGFloat(gridRow) * Self.cellHeight
        if top < offset {
            offset = top
        } else if top + Self.cellHeight > offset + bounds.height {
            offset = top + Self.cellHeight - bounds.height
        }
        clampOffset()
        wheelTarget = offset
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
        if glideTarget == nil && !isOverscrolled { clampOffset() }
        if bandOrigin != nil { updateMarqueeSelection() }
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { return }
        let raw = event.scrollingDeltaY
        let phaseEnded = event.phase == .ended || event.phase == .cancelled
            || event.momentumPhase == .ended || event.momentumPhase == .cancelled
        guard raw != 0 || phaseEnded else { return }
        if event.hasPreciseScrollingDeltas {
            if glideTarget != nil { stopGlide() }
            applyPreciseScroll(delta: raw)
            if phaseEnded && isOverscrolled {
                startGlide(to: min(max(offset, 0), maximumOffset), rate: 20)
            }
        } else {
            let delta = raw * 10
            let maxOff = maximumOffset
            let base = min(max(glideTarget ?? offset, 0), maxOff)
            wheelTarget = min(max(0, base - delta), maxOff)
            startGlide(to: wheelTarget, rate: 17)
        }
    }

    private var maximumOffset: CGFloat {
        max(0, CGFloat(rowCount) * Self.cellHeight - bounds.height)
    }

    private var isOverscrolled: Bool { offset < 0 || offset > maximumOffset }

    private func applyPreciseScroll(delta: CGFloat) {
        let maxOff = maximumOffset
        let proposed = offset - delta
        if proposed < 0 {
            if offset <= 0 {
                // 已在顶部弹性区：delta > 0 继续往外拉（阻尼 0.35），delta < 0 往回带
                let over: CGFloat = delta > 0
                    ? min(maxOverscroll, -offset + delta * 0.35)
                    : max(0, -offset + delta)
                offset = -over
            } else {
                offset = 0
            }
        } else if proposed > maxOff {
            if offset >= maxOff {
                // 已在底部弹性区：delta < 0 继续往外拉，delta > 0 往回带
                let over: CGFloat = delta < 0
                    ? min(maxOverscroll, (offset - maxOff) + (-delta) * 0.35)
                    : max(0, (offset - maxOff) - delta)
                offset = maxOff + over
            } else {
                offset = maxOff
            }
        } else {
            offset = proposed
        }
        wheelTarget = min(max(offset, 0), maxOff)
        needsLayout = true
    }

    private func startGlide(to target: CGFloat, rate: Double) {
        glideRate = rate
        glideTarget = target
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(displayTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTickTime = 0
        }
    }

    private func stopGlide() {
        glideTarget = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func displayTick(_ link: CADisplayLink) {
        guard let target = glideTarget else { stopGlide(); return }
        let now = link.timestamp
        let dt: Double = lastTickTime == 0 ? 1.0 / 60.0 : min(max(now - lastTickTime, 1.0 / 240.0), 1.0 / 30.0)
        lastTickTime = now
        let distance = target - offset
        if abs(distance) < 0.35 {
            offset = target
            stopGlide()
        } else {
            offset += distance * CGFloat(1 - exp(-dt * glideRate))
        }
        needsLayout = true
    }

    deinit {
        displayLink?.invalidate()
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
                // 离开可视区不会再收到 mouseExited：先清掉悬停 / 选中 / 缩放阴影再入池。
                cell.resetForReuse()
                cell.removeFromSuperview()
                recycledCells.append(cell)
            }
        }
        for index in first...last {
            if let cell = cellViews[index] {
                cell.update(item: items[index])
                if !cell.accentColor.isEqual(accentColor) { cell.accentColor = accentColor }
                continue
            }
            let cell: FileIconCellView
            if let reused = recycledCells.popLast() {
                cell = reused
                cell.resetForReuse()
                cell.update(item: items[index])
            } else {
                cell = FileIconCellView(item: items[index])
            }
            cell.accentColor = accentColor
            let selected = selectedRowIndexes.contains(index)
            if cell.isSelected != selected {
                cell.selectionAnimationEnabled = false
                cell.isSelected = selected
            }
            cellViews[index] = cell
            addSubview(cell)
        }
    }

    private func clampOffset() {
        offset = min(max(0, offset), maximumOffset)
        wheelTarget = min(max(0, wheelTarget), maximumOffset)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if marqueeMode { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressPoint = nil
        pressIndex = -1
        draggingStarted = false
        let point = convert(event.locationInWindow, from: nil)
        let index = index(at: point)
        if marqueeMode || event.modifierFlags.contains(.control) {
            startMarquee(at: point, event: event)
            return
        }
        guard index >= 0 else {
            startMarquee(at: point, event: event)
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
        guard bandOrigin != nil, bandView != nil else {
            super.mouseDragged(with: event)
            return
        }
        continueMarqueeDrag(with: event)
    }

    private func continueMarqueeDrag(with event: NSEvent) {
        guard bandOrigin != nil, bandView != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        marqueeCurrent = point
        if let origin = bandOrigin,
           hypot(point.x - origin.x, point.y - origin.y) >= 2 {
            marqueeDidDrag = true
        }
        updateMarqueeSelection()
        startMarqueeAutoScrollIfNeeded()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = index(at: point)
        pressPoint = nil
        pressIndex = -1
        draggingStarted = false
        if bandOrigin != nil {
            if marqueeMode, !marqueeDidDrag, index >= 0 {
                applyMarqueeClick(index: index, event: event)
            }
            finishMarquee(restoreSelection: false)
            onSelectionChange?()
            if marqueeMode { onMarqueeFinished?() }
            return
        }
        super.mouseUp(with: event)
    }

    private func startMarquee(at point: NSPoint, event: NSEvent) {
        let keepsSelection = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        bandBaseSelection = keepsSelection ? selectedRowIndexes : IndexSet()
        if !keepsSelection {
            selectedRowIndexes = IndexSet()
            updateSelectionAppearance()
        }
        bandOrigin = point
        marqueeCurrent = point
        marqueeDidDrag = false
        marqueeHits = IndexSet()
        let band = FGMarqueeView(accent: accentColor)
        band.frame = NSRect(origin: point, size: .zero)
        addSubview(band, positioned: .above, relativeTo: nil)
        bandView = band
    }

    private func updateMarqueeSelection() {
        guard let origin = bandOrigin, let current = marqueeCurrent, let band = bandView else { return }
        let rect = NSRect(x: min(origin.x, current.x), y: min(origin.y, current.y),
                          width: abs(current.x - origin.x), height: abs(current.y - origin.y))
        band.frame = rect
        var hits = IndexSet()
        for (index, cell) in cellViews where cell.frame.intersects(rect) {
            hits.insert(index)
        }
        // 框碰到的格子只增不减，自动滚动时滚出屏幕也保留。
        marqueeHits.formUnion(hits)
        selectedRowIndexes = bandBaseSelection.union(marqueeHits)
        updateSelectionAppearance()
    }

    private func applyMarqueeClick(index: Int, event: NSEvent) {
        guard items.indices.contains(index) else { return }
        if event.modifierFlags.contains(.command) {
            if bandBaseSelection.contains(index) {
                selectedRowIndexes = bandBaseSelection.subtracting(IndexSet(integer: index))
            } else {
                selectedRowIndexes = bandBaseSelection.union(IndexSet(integer: index))
            }
        } else if event.modifierFlags.contains(.shift), let anchor = bandBaseSelection.first {
            selectedRowIndexes = bandBaseSelection.union(
                IndexSet(integersIn: min(anchor, index)...max(anchor, index)))
        } else {
            selectedRowIndexes = IndexSet(integer: index)
        }
        updateSelectionAppearance()
    }

    private func startMarqueeAutoScrollIfNeeded() {
        guard marqueeScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, self.bandOrigin != nil, let point = self.marqueeCurrent else {
                self?.stopMarqueeAutoScroll()
                return
            }
            // 鼠标在窗口外松开时 AppKit 仍可能把 mouseUp 送给原视图；若事件没到，
            // 用按键状态兜底结束，避免选框和「框选中」卡住。
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                let wasMode = self.marqueeMode
                self.finishMarquee(restoreSelection: false)
                self.onSelectionChange?()
                if wasMode { self.onMarqueeFinished?() }
                return
            }
            let edge: CGFloat = 26
            var delta: CGFloat = 0
            if point.y < edge {
                delta = -max(3, (edge - point.y) / 3)
            } else if point.y > self.bounds.height - edge {
                delta = max(3, (point.y - (self.bounds.height - edge)) / 3)
            }
            if delta != 0 {
                self.wheelTarget = min(max(0, self.wheelTarget + delta), self.maximumOffset)
                self.startGlide(to: self.wheelTarget, rate: 14)
            }
            self.updateMarqueeSelection()
        }
        RunLoop.main.add(timer, forMode: .common)
        marqueeScrollTimer = timer
    }

    private func stopMarqueeAutoScroll() {
        marqueeScrollTimer?.invalidate()
        marqueeScrollTimer = nil
    }

    private func finishMarquee(restoreSelection: Bool) {
        stopMarqueeAutoScroll()
        if restoreSelection { selectedRowIndexes = bandBaseSelection }
        bandView?.removeFromSuperview()
        bandView = nil
        bandOrigin = nil
        marqueeCurrent = nil
        marqueeDidDrag = false
        marqueeHits = IndexSet()
        updateSelectionAppearance()
    }

    private func cancelMarquee() {
        guard bandOrigin != nil else { return }
        finishMarquee(restoreSelection: true)
        onSelectionChange?()
        if marqueeMode { onMarqueeFinished?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.control) {
            ctrlPendingPoint = point
            return
        }
        showContextMenu(at: point, event: event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard let pending = ctrlPendingPoint else {
            if bandOrigin != nil { continueMarqueeDrag(with: event) }
            else { super.rightMouseDragged(with: event) }
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - pending.x, point.y - pending.y) >= 3 else { return }
        ctrlPendingPoint = nil
        startMarquee(at: pending, event: event)
        continueMarqueeDrag(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        if bandOrigin != nil {
            finishMarquee(restoreSelection: false)
            onSelectionChange?()
            return
        }
        if let pending = ctrlPendingPoint {
            ctrlPendingPoint = nil
            showContextMenu(at: pending, event: event)
            return
        }
        super.rightMouseUp(with: event)
    }

    private func showContextMenu(at point: NSPoint, event: NSEvent) {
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
        if event.keyCode == 53 {
            if bandOrigin != nil { cancelMarquee() }
            if marqueeMode { onMarqueeFinished?() }
            return
        }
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
        let inMarquee = bandOrigin != nil
        for (index, cell) in cellViews {
            let selected = selectedRowIndexes.contains(index)
            guard cell.isSelected != selected else { continue }
            // 框选时不做 hover/选中动画，避免逐个格子提交 CATransaction。
            cell.selectionAnimationEnabled = !inMarquee
            cell.isSelected = selected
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
    var accentColor: NSColor = FGTheme.accent { didSet { updateBackground(); if item != nil { configureIcon() } } }

    private let icon = NSImageView()
    private let nameLabel = FGTheme.label("", size: 11.5, weight: .regular)
    private var trackingArea: NSTrackingArea?
    private var hovering = false
    private var lastRenderedItem: FileItem?

    private var item: FileItem?

    var isSelected = false {
        didSet { updateBackground() }
    }
    /// 框选拖动时关闭 hover / 选中动画。
    var selectionAnimationEnabled = true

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
        if lastRenderedItem == item { return }
        lastRenderedItem = item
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
            icon.image = FGIconCache.shared.paddedFileIcon(for: item.url, size: 52, inset: 7)
            icon.contentTintColor = nil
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
            icon.image = FGIconCache.shared.paddedFileIcon(for: item.url, size: 52, inset: 7)
            icon.contentTintColor = nil
            return
        }
        icon.image = FGTheme.symbol(symbol, size: 40)
        icon.contentTintColor = tint

        if item.isImage || item.isVideo {
            let requestedURL = item.url
            FGIconCache.shared.thumbnail(for: requestedURL, requestPointSize: 104,
                                         pointSize: 52, inset: 5) { [weak self] image in
                guard let self, let image, self.item?.url == requestedURL else { return }
                self.icon.image = image
                self.icon.contentTintColor = nil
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

    /// 回收复用前清掉上一格的悬停底色、放大与投影（不做动画）。
    func resetForReuse() {
        hovering = false
        selectionAnimationEnabled = false
        if isSelected {
            isSelected = false
        } else {
            updateBackground()
        }
        selectionAnimationEnabled = true
    }

    private func updateLift() {
        let scale: CGFloat = (hovering && !isSelected) ? 1.035 : 1.0
        CATransaction.begin()
        CATransaction.setAnimationDuration(selectionAnimationEnabled ? 0.22 : 0)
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
