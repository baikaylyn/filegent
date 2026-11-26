import AppKit

/// 分栏视图：从卷根到当前目录，每一级一列；最后一列显示当前目录内容。
/// 每列复用 FileListView，保留独立滚动、键盘与选择行为。
final class FileColumnView: NSView {
    private struct Column {
        let directory: URL
        let list: FileListView
        let header: NSTextField
        let container: NSView
        let nextPath: String?
    }

    private var columns: [Column] = []
    private var offsetX: CGFloat = 0
    private var contentWidth: CGFloat = 0
    private let columnWidth: CGFloat = 188
    private let headerHeight: CGFloat = 28

    private var pendingDirectory: URL?
    private var pendingShowHidden = false
    private var pendingSort: FileSortKey = .name
    private var pendingAscending = true
    private var pendingFilter = ""
    private var building = false
    private var needsInitialAlign = true
    var paneID = "" {
        didSet { columns.forEach { $0.list.paneID = paneID } }
    }
    var fileUndoManager: UndoManager? {
        didSet { columns.forEach { $0.list.fileUndoManager = fileUndoManager } }
    }
    override var undoManager: UndoManager? { fileUndoManager }

    private(set) var items: [FileItem] = []
    private var lastSelectedURLs: [URL] = []

    var onActivateItem: ((FileItem) -> Void)?
    var onNavigate: ((URL) -> Void)?
    var onSelectionChange: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCut: (() -> Void)?
    var onPaste: (() -> Void)?
    var onDelete: (() -> Void)?
    var onOpen: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?
    var onDropTransfer: (([URL], NSDragOperation, String?) -> Bool)?
    var menuProvider: ((Int) -> NSMenu?)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(directory url: URL, showHidden: Bool, sort: FileSortKey, ascending: Bool, filter: String) {
        pendingDirectory = url.standardizedFileURL
        pendingShowHidden = showHidden
        pendingSort = sort
        pendingAscending = ascending
        pendingFilter = filter
        rebuild()
    }

    func reload(showHidden: Bool? = nil, sort: FileSortKey? = nil, ascending: Bool? = nil, filter: String? = nil) {
        if let showHidden { pendingShowHidden = showHidden }
        if let sort { pendingSort = sort }
        if let ascending { pendingAscending = ascending }
        if let filter { pendingFilter = filter }
        rebuild()
    }

    private var currentDirectory: URL? { pendingDirectory }

    private func pathChain(for url: URL) -> [(directory: URL, nextComponent: String?)] {
        var result: [(directory: URL, nextComponent: String?)] = []
        let components = url.pathComponents.filter { $0 != "/" }
        var accumulated = URL(fileURLWithPath: "/")
        result.append((directory: accumulated, nextComponent: components.first))
        for (index, component) in components.enumerated() {
            accumulated.appendPathComponent(component)
            let next = index + 1 < components.count ? components[index + 1] : nil
            result.append((directory: accumulated, nextComponent: next))
        }
        return result
    }

    private func rebuild() {
        guard let directory = pendingDirectory else { return }
        building = true
        defer { building = false }
        let previousSelection = selectionURLs()

        columns.forEach { $0.container.removeFromSuperview() }
        columns = []

        let chain = pathChain(for: directory)
        for (linkIndex, link) in chain.enumerated() {
            let list = FileListView()
            list.fileUndoManager = fileUndoManager
            list.paneID = paneID
            list.compactRows = true
            list.onActivate = { [weak self] row in
                guard let self else { return }
                if let item = self.item(in: list, at: row) {
                    self.activate(item)
                }
            }
            list.onDropURLs = { [weak self] urls in self?.onDropURLs?(urls) }
            list.onDropTransfer = { [weak self] urls, operation, sourceID in
                self?.onDropTransfer?(urls, operation, sourceID) ?? false
            }
            list.onSelectionChange = { [weak self, weak list] in
                guard let self, let list, !self.building else { return }
                if list === self.columns.last?.list {
                    self.lastSelectedURLs = self.selectionURLs()
                    self.onSelectionChange?()
                } else if let item = list.selectedRowIndexes.first.flatMap({ index in
                    list.items.indices.contains(index) ? list.items[index] : nil
                }), item.isBrowsableDirectory, item.url.standardizedFileURL != directory.standardizedFileURL {
                    self.activate(item)
                }
            }
            if linkIndex == chain.count - 1 {
                list.onCopy = { [weak self] in self?.onCopy?() }
                list.onCut = { [weak self] in self?.onCut?() }
                list.onPaste = { [weak self] in self?.onPaste?() }
                list.onDelete = { [weak self] in self?.onDelete?() }
                list.onOpen = { [weak self] in self?.onOpen?() }
                list.onQuickLook = { [weak self] in self?.onQuickLook?() }
                list.menuProvider = { [weak self] row in self?.menuProvider?(row) }
            }

            let header = FGTheme.label(link.directory.lastPathComponent.isEmpty ? "Macintosh HD" : link.directory.lastPathComponent,
                                       size: 11, weight: .semibold, color: FGTheme.textDim)
            header.lineBreakMode = .byTruncatingMiddle
            header.translatesAutoresizingMaskIntoConstraints = false

            let container = NSView()
            container.wantsLayer = true
            container.layer?.backgroundColor = FGTheme.overlay(0.012).cgColor
            container.addSubview(header)
            container.addSubview(list)

            list.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
                header.topAnchor.constraint(equalTo: container.topAnchor, constant: 7),
                header.heightAnchor.constraint(equalToConstant: 16),
                list.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                list.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                list.topAnchor.constraint(equalTo: container.topAnchor, constant: headerHeight),
                list.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])

            let items = FileScanner.list(directory: link.directory, showHidden: pendingShowHidden,
                                         sort: pendingSort, ascending: pendingAscending, filter: "")
            list.reloadData(items: items)
            if let next = link.nextComponent,
               let index = items.firstIndex(where: { $0.url.lastPathComponent == next }) {
                list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }

            addSubview(container)
            columns.append(Column(directory: link.directory, list: list, header: header,
                                  container: container, nextPath: link.nextComponent))
        }

        items = columns.last?.list.items ?? []
        if !previousSelection.isEmpty {
            let targetPaths = Set(previousSelection.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
            let indexes = IndexSet(items.enumerated().filter {
                targetPaths.contains($0.element.url.resolvingSymlinksInPath().standardizedFileURL.path)
            }.map { $0.offset })
            columns.last?.list.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        contentWidth = CGFloat(columns.count) * columnWidth
        needsInitialAlign = true
        needsLayout = true
        lastSelectedURLs = selectionURLs()
        onSelectionChange?()
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        for (index, column) in columns.enumerated() {
            column.container.frame = NSRect(x: CGFloat(index) * columnWidth - offsetX, y: 0,
                                            width: columnWidth, height: height)
        }
        contentWidth = CGFloat(columns.count) * columnWidth
        if needsInitialAlign {
            offsetX = alignedOffset(for: bounds.width)
            needsInitialAlign = false
        }
        offsetX = min(max(0, offsetX), max(0, contentWidth - bounds.width))
    }

    private func alignedOffset(for width: CGFloat) -> CGFloat {
        let visible = max(1, Int(floor(max(width, 1) / columnWidth)))
        let hidden = max(0, columns.count - visible)
        return CGFloat(hidden) * columnWidth
    }

    override func scrollWheel(with event: NSEvent) {
        let horizontal = event.scrollingDeltaX
        if abs(horizontal) > abs(event.scrollingDeltaY) || event.modifierFlags.contains(.shift) {
            let delta = event.modifierFlags.contains(.shift) ? event.scrollingDeltaY : horizontal
            offsetX -= delta * (event.hasPreciseScrollingDeltas ? 1 : 10)
            needsInitialAlign = false
            offsetX = min(max(0, offsetX), max(0, contentWidth - bounds.width))
            needsLayout = true
            return
        }
        super.scrollWheel(with: event)
    }

    private func item(in list: FileListView, at row: Int) -> FileItem? {
        list.items.indices.contains(row) ? list.items[row] : nil
    }

    private func activate(_ item: FileItem) {
        if item.isBrowsableDirectory {
            onNavigate?(item.url)
        } else {
            onSelectionChange?()
            onActivateItem?(item)
        }
    }

    func reloadCurrent() {
        rebuild()
    }

    func setSelectedURLs(_ urls: [URL]) {
        guard let last = columns.last else { return }
        let targets = Set(urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let indexes = IndexSet(last.list.items.enumerated().filter {
            targets.contains($0.element.url.resolvingSymlinksInPath().standardizedFileURL.path)
        }.map { $0.offset })
        last.list.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    private func selectionURLs() -> [URL] {
        guard let last = columns.last else { return [] }
        return last.list.selectedRowIndexes.compactMap { index in
            last.list.items.indices.contains(index) ? last.list.items[index].url : nil
        }
    }

    var selectedItems: [FileItem] {
        guard let last = columns.last else { return [] }
        return last.list.selectedRowIndexes.compactMap { index in
            last.list.items.indices.contains(index) ? last.list.items[index] : nil
        }
    }

    var selectedIndexes: IndexSet { columns.last?.list.selectedRowIndexes ?? IndexSet() }

    func selectRow(_ index: Int) {
        guard let last = columns.last else { return }
        last.list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        last.list.scrollRowToVisible(index)
    }

    func selectRowIndexes(_ indexes: IndexSet) {
        guard let last = columns.last else { return }
        last.list.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    func deselectAll() {
        columns.last?.list.deselectAll(nil)
    }

    @objc func undo(_ sender: Any?) { fileUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { fileUndoManager?.redo() }

    func focusList() {
        guard let last = columns.last else { return }
        window?.makeFirstResponder(last.list)
    }

    func selectSibling(offset: Int) {
        guard let last = columns.last, !last.list.items.isEmpty else { return }
        let current = last.list.selectedRow >= 0 ? last.list.selectedRow : 0
        let target = min(max(current + offset, 0), last.list.items.count - 1)
        last.list.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        last.list.scrollRowToVisible(target)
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
}
