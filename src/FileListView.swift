import AppKit
import QuartzCore
import QuickLookThumbnailing

let fgPaneSourceType = NSPasteboard.PasteboardType("com.wilkins.filegent.pane-source")
let fgPanePathsType = NSPasteboard.PasteboardType("com.wilkins.filegent.pane-paths")

/// 生成固定尺寸、**背景真正透明**的拖拽图标。
/// 旧实现用 `NSImage(size:)` + `lockFocus()`，再用 `NSColor.clear` 做 `sourceOver` 填充，
/// 清不掉缓存位图的底色（clear 在 sourceOver 下是空操作），PDF 等带半透明阴影的图标
/// 就会拖出一条白底/白条。这里显式建带 alpha 的位图，并用 `.copy` 合成清屏。
func fgDragIcon(for url: URL, size: CGFloat) -> NSImage {
    let source = NSWorkspace.shared.icon(forFile: url.path)
    let scale: CGFloat = 2
    let pixels = max(Int((size * scale).rounded()), 1)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .calibratedRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return source }
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    if let context = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.current = context
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill(using: .copy)
        source.draw(in: NSRect(x: 0, y: 0, width: size, height: size),
                    from: .zero, operation: .sourceOver, fraction: 1)
        context.flushGraphics()
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: size, height: size))
    image.addRepresentation(rep)
    return image
}

func fgReadDropURLs(from pasteboard: NSPasteboard) -> [URL] {
    if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                        options: [.urlReadingFileURLsOnly: true]) as? [URL],
       !urls.isEmpty {
        return urls
    }
    let paths = pasteboard.pasteboardItems?.compactMap { $0.string(forType: fgPanePathsType) } ?? []
    return paths.map { URL(fileURLWithPath: $0) }
}

/// 自绘文件列表：不依赖 NSScrollView / NSTableView，
/// 由内容视图 + 行视图 + 滚轮偏移组成，保证在分栏中稳定渲染。
final class FileListView: NSView {
    static let rowHeight: CGFloat = 38

    private let content = NSView()
    private let indicator = NSView()
    private var rowViews: [Int: FileRowView] = [:]
    private var recycledRows: [FileRowView] = []
    private(set) var items: [FileItem] = []
    private var offset: CGFloat = 0
    /// 鼠标滚轮（非精确滚动）的落点；触控板精确滚动直接 1:1 跟手，不走缓动。
    private var wheelTarget: CGFloat = 0
    /// 非 nil 时由屏幕刷新同步的 CADisplayLink 把 offset 平滑推向这个值（滚轮缓动 / 越界回弹）。
    private var glideTarget: CGFloat?
    private var displayLink: CADisplayLink?
    private var lastTickTime: CFTimeInterval = 0
    /// 触控板拉过边界时的弹性最大位移。
    private let maxOverscroll: CGFloat = 56
    private var indicatorTimer: Timer?
    /// 底部 6% 渐隐，最后一行不会硬切在边上；露出的是窗格自己的极光底。
    private let bottomFade = CAGradientLayer()
    private var bandView: NSView?
    private var bandOrigin: NSPoint?
    private var bandBaseSelection = IndexSet()
    private var pressPoint: NSPoint?
    private var pressRow = -1
    private var draggingStarted = false
    private var marqueeCurrent: NSPoint?
    private var marqueeDidDrag = false
    private var marqueeScrollTimer: Timer?
    /// 框选过程中已经碰到的行；滚动出可视区的行也要保留，避免自动滚动时丢选。
    private var marqueeHits = IndexSet()
    /// Ctrl+右键按下后先挂起，拖动超过阈值才真正开始框选；没拖动仍按右键菜单处理。
    private var ctrlPendingPoint: NSPoint?

    /// 框选模式：从任意位置（包括文件行）拖拽都画框，不再触发文件拖拽。
    /// 由底栏「框选」按钮临时开启，完成一次框选后自动退出。
    var marqueeMode = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var onMarqueeFinished: (() -> Void)?

    var compactRows = false
    /// 窗格强调色：多窗格时每个窗格一种颜色。
    var accentColor: NSColor = FGTheme.accent { didSet { needsDisplay = true } }
    var paneID = ""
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

        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = FGTheme.overlay(0.22).cgColor
        indicator.layer?.cornerRadius = 2
        indicator.alphaValue = 0
        addSubview(indicator)

        registerForDraggedTypes([.fileURL])
        NotificationCenter.default.addObserver(self, selector: #selector(folderSizeChanged(_:)),
                                               name: FolderSizeCenter.changedNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func folderSizeChanged(_ notification: Notification) {
        guard let url = notification.object as? URL else { return }
        let path = url.standardizedFileURL.path
        rowViews.values.forEach { $0.refreshFolderSize(ifMatching: path) }
    }

    // MARK: - Data

    func reloadData(items: [FileItem]) {
        self.items = items
        rowViews.values.forEach {
            $0.resetForReuse()
            $0.removeFromSuperview()
        }
        rowViews.removeAll()
        // 回收池跨目录复用：必须清掉上一轮的悬停态，否则换目录后会出现「幽灵高亮行」。
        recycledRows.forEach { $0.resetForReuse() }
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
        guard items.indices.contains(row) else { return }
        stopGlide()
        let top = CGFloat(row) * Self.rowHeight
        if top < offset {
            offset = top
        } else if top + Self.rowHeight > offset + bounds.height {
            offset = top + Self.rowHeight - bounds.height
        }
        clampOffset()
        wheelTarget = offset
        needsLayout = true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        bottomFade.frame = bounds
        let contentHeight = max(bounds.height, CGFloat(items.count) * Self.rowHeight)
        syncVisibleRows()

        for (index, row) in rowViews {
            row.frame = NSRect(x: 6, y: CGFloat(index) * Self.rowHeight + 1 - offset,
                               width: max(bounds.width - 12, 10), height: Self.rowHeight - 2)
        }

        let trackable = contentHeight > bounds.height + 1
        indicator.isHidden = !trackable
        if trackable {
            let ratio = bounds.height / contentHeight
            let height = max(34, bounds.height * ratio)
            let progress = min(max(offset, 0), contentHeight - bounds.height) / max(contentHeight - bounds.height, 1)
            let y = progress * (bounds.height - height)
            indicator.frame = NSRect(x: bounds.width - 6, y: y, width: 4, height: height)
            addSubview(indicator, positioned: .above, relativeTo: nil)
        }
        // 窗口变大后内容可能不够高了：空闲时把偏移收回合法范围（弹性回弹期间不动）。
        if glideTarget == nil && !isOverscrolled { clampOffset() }
        if bandOrigin != nil { updateMarqueeSelection() }
    }

    override func scrollWheel(with event: NSEvent) {
        let raw = event.scrollingDeltaY
        let phaseEnded = event.phase == .ended || event.phase == .cancelled
            || event.momentumPhase == .ended || event.momentumPhase == .cancelled
        guard raw != 0 || phaseEnded else { return }
        revealIndicator()

        if event.hasPreciseScrollingDeltas {
            // 触控板 / 妙控鼠标：完全 1:1 跟手。之前这里把每次输入再套一层指数缓动，
            // 输入越密 lag 越明显，滚动像在水里——现在直接跟手，只保留边界橡皮筋回弹。
            if glideTarget != nil { stopGlide() }
            applyPreciseScroll(delta: raw)
            if phaseEnded && isOverscrolled {
                startGlide(to: min(max(offset, 0), maximumOffset), rate: 20)
            }
        } else {
            // 普通滚轮：一格一格跳太生硬，用屏幕刷新同步的缓动追到落点。
            let delta = raw * 10
            let maxOff = maximumOffset
            let base = min(max(glideTarget ?? offset, 0), maxOff)
            wheelTarget = min(max(0, base - delta), maxOff)
            startGlide(to: wheelTarget, rate: 17)
        }
    }

    private var isOverscrolled: Bool { offset < 0 || offset > maximumOffset }

    /// 精确滚动：滚到边界后继续拉会按 0.35 阻尼跟出一小段，松手再弹回去，和 NSScrollView 手感一致。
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
        if displayLink == nil { startDisplayLink() }
    }

    private var glideRate: Double = 17

    private func startDisplayLink() {
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(displayTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        lastTickTime = 0
        displayLink?.isPaused = false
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

    /// 滚动条平时隐身，滚动时浮出来，停手 1 秒后自己退场。
    private func revealIndicator() {
        guard !indicator.isHidden else { return }
        indicator.alphaValue = 1
        indicatorTimer?.invalidate()
        let timer = Timer(timeInterval: 1.1, repeats: false) { [weak self] _ in
            guard let self else { return }
            fgAnimate(0.45) { self.indicator.animator().alphaValue = 0 }
        }
        RunLoop.main.add(timer, forMode: .common)
        indicatorTimer = timer
    }

    private var maximumOffset: CGFloat {
        max(0, CGFloat(items.count) * Self.rowHeight - bounds.height)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
        indicatorTimer?.invalidate()
    }

    private func syncVisibleRows() {
        guard !items.isEmpty else {
            rowViews.values.forEach { $0.removeFromSuperview() }
            rowViews.removeAll()
            return
        }
        let first = max(0, Int(floor(offset / Self.rowHeight)) - 1)
        let last = min(items.count - 1, Int(ceil((offset + bounds.height) / Self.rowHeight)) + 1)
        guard first <= last else { return }

        for key in rowViews.keys where key < first || key > last {
            if let row = rowViews.removeValue(forKey: key) {
                // 行被移出可视区时系统不会再发 mouseExited；这里主动复位悬停/选中态再入池。
                row.resetForReuse()
                row.removeFromSuperview()
                recycledRows.append(row)
            }
        }
        for index in first...last {
            if let row = rowViews[index] {
                row.update(item: items[index], compact: compactRows)
                if !row.accentColor.isEqual(accentColor) { row.accentColor = accentColor }
                continue
            }
            let row: FileRowView
            if let reused = recycledRows.popLast() {
                row = reused
                row.resetForReuse()
                row.update(item: items[index], compact: compactRows)
                row.accentColor = accentColor
            } else {
                row = FileRowView(item: items[index], compact: compactRows)
                row.accentColor = accentColor
            }
            // 新进可视区的行直接带上选中态：不再每帧全量扫一遍所有行。
            let selected = selectedRowIndexes.contains(index)
            if row.isSelected != selected {
                row.selectionAnimationEnabled = false
                row.isSelected = selected
            }
            rowViews[index] = row
            addSubview(row)
        }
    }

    private func clampOffset() {
        offset = min(max(0, offset), maximumOffset)
        wheelTarget = min(max(0, wheelTarget), maximumOffset)
    }

    /// 自检用：模拟一次触控板精确滚动（不经过真实 NSEvent 路由）。
    func qaScroll(by delta: CGFloat) {
        if glideTarget != nil { stopGlide() }
        applyPreciseScroll(delta: delta)
    }

    /// 自检用：把当前可见行全部标记为悬停（模拟鼠标扫过每一行），随后切目录验证不会残留。
    func qaHoverAll(_ on: Bool) {
        rowViews.values.forEach { $0.qaSetHover(on) }
    }

    /// 自检用：返回「悬停中 / 带背景色」的可见行数量，正常该为 0。
    func qaHoverDebug() -> String {
        var hover = 0
        var tinted = 0
        for row in rowViews.values {
            if row.qaHovering { hover += 1 }
            if row.qaHasBackground { tinted += 1 }
        }
        return "rows=\(rowViews.count) hover=\(hover) tinted=\(tinted)"
    }

    // MARK: - Interaction

    override func resetCursorRects() {
        super.resetCursorRects()
        if marqueeMode { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressPoint = nil
        pressRow = -1
        draggingStarted = false
        let point = convert(event.locationInWindow, from: nil)
        let row = rowIndex(at: point)
        if marqueeMode || event.modifierFlags.contains(.control) {
            startMarquee(at: point, event: event)
            return
        }
        guard row >= 0 else {
            startMarquee(at: point, event: event)
            return
        }
        pressPoint = point
        pressRow = row
        if event.clickCount >= 2 {
            pressPoint = nil
            pressRow = -1
            selectedRowIndexes = IndexSet(integer: row)
            updateSelectionAppearance()
            onSelectionChange?()
            onActivate?(row)
            return
        }
        if event.modifierFlags.contains(.command) {
            if selectedRowIndexes.contains(row) {
                selectedRowIndexes.remove(row)
            } else {
                selectedRowIndexes.insert(row)
            }
        } else if event.modifierFlags.contains(.shift), let anchor = selectedRowIndexes.first {
            let range = min(anchor, row)...max(anchor, row)
            selectedRowIndexes = IndexSet(integersIn: range)
        } else {
            selectedRowIndexes = IndexSet(integer: row)
        }
        updateSelectionAppearance()
        onSelectionChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        if bandOrigin == nil, !draggingStarted, pressRow >= 0, let start = pressPoint {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) >= 4,
               selectedRowIndexes.contains(pressRow) {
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
        let row = rowIndex(at: point)
        pressPoint = nil
        pressRow = -1
        draggingStarted = false
        if bandOrigin != nil {
            if marqueeMode, !marqueeDidDrag, row >= 0 {
                applyMarqueeClick(row: row, event: event)
            }
            let wasMode = marqueeMode
            finishMarquee(restoreSelection: false)
            onSelectionChange?()
            if wasMode { onMarqueeFinished?() }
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
        for (index, row) in rowViews where row.frame.intersects(rect) {
            hits.insert(index)
        }
        // 框碰到的行只增不减：自动滚动时滚出屏幕的行也保留，才能一次框完整列表。
        marqueeHits.formUnion(hits)
        selectedRowIndexes = bandBaseSelection.union(marqueeHits)
        updateSelectionAppearance()
    }

    private func applyMarqueeClick(row: Int, event: NSEvent) {
        guard items.indices.contains(row) else { return }
        if event.modifierFlags.contains(.command) {
            if bandBaseSelection.contains(row) {
                selectedRowIndexes = bandBaseSelection.subtracting(IndexSet(integer: row))
            } else {
                selectedRowIndexes = bandBaseSelection.union(IndexSet(integer: row))
            }
        } else if event.modifierFlags.contains(.shift), let anchor = bandBaseSelection.first {
            selectedRowIndexes = bandBaseSelection.union(
                IndexSet(integersIn: min(anchor, row)...max(anchor, row)))
        } else {
            selectedRowIndexes = IndexSet(integer: row)
        }
        updateSelectionAppearance()
    }

    /// 拖到顶部 / 底部时自动滚动；框保持屏幕坐标，滚动后重新命中可见行。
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
                self.revealIndicator()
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

    private func restoreFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    @objc func copy(_ sender: Any?) {
        onCopy?()
        restoreFocus()
    }

    @objc func cut(_ sender: Any?) {
        onCut?()
        restoreFocus()
    }

    @objc func paste(_ sender: Any?) {
        onPaste?()
        restoreFocus()
    }

    @objc func undo(_ sender: Any?) { fileUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { fileUndoManager?.redo() }

    override func selectAll(_ sender: Any?) {
        guard !items.isEmpty else { return }
        selectedRowIndexes = IndexSet(integersIn: 0..<items.count)
        updateSelectionAppearance()
        onSelectionChange?()
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Ctrl+左键在 macOS 会被转成右键；先挂起，拖出距离再框选，单击仍保留右键菜单。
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
        let row = rowIndex(at: point)
        guard row >= 0 else { return }
        clickedRow = row
        if !selectedRowIndexes.contains(row) {
            selectedRowIndexes = IndexSet(integer: row)
            updateSelectionAppearance()
            onSelectionChange?()
        }
        if let menu = menuProvider?(row) {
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
        case 51, 117:
            onDelete?()
        case 36, 76:
            onOpen?()
        case 49:
            onQuickLook?()
        case 126: moveSelection(by: -1)
        case 125: moveSelection(by: 1)
        default:
            super.keyDown(with: event)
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

    private func rowIndex(at point: NSPoint) -> Int {
        guard point.x >= 0, point.x <= bounds.width else { return -1 }
        let index = Int(floor((point.y + offset) / Self.rowHeight))
        return items.indices.contains(index) ? index : -1
    }

    private func updateSelectionAppearance() {
        let inMarquee = bandOrigin != nil
        for (index, row) in rowViews {
            let selected = selectedRowIndexes.contains(index)
            guard row.isSelected != selected else { continue }
            // 框选时每帧都可能命中新行；关掉 0.16s 颜色动画，避免几十个 CALayer 动画叠在一起掉帧。
            row.selectionAnimationEnabled = !inMarquee
            row.isSelected = selected
        }
    }

    // MARK: - Drag & Drop

    private func dropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        let hasSource = sender.draggingPasteboard.string(forType: fgPaneSourceType) != nil
        if hasSource, NSEvent.modifierFlags.contains(.option),
           sender.draggingSourceOperationMask.contains(.move) {
            return .move
        }
        return [.copy, .move]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = dropOperation(sender)
        return op
    }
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
        if let row = rowViews[index] { return row.frame }
        return NSRect(x: 6, y: CGFloat(index) * Self.rowHeight + 1 - offset,
                      width: max(bounds.width - 12, 10), height: Self.rowHeight - 2)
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
            let icon = fgDragIcon(for: url, size: 32)
            let rowFrame = dragFrame(for: index)
            let iconFrame = NSRect(x: rowFrame.minX + 10, y: rowFrame.midY - 16, width: 32, height: 32)
            dragging.setDraggingFrame(iconFrame, contents: icon)
            return dragging
        }
        guard !items.isEmpty else { return }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
}

extension FileListView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }
}

// MARK: - Row

/// 列表各列共用的度量：行与表头都从这里取，避免两处各写一套导致对不齐。
enum FGFileColumns {
    static let trailing: CGFloat = 6
    static let gap: CGFloat = 6
    static let sizeWidth: CGFloat = 50
    static let createdWidth: CGFloat = 102
    static let modifiedWidth: CGFloat = 102
    static let headerHeight: CGFloat = 26
}

final class FileRowView: NSView {
    /// 窗格强调色：由 FileListView 下发，选中条 / 选中底色都跟着变。
    var accentColor: NSColor = FGTheme.accent {
        didSet {
            highlightBar.layer?.backgroundColor = accentColor.cgColor
            updateBackground()
            if let item { configureIcon(for: item) }
        }
    }
    private var item: FileItem?
    private var compact = false
    private let icon = NSImageView()
    private let nameLabel = FGTheme.label("", size: 12.5, weight: .regular)
    private let sizeLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let createdLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let modifiedLabel = FGTheme.label("", size: 10, color: FGTheme.textFaint)
    private let highlightBar = NSView()
    private let lockBadge = NSImageView()
    private let starBadge = NSImageView()
    private let pinBadge = NSImageView()
    /// 收藏 / 置顶 / 锁定标记统一排到文件名后面，不再压住文件夹图标。
    private let badgeStack = NSStackView()
    private var trackingArea: NSTrackingArea?
    private var hovering = false
    private var lastRenderedItem: FileItem?
    private var lastRenderedCompact: Bool?

    var onHover: ((Bool) -> Void)?

    var isSelected = false {
        didSet { updateBackground() }
    }
    /// 框选拖动时关闭选中渐变动画，优先保证跟手。
    var selectionAnimationEnabled = true

    init(item: FileItem, compact: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous

        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sizeLabel.alignment = .right
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false

        createdLabel.alignment = .right
        createdLabel.translatesAutoresizingMaskIntoConstraints = false

        modifiedLabel.alignment = .right
        modifiedLabel.translatesAutoresizingMaskIntoConstraints = false
        // 数字用等宽字形，纵向扫读时列不会跳动。
        sizeLabel.font = FGTheme.mono(10)
        createdLabel.font = FGTheme.mono(10)
        modifiedLabel.font = FGTheme.mono(10)

        highlightBar.wantsLayer = true
        highlightBar.layer?.backgroundColor = accentColor.cgColor
        highlightBar.layer?.cornerRadius = 1.5
        highlightBar.layer?.shadowColor = accentColor.cgColor
        highlightBar.layer?.shadowOpacity = 0.55
        highlightBar.layer?.shadowRadius = 5
        highlightBar.layer?.shadowOffset = .zero
        highlightBar.translatesAutoresizingMaskIntoConstraints = false
        highlightBar.isHidden = true

        // 三个标记都改成名字后面的轻量符号：不压图标、不抢文件夹本身的识别度。
        starBadge.image = FGTheme.symbol("star.fill", size: 9)
        starBadge.contentTintColor = FGTheme.warn
        starBadge.toolTip = "已收藏"
        pinBadge.image = FGTheme.symbol("pin.fill", size: 9)
        pinBadge.contentTintColor = FGTheme.accent
        pinBadge.toolTip = "已置顶"
        lockBadge.image = FGTheme.symbol("lock.fill", size: 9)
        lockBadge.contentTintColor = FGTheme.warn
        lockBadge.toolTip = "已锁定（防误删）"
        for badge in [starBadge, pinBadge, lockBadge] {
            badge.imageScaling = .scaleProportionallyDown
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.isHidden = true
            badge.widthAnchor.constraint(equalToConstant: 12).isActive = true
            badge.heightAnchor.constraint(equalToConstant: 12).isActive = true
        }

        badgeStack.orientation = .horizontal
        badgeStack.alignment = .centerY
        badgeStack.spacing = 3
        badgeStack.detachesHiddenViews = true
        badgeStack.setContentHuggingPriority(.required, for: .horizontal)
        badgeStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        badgeStack.addArrangedSubview(starBadge)
        badgeStack.addArrangedSubview(pinBadge)
        badgeStack.addArrangedSubview(lockBadge)

        [icon, nameLabel, badgeStack, sizeLabel, createdLabel, modifiedLabel, highlightBar].forEach { addSubview($0) }

        sizeLabel.isHidden = compact
        createdLabel.isHidden = compact
        modifiedLabel.isHidden = compact

        var constraints: [NSLayoutConstraint] = [
            highlightBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            highlightBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            highlightBar.widthAnchor.constraint(equalToConstant: 2),
            highlightBar.heightAnchor.constraint(equalToConstant: 20),

            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 21),
            icon.heightAnchor.constraint(equalToConstant: 21),

            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]
        // 名字后面紧跟标记；名字太长时先压缩名字，标记始终留在名字末尾。
        constraints.append(contentsOf: [
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeStack.leadingAnchor, constant: -6),
            badgeStack.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            badgeStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeStack.trailingAnchor.constraint(lessThanOrEqualTo: compact ? trailingAnchor : sizeLabel.leadingAnchor,
                                                 constant: compact ? -10 : -8),
            sizeLabel.trailingAnchor.constraint(equalTo: createdLabel.leadingAnchor, constant: -FGFileColumns.gap),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.widthAnchor.constraint(equalToConstant: FGFileColumns.sizeWidth),

            createdLabel.trailingAnchor.constraint(equalTo: modifiedLabel.leadingAnchor, constant: -FGFileColumns.gap),
            createdLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            createdLabel.widthAnchor.constraint(equalToConstant: FGFileColumns.createdWidth),

            modifiedLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FGFileColumns.trailing),
            modifiedLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            modifiedLabel.widthAnchor.constraint(equalToConstant: FGFileColumns.modifiedWidth)
        ])
        NSLayoutConstraint.activate(constraints)
        update(item: item, compact: compact)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(item: FileItem, compact: Bool) {
        if lastRenderedItem == item, lastRenderedCompact == compact { return }
        lastRenderedItem = item
        lastRenderedCompact = compact
        self.item = item
        self.compact = compact
        nameLabel.stringValue = item.name
        if item.isBrowsableDirectory {
            sizeLabel.stringValue = FolderSizeCenter.shared.sizeDescription(for: item.url)
            FolderSizeCenter.shared.request(item.url)
        } else {
            sizeLabel.stringValue = item.sizeDescription
        }
        createdLabel.stringValue = item.createdDescription
        modifiedLabel.stringValue = item.modifiedDescription
        sizeLabel.isHidden = compact || !FGColumns.isVisible(.size)
        createdLabel.isHidden = compact || !FGColumns.isVisible(.created)
        modifiedLabel.isHidden = compact || !FGColumns.isVisible(.modifiedKey)
        lockBadge.isHidden = !item.isLocked
        // 锁定项的名字再厚一档：它本来就会带角标，字重跟上才不会被角标抢走注意力。
        nameLabel.font = FGTheme.font(12.5, item.isLocked ? .semibold : .regular)
        starBadge.isHidden = !FGMarks.isFavorite(item.url)
        pinBadge.isHidden = !FGMarks.isPinned(item.url)
        icon.image = nil
        icon.contentTintColor = nil
        configureIcon(for: item)
    }

    private func configureIcon(for item: FileItem) {
        if item.isBrowsableDirectory {
            icon.image = FGTheme.symbol("folder.fill", size: 19)
            icon.contentTintColor = accentColor.withAlphaComponent(0.95)
            return
        }
        if item.isPackage {
            icon.image = FGIconCache.shared.paddedFileIcon(for: item.url, size: 21, inset: 3)
            icon.contentTintColor = nil
            return
        }

        let symbol: String
        let tint: NSColor
        switch true {
        case item.isImage:
            symbol = "photo.fill"; tint = FGTheme.fileImage
        case item.isVideo:
            symbol = "play.rectangle.fill"; tint = FGTheme.fileVideo
        case item.isAudio:
            symbol = "music.note"; tint = FGTheme.fileAudio
        case item.isPDF:
            symbol = "doc.richtext.fill"; tint = FGTheme.filePDF
        case item.isText:
            symbol = "doc.text.fill"; tint = FGTheme.textDim
        default:
            if item.isRemote {
                symbol = item.isBrowsableDirectory ? "folder.fill" : "doc.fill"
                tint = FGTheme.textDim
                break
            }
            icon.image = FGIconCache.shared.paddedFileIcon(for: item.url, size: 21, inset: 3)
            icon.contentTintColor = nil
            return
        }
        icon.image = FGTheme.symbol(symbol, size: 18)
        icon.contentTintColor = tint

        if !item.isRemote && (item.isImage || item.isVideo) {
            let requestedURL = item.url
            FGIconCache.shared.thumbnail(for: requestedURL, requestPointSize: 42,
                                         pointSize: 21, inset: 2) { [weak self] image in
                guard let self, let image, self.item?.url == requestedURL else { return }
                self.icon.image = image
                self.icon.contentTintColor = nil
            }
        }
    }

    override func layout() {
        super.layout()
        // 行本身不投影（阴影只挂在左侧细条上），以前这里每帧给每行建一条 CGPath，纯白白烧 CPU。
    }

    /// 后台算完某个文件夹后，只刷新路径对得上的那一行。
    func refreshFolderSize(ifMatching path: String) {
        guard let item, item.isBrowsableDirectory,
              item.url.standardizedFileURL.path == path else { return }
        sizeLabel.stringValue = FolderSizeCenter.shared.sizeDescription(for: item.url)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateBackground()
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateBackground()
        onHover?(false)
    }

    func qaSetHover(_ on: Bool) {
        hovering = on
        updateBackground()
    }
    var qaHovering: Bool { hovering }
    var qaHasBackground: Bool {
        (layer?.backgroundColor?.alpha ?? 0) > 0.001
    }

    /// 回收复用前把上一行留下的悬停 / 选中态彻底清掉（不做动画）。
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

    private func updateBackground() {
        highlightBar.isHidden = !isSelected
        if isSelected {
            fgTransitionBackground(layer, to: accentColor.withAlphaComponent(0.145),
                                   duration: selectionAnimationEnabled ? 0.16 : 0)
            layer?.borderColor = accentColor.withAlphaComponent(0.26).cgColor
            layer?.borderWidth = 1
            // 行本身不再投影：阴影作用在整行 alpha 上，会把文件名边缘一起糊掉。
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
            layer?.shadowPath = nil
        } else {
            fgTransitionBackground(layer, to: hovering ? FGTheme.overlay(0.042) : .clear,
                                   duration: selectionAnimationEnabled ? 0.16 : 0)
            layer?.borderWidth = 0
            layer?.shadowOpacity = 0
        }
        // 选中时二级信息抬亮一档，未选中时退回安静灰，避免整屏都是高对比字。
        let secondary = isSelected ? FGTheme.textDim : FGTheme.textFaint
        sizeLabel.textColor = secondary
        createdLabel.textColor = secondary
        modifiedLabel.textColor = secondary
        // 名称必须跟主题走：浅色 / 白色薄纱下再用 90% 白会直接「消失」。
        nameLabel.textColor = FGTheme.text
    }
}

extension FileListView: NSMenuItemValidation {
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

// MARK: - 列表表头

/// 列表模式的列头：名称 / 大小 / 创建日期 / 修改日期，点击列头即切换排序，
/// 再点同一列切换升降序。列宽与 `FGFileColumns` 同源，和行内容对齐。
final class FileListHeaderBar: NSView {
    var onSort: ((FileSortKey, Bool) -> Void)?

    private var buttons: [FileSortKey: NSButton] = [:]
    private var columnConstraints: [NSLayoutConstraint] = []
    private var nameButton: NSButton!
    private var currentKey: FileSortKey = .name
    private var currentAscending = true

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.backgroundColor = FGTheme.overlay(0.022).cgColor

        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = FGTheme.stroke.withAlphaComponent(0.75).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1)
        ])

        nameButton = makeButton(title: "名称", key: .name, alignment: .left)
        _ = makeButton(title: "大小", key: .size, alignment: .right)
        _ = makeButton(title: "创建日期", key: .created, alignment: .right)
        _ = makeButton(title: "修改日期", key: .modifiedKey, alignment: .right)
        rebuildColumnConstraints()

        NotificationCenter.default.addObserver(self, selector: #selector(columnsChanged(_:)),
                                               name: FGColumns.changedNotification, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self, name: FGColumns.changedNotification, object: nil)
    }

    /// 按当前可见列重新排布：从最右侧开始往左串，隐藏的列不占位。
    private func rebuildColumnConstraints() {
        NSLayoutConstraint.deactivate(columnConstraints)
        columnConstraints.removeAll()
        let visible = FGColumns.visible().compactMap { buttons[$0] }
        var rightEdge: NSLayoutXAxisAnchor = trailingAnchor
        for (index, button) in visible.enumerated().reversed() {
            let width: CGFloat
            switch button.tag {
            case FileSortKey.size.rawValue: width = FGFileColumns.sizeWidth
            case FileSortKey.created.rawValue: width = FGFileColumns.createdWidth
            default: width = FGFileColumns.modifiedWidth
            }
            columnConstraints += [
                button.trailingAnchor.constraint(equalTo: rightEdge,
                                                 constant: index == 0 ? -FGFileColumns.trailing : -FGFileColumns.gap),
                button.widthAnchor.constraint(equalToConstant: width),
                button.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
            rightEdge = button.leadingAnchor
        }
        columnConstraints += [
            nameButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            nameButton.trailingAnchor.constraint(lessThanOrEqualTo: rightEdge,
                                                constant: visible.isEmpty ? -FGFileColumns.trailing : -8),
            nameButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]
        for (key, button) in buttons {
            button.isHidden = key != .name && !FGColumns.visible().contains(key)
        }
        NSLayoutConstraint.activate(columnConstraints)
    }

    @objc private func columnsChanged(_ notification: Notification) { rebuildColumnConstraints() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for item in FGColumns.candidates {
            let menuItem = NSMenuItem(title: "显示「\(item.title)」列", action: #selector(toggleColumn(_:)),
                                      keyEquivalent: "")
            menuItem.target = self
            menuItem.tag = item.key.rawValue
            menuItem.state = FGColumns.isVisible(item.key) ? .on : .off
            menu.addItem(menuItem)
        }
        menu.addItem(.separator())
        let reset = NSMenuItem(title: "恢复默认列", action: #selector(resetColumns), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let key = FileSortKey(rawValue: sender.tag) else { return }
        FGColumns.toggle(key)
    }

    @objc private func resetColumns() { FGColumns.reset() }

    private func makeButton(title: String, key: FileSortKey, alignment: NSTextAlignment) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(columnTapped(_:)))
        button.tag = key.rawValue
        button.isBordered = false
        button.alignment = alignment
        button.font = FGTheme.font(10.5, .medium)
        button.contentTintColor = FGTheme.textFaint
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setButtonType(.momentaryChange)
        addSubview(button)
        buttons[key] = button
        return button
    }

    func update(sort: FileSortKey, ascending: Bool) {
        currentKey = sort
        currentAscending = ascending
        refresh()
    }

    private func refresh() {
        let titles: [(FileSortKey, String)] = [
            (.name, "名称"), (.size, "大小"), (.created, "创建日期"), (.modifiedKey, "修改日期")
        ]
        for (key, title) in titles {
            guard let button = buttons[key] else { continue }
            if key == currentKey {
                button.title = title + (currentAscending ? "  ↑" : "  ↓")
                button.contentTintColor = FGTheme.accent
            } else {
                button.title = title
                button.contentTintColor = FGTheme.textFaint
            }
        }
    }

    @objc private func columnTapped(_ sender: NSButton) {
        guard let key = FileSortKey(rawValue: sender.tag) else { return }
        if key == currentKey {
            currentAscending.toggle()
        } else {
            currentKey = key
            // 名称默认升序；大小 / 日期默认降序（先看最新最大的）。
            currentAscending = key == .name
        }
        refresh()
        onSort?(currentKey, currentAscending)
    }
}

extension FileSortKey {
    /// `.date` 在代码里叫 date，但列头显示的是「修改日期」，用别名让表头读起来一致。
    static var modifiedKey: FileSortKey { .date }
}
