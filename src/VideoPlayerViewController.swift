import AppKit
import AVKit
import AVFoundation

typealias RemoteItemLoader = (Int, @escaping (URL?) -> Void) -> Void

final class VideoPlayerViewController: NSViewController {
    private let player = AVPlayer()
    private let playerView = AVPlayerView()
    private let header = NSView()
    private let titleLabel = FGTheme.label("", size: 14, weight: .semibold, color: FGTheme.onDarkText)
    private let subtitleLabel = FGTheme.label("", size: 10.5, color: FGTheme.onDarkFaint)
    private let prevButton = FGButton(symbol: "backward.fill", tooltip: "上一集", size: 28)
    private let nextButton = FGButton(symbol: "forward.fill", tooltip: "下一集", size: 28)
    private let playlistButton = FGButton(symbol: "list.bullet.rectangle", tooltip: "显示 / 隐藏选集", size: 28)
    private let speedButton = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 五档倍速：0.5 / 1 / 1.5 / 2 / 3
    private let speedOptions: [(title: String, rate: Float)] = [
        ("0.5×", 0.5), ("1×", 1.0), ("1.5×", 1.5), ("2×", 2.0), ("3×", 3.0)
    ]
    private let speedKey = "FileGentPlaybackRate"

    private let panel = NSVisualEffectView()
    private let panelTitle = FGTheme.label("选集", size: 12, weight: .semibold, color: FGTheme.onDarkText)
    private let panelCount = FGTheme.label("", size: 10, color: FGTheme.onDarkFaint)
    private let listTable = NSTableView()
    private let listScroll = NSScrollView()
    private var panelTrailing: NSLayoutConstraint!

    private var items: [FileItem] = []
    private var currentIndex = 0
    private var remoteLoader: RemoteItemLoader?
    private var remoteFolderName: String?
    private var panelVisible = true
    private var suppressSelection = false
    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?

    private let headerHeight: CGFloat = 58
    private let panelWidth: CGFloat = 300

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHeader()
        buildPlayer()
        buildPanel()
        installObservers()
        syncSpeedSelection()
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        saveProgress()
    }

    private func buildHeader() {
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(white: 0.04, alpha: 0.92).cgColor
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        prevButton.target = self
        prevButton.action = #selector(prevTapped)
        nextButton.target = self
        nextButton.action = #selector(nextTapped)
        playlistButton.target = self
        playlistButton.action = #selector(togglePlaylist)

        speedButton.translatesAutoresizingMaskIntoConstraints = false
        speedButton.isBordered = false
        speedButton.font = FGTheme.font(11, .medium)
        speedButton.addItems(withTitles: speedOptions.map(\.title))
        speedButton.target = self
        speedButton.action = #selector(speedChanged)
        speedButton.wantsLayer = true
        speedButton.layer?.cornerRadius = 7
        speedButton.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.06).cgColor
        speedButton.toolTip = "播放倍速"

        [titleLabel, subtitleLabel, speedButton, prevButton, nextButton, playlistButton].forEach { header.addSubview($0) }

        let hairline = NSView()
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = FGTheme.stroke.cgColor
        hairline.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(hairline)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.heightAnchor.constraint(equalToConstant: headerHeight),

            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            titleLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 11),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: speedButton.leadingAnchor, constant: -10),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: speedButton.leadingAnchor, constant: -10),

            playlistButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            playlistButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            nextButton.trailingAnchor.constraint(equalTo: playlistButton.leadingAnchor, constant: -6),
            nextButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            speedButton.trailingAnchor.constraint(equalTo: prevButton.leadingAnchor, constant: -8),
            speedButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            speedButton.widthAnchor.constraint(equalToConstant: 72),
            speedButton.heightAnchor.constraint(equalToConstant: 24),

            prevButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -4),
            prevButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildPlayer() {
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.showsFrameSteppingButtons = true
        playerView.showsFullScreenToggleButton = true
        playerView.videoGravity = .resizeAspect
        if #available(macOS 10.15, *) {
            playerView.allowsPictureInPicturePlayback = true
        }
        view.addSubview(playerView)

        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: header.bottomAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func buildPanel() {
        panel.material = .hudWindow
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 12
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        panelTitle.translatesAutoresizingMaskIntoConstraints = false
        panelCount.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(panelTitle)
        panel.addSubview(panelCount)

        listTable.dataSource = self
        listTable.delegate = self
        listTable.headerView = nil
        listTable.backgroundColor = .clear
        listTable.selectionHighlightStyle = .none
        listTable.style = .plain
        listTable.rowHeight = 50
        listTable.intercellSpacing = .zero
        listTable.target = self
        listTable.action = #selector(playlistRowClicked)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        listTable.addTableColumn(column)

        listScroll.documentView = listTable
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.scrollerStyle = .overlay
        listScroll.automaticallyAdjustsContentInsets = false
        listScroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 8, right: 0)
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(listScroll)

        panelTrailing = panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10)

        NSLayoutConstraint.activate([
            panelTrailing,
            panel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            panel.widthAnchor.constraint(equalToConstant: panelWidth),

            panelTitle.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            panelTitle.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
            panelCount.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            panelCount.topAnchor.constraint(equalTo: panelTitle.bottomAnchor, constant: 1),

            listScroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 6),
            listScroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -6),
            listScroll.topAnchor.constraint(equalTo: panelCount.bottomAnchor, constant: 8),
            listScroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -6)
        ])
    }

    private func installObservers() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            self?.saveProgress()
        }
    }

    func configure(items: [FileItem], startIndex: Int,
                   remoteFolderName: String? = nil,
                   remoteLoader: RemoteItemLoader? = nil) {
        self.items = items.filter { !$0.isBrowsableDirectory }
        self.remoteFolderName = remoteFolderName
        self.remoteLoader = remoteLoader
        guard !self.items.isEmpty else { return }
        currentIndex = min(max(startIndex, 0), self.items.count - 1)
        listTable.reloadData()
        updateHeader()
        updatePanelVisibility(initially: self.items.count > 1)
        load(index: currentIndex, autoplay: true)
    }

    private func load(index: Int, autoplay: Bool) {
        guard items.indices.contains(index) else { return }
        currentIndex = index
        let localURL = items[index].url
        if FileManager.default.fileExists(atPath: localURL.path) || remoteLoader == nil {
            loadLocal(index: index, autoplay: autoplay)
            return
        }
        subtitleLabel.stringValue = "正在准备 \(items[index].name)…"
        player.pause()
        remoteLoader?(index) { [weak self] downloaded in
            guard let self, self.currentIndex == index else { return }
            if let downloaded {
                self.items[index] = FileItem(url: downloaded)
                self.loadLocal(index: index, autoplay: autoplay)
            } else {
                self.subtitleLabel.stringValue = "无法准备 \(self.items[index].name)"
            }
        }
    }

    private func loadLocal(index: Int, autoplay: Bool) {
        guard items.indices.contains(index) else { return }
        saveProgress()
        currentIndex = index
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        let item = AVPlayerItem(url: items[index].url)
        player.replaceCurrentItem(with: item)
        if let saved = savedProgress(for: items[index].url), saved > 3 {
            player.seek(to: CMTime(seconds: saved, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoplay {
            player.play()
            applyRate()
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                            object: item, queue: .main) { [weak self] _ in
            self?.advance(1)
        }

        updateHeader()
        listTable.reloadData()
        if listTable.numberOfRows > index {
            suppressSelection = true
            listTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            listTable.scrollRowToVisible(index)
            suppressSelection = false
        }
    }

    @objc private func speedChanged() {
        let index = max(0, min(speedButton.indexOfSelectedItem, speedOptions.count - 1))
        UserDefaults.standard.set(Double(speedOptions[index].rate), forKey: speedKey)
        applyRate()
    }

    private var savedRate: Float {
        let stored = Float(UserDefaults.standard.double(forKey: speedKey))
        return speedOptions.contains(where: { $0.rate == stored }) ? stored : 1.0
    }

    /// 只在正在播放时改 rate：暂停状态下赋 rate 会把播放强行拉起来。
    private func applyRate() {
        let rate = savedRate
        if player.timeControlStatus != .paused {
            player.rate = rate
        }
    }

    private func syncSpeedSelection() {
        let rate = savedRate
        if let index = speedOptions.firstIndex(where: { $0.rate == rate }) {
            speedButton.selectItem(at: index)
        }
    }

    private func updateHeader() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items[currentIndex]
        titleLabel.stringValue = item.name
        let folder = remoteFolderName ?? item.url.deletingLastPathComponent().lastPathComponent
        subtitleLabel.stringValue = "第 \(currentIndex + 1) / \(items.count) 集 · \(folder)"
        prevButton.isEnabled = currentIndex > 0
        nextButton.isEnabled = currentIndex < items.count - 1
        playlistButton.isEnabled = items.count > 1
        panelCount.stringValue = items.count > 1 ? "\(items.count) 个视频 · 同目录自动成集" : "同目录仅 1 个视频"
    }

    private func updatePanelVisibility(initially visible: Bool) {
        panelVisible = visible
        panel.isHidden = !visible
        panel.alphaValue = visible ? 1 : 0
        panelTrailing.constant = visible ? -10 : panelWidth + 14
    }

    @objc private func togglePlaylist() {
        guard items.count > 1 else { return }
        panelVisible.toggle()
        if panelVisible { panel.isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.26
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.panelTrailing.animator().constant = self.panelVisible ? -10 : self.panelWidth + 14
            self.panel.animator().alphaValue = self.panelVisible ? 1 : 0
            self.view.layoutSubtreeIfNeeded()
        }, completionHandler: {
            if !self.panelVisible { self.panel.isHidden = true }
        })
    }

    @objc private func prevTapped() { advance(-1) }
    @objc private func nextTapped() { advance(1) }

    private func advance(_ delta: Int) {
        let target = currentIndex + delta
        guard items.indices.contains(target) else {
            if delta > 0 { player.pause() }
            return
        }
        load(index: target, autoplay: true)
    }

    @objc private func playlistRowClicked() {
        guard !suppressSelection else { return }
        let row = listTable.selectedRow
        guard row >= 0, row != currentIndex, items.indices.contains(row) else { return }
        load(index: row, autoplay: true)
    }

    private func progressKey(for url: URL) -> String { "FGVideoProgress:" + url.path }

    private func savedProgress(for url: URL) -> Double? {
        UserDefaults.standard.object(forKey: progressKey(for: url)) as? Double
    }

    private func saveProgress() {
        guard items.indices.contains(currentIndex), player.currentItem != nil else { return }
        let seconds = CMTimeGetSeconds(player.currentTime())
        guard seconds.isFinite, seconds > 2 else { return }
        let duration = CMTimeGetSeconds(player.currentItem?.duration ?? .invalid)
        let key = progressKey(for: items[currentIndex].url)
        if duration.isFinite, duration > 0, seconds > duration - 3 {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(seconds, forKey: key)
        }
    }
}

extension VideoPlayerViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 50 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FGRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("playlistCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? PlaylistCell) ?? {
            let new = PlaylistCell()
            new.identifier = identifier
            return new
        }()
        cell.configure(index: row, item: items[row], isPlaying: row == currentIndex)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // 选中由 action 处理，避免程序性选中触发重复加载。
    }
}

final class PlaylistCell: NSTableCellView {
    private let indexLabel = FGTheme.label("", size: 10, color: FGTheme.onDarkFaint)
    private let nameLabel = FGTheme.label("", size: 12, weight: .medium, color: FGTheme.onDarkText)
    private let playingIcon = NSImageView()

    init() {
        super.init(frame: .zero)
        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.font = FGTheme.mono(10, .medium)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        playingIcon.translatesAutoresizingMaskIntoConstraints = false
        playingIcon.image = FGTheme.symbol("waveform", size: 13)
        playingIcon.contentTintColor = FGTheme.accent
        addSubview(indexLabel)
        addSubview(nameLabel)
        addSubview(playingIcon)
        NSLayoutConstraint.activate([
            indexLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            indexLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            indexLabel.widthAnchor.constraint(equalToConstant: 22),

            nameLabel.leadingAnchor.constraint(equalTo: indexLabel.trailingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: playingIcon.leadingAnchor, constant: -8),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            playingIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            playingIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            playingIcon.widthAnchor.constraint(equalToConstant: 16),
            playingIcon.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(index: Int, item: FileItem, isPlaying: Bool) {
        indexLabel.stringValue = String(format: "%02d", index + 1)
        nameLabel.stringValue = item.name
        nameLabel.textColor = isPlaying ? FGTheme.onDarkText : FGTheme.onDarkDim
        playingIcon.isHidden = !isPlaying
    }
}

final class PlayerWindowController: NSWindowController, NSWindowDelegate {
    private let playerVC = VideoPlayerViewController()
    var onClose: (() -> Void)?

    init(items: [FileItem], startIndex: Int,
         remoteFolderName: String? = nil,
         remoteLoader: RemoteItemLoader? = nil) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "FileGent 播放器"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.contentViewController = playerVC
        window.delegate = self
        window.setFrame(NSRect(x: 0, y: 0, width: 1080, height: 700), display: false)
        window.center()
        playerVC.configure(items: items, startIndex: startIndex,
                           remoteFolderName: remoteFolderName,
                           remoteLoader: remoteLoader)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func captureWindow(to path: String) {
        guard let window, window.windowNumber > 0 else { return }
        let windowID = CGWindowID(window.windowNumber)
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, windowID,
                                                  [.boundsIgnoreFraming, .bestResolution]) else {
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }
}
