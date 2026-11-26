import AppKit
import ImageIO

final class FileInfoWindowController: NSWindowController {
    var onClose: (() -> Void)?

    init(items: [FileItem], directory: URL) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 520),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = items.count > 1 ? "\(items.count) 个项目的简介" : "简介"
        window.appearance = FGTheme.windowAppearance
        window.backgroundColor = FGTheme.opaqueBG
        window.minSize = NSSize(width: 440, height: 380)
        window.isReleasedWhenClosed = false
        window.center()

        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.opaqueBG.cgColor
        window.contentView = root

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        let nameLabel = FGTheme.label("", size: 18, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(iconView)
        root.addSubview(nameLabel)
        root.addSubview(stack)

        var rows: [(String, String)] = []
        if items.count == 1, let item = items.first {
            iconView.image = NSWorkspace.shared.icon(forFile: item.url.path)
            nameLabel.stringValue = item.name
            rows.append(("种类", item.kindDescription))
            rows.append(("大小", item.sizeDescription))
            rows.append(("位置", FileInfoWindowController.abbreviate(item.url.deletingLastPathComponent())))
            let attributes = try? FileManager.default.attributesOfItem(atPath: item.url.path)
            let created = attributes?[.creationDate] as? Date
            let modified = attributes?[.modificationDate] as? Date
            rows.append(("创建", created.map(FileItem.dateFormatter.string(from:)) ?? "—"))
            rows.append(("修改", modified.map(FileItem.dateFormatter.string(from:)) ?? item.modifiedDescription))
            if let permissions = attributes?[.posixPermissions] as? NSNumber {
                rows.append(("权限", String(format: "%03o", permissions.intValue)))
            }
            if let owner = attributes?[.ownerAccountName] as? String {
                rows.append(("所有者", owner))
            }
            if item.isImage, let dimensions = FileInfoWindowController.imageDimensions(item.url) {
                rows.append(("尺寸", dimensions))
            }
        } else if items.count > 1 {
            iconView.image = NSWorkspace.shared.icon(forFile: directory.path)
            nameLabel.stringValue = "\(items.count) 个项目"
            let total = items.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
            rows.append(("种类", "多选"))
            rows.append(("总大小", ByteCountFormatter.string(fromByteCount: total, countStyle: .file)))
            rows.append(("位置", FileInfoWindowController.abbreviate(directory)))
            rows.append(("包含", items.prefix(4).map(\.name).joined(separator: "、")))
        } else {
            iconView.image = NSWorkspace.shared.icon(forFile: directory.path)
            nameLabel.stringValue = directory.lastPathComponent
            rows.append(("种类", "文件夹"))
            rows.append(("位置", FileInfoWindowController.abbreviate(directory.deletingLastPathComponent())))
        }

        if items.count == 1, let item = items.first {
            window.title = "\(item.name) 的简介"
        }

        for (title, value) in rows {
            let titleLabel = FGTheme.label(title, size: 11.5, color: FGTheme.textFaint)
            titleLabel.alignment = .right
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true

            let valueLabel = FGTheme.label(value, size: 12, color: FGTheme.text)
            valueLabel.isSelectable = true
            valueLabel.maximumNumberOfLines = 4
            valueLabel.lineBreakMode = .byWordWrapping
            valueLabel.translatesAutoresizingMaskIntoConstraints = false

            let row = NSStackView(views: [titleLabel, valueLabel])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 10
            stack.addArrangedSubview(row)
            valueLabel.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }

        let closeButton = NSButton(title: "完成", target: nil, action: nil)
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\r"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(closeButton)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            nameLabel.topAnchor.constraint(equalTo: iconView.topAnchor, constant: 8),

            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 22),

            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            closeButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])

        super.init(window: window)
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func closeWindow() {
        close()
    }

    private static func abbreviate(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private static func imageDimensions(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        return "\(width.intValue) × \(height.intValue)"
    }
}

extension FileInfoWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
