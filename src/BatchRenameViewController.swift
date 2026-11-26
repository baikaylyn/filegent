import AppKit
import ImageIO

/// 批量 / 规则改名面板：查找替换、序号命名、自定义模板，带实时预览与冲突检测。
final class BatchRenameViewController: NSViewController {
    private enum Mode: Int {
        case replace = 0
        case sequence = 1
        case template = 2
    }

    private let items: [FileItem]
    private let directory: URL

    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let replaceStack = NSStackView()
    private let sequenceStack = NSStackView()
    private let findField = NSTextField()
    private let replaceField = NSTextField()
    private let caseCheck = NSButton(checkboxWithTitle: "区分大小写", target: nil, action: nil)
    private let regexCheck = NSButton(checkboxWithTitle: "正则表达式", target: nil, action: nil)
    private let casePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let extPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let extField = NSTextField()
    private let templateField = NSTextField()
    private let startField = NSTextField()
    private let stepField = NSTextField()
    private let digitsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let previewText = NSTextView()
    private let previewScroll = NSScrollView()
    private let summaryLabel = FGTheme.label("", size: 11, color: FGTheme.textDim)
    private let applyButton = NSButton(title: "开始改名", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private var invalidRegex = false

    var onApply: (([(URL, String)]) -> Bool)?
    var onCancel: (() -> Void)?

    init(items: [FileItem], directory: URL) {
        self.items = items
        self.directory = directory
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 640, height: 560)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 560))
        root.wantsLayer = true
        root.layer?.backgroundColor = FGTheme.opaqueBG.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
        refresh()
    }

    private func build() {
        let title = FGTheme.label("批量重命名", size: 20, weight: .semibold)
        let subtitle = FGTheme.label("\(items.count) 个项目 · \((directory.path as NSString).abbreviatingWithTildeInPath)",
                                     size: 11, color: FGTheme.textFaint)
        let titleStack = NSStackView(views: [title, subtitle])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleStack)

        modePopup.addItems(withTitles: ["查找替换", "序号命名", "自定义模板"])
        modePopup.selectItem(at: 1)
        modePopup.font = FGTheme.font(12)
        modePopup.target = self
        modePopup.action = #selector(modeChanged)
        modePopup.translatesAutoresizingMaskIntoConstraints = false

        let modeRow = labeledRow("规则", control: modePopup)
        modeRow.translatesAutoresizingMaskIntoConstraints = false

        configureField(findField, placeholder: "要查找的文字（留空则保留原名）")
        configureField(replaceField, placeholder: "替换成")
        caseCheck.font = FGTheme.font(11)
        caseCheck.contentTintColor = FGTheme.accent
        caseCheck.target = self
        caseCheck.action = #selector(refresh)
        regexCheck.font = FGTheme.font(11)
        regexCheck.contentTintColor = FGTheme.accent
        regexCheck.target = self
        regexCheck.action = #selector(refresh)

        replaceStack.orientation = .vertical
        replaceStack.alignment = .leading
        replaceStack.spacing = 8
        replaceStack.addArrangedSubview(makeFieldRow("查找", findField))
        replaceStack.addArrangedSubview(makeFieldRow("替换", replaceField))
        let replaceOptions = NSStackView(views: [caseCheck, regexCheck])
        replaceOptions.orientation = .horizontal
        replaceOptions.spacing = 14
        replaceStack.addArrangedSubview(replaceOptions)
        replaceStack.translatesAutoresizingMaskIntoConstraints = false

        configureField(templateField, placeholder: "{name}_{n}")
        templateField.stringValue = "{name}_{n}"
        configureField(startField, placeholder: "1")
        startField.stringValue = "1"
        configureField(stepField, placeholder: "1")
        stepField.stringValue = "1"
        digitsPopup.addItems(withTitles: ["1 位", "2 位", "3 位", "4 位"])
        digitsPopup.selectItem(at: 1)
        digitsPopup.font = FGTheme.font(11)

        let numberRow = NSStackView(views: [
            makeInlineField("起始", startField, width: 58),
            makeInlineField("步长", stepField, width: 58),
            makeInlineField("位数", digitsPopup, width: 76)
        ])
        numberRow.orientation = .horizontal
        numberRow.spacing = 12
        numberRow.alignment = .centerY

        sequenceStack.orientation = .vertical
        sequenceStack.alignment = .leading
        sequenceStack.spacing = 8
        sequenceStack.addArrangedSubview(makeFieldRow("模板", templateField))
        sequenceStack.addArrangedSubview(numberRow)
        let hint = FGTheme.label("可用变量：{name} 原名　{n} 序号　{ext} 扩展名　{date} 当前日期　{mtime} 修改日期　{btime} 创建日期　{exif} 拍摄日期",
                                 size: 10, color: FGTheme.textFaint)
        sequenceStack.addArrangedSubview(hint)
        sequenceStack.translatesAutoresizingMaskIntoConstraints = false

        replaceStack.isHidden = true
        sequenceStack.isHidden = false

        casePopup.addItems(withTitles: ["不改变大小写", "全小写", "全大写", "每个单词首字母大写"])
        casePopup.font = FGTheme.font(11)
        casePopup.target = self
        casePopup.action = #selector(refresh)
        casePopup.widthAnchor.constraint(equalToConstant: 154).isActive = true

        extPopup.addItems(withTitles: ["保持原扩展名", "扩展名小写", "扩展名大写", "自定义扩展名"])
        extPopup.font = FGTheme.font(11)
        extPopup.target = self
        extPopup.action = #selector(extChanged)
        extPopup.widthAnchor.constraint(equalToConstant: 136).isActive = true

        configureField(extField, placeholder: "如 mp4（不含点）", width: 130)
        extField.isEnabled = false

        let formatRow = NSStackView(views: [
            makeInlineField("大小写", casePopup, width: 154),
            makeInlineField("扩展名", extPopup, width: 136),
            extField
        ])
        formatRow.orientation = .horizontal
        formatRow.spacing = 14
        formatRow.alignment = .centerY

        let optionsStack = NSStackView(views: [
            FGTheme.label("名称格式（对所有规则生效）", size: 10.5, color: FGTheme.textFaint),
            formatRow
        ])
        optionsStack.orientation = .vertical
        optionsStack.alignment = .leading
        optionsStack.spacing = 6
        optionsStack.translatesAutoresizingMaskIntoConstraints = false

        let fields = NSStackView(views: [modeRow, replaceStack, sequenceStack, optionsStack])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 12
        fields.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fields)

        let previewTitle = FGTheme.label("预览", size: 11, weight: .medium, color: FGTheme.textDim)
        previewTitle.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewTitle)

        previewText.isEditable = false
        previewText.isSelectable = true
        previewText.drawsBackground = false
        previewText.backgroundColor = .clear
        previewText.textColor = FGTheme.text
        previewText.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        previewText.textContainerInset = NSSize(width: 8, height: 8)
        previewText.isVerticallyResizable = true
        previewText.autoresizingMask = [.width]
        previewText.textContainer?.widthTracksTextView = true

        previewScroll.documentView = previewText
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = true
        previewScroll.scrollerStyle = .overlay
        previewScroll.wantsLayer = true
        previewScroll.layer?.cornerRadius = 9
        previewScroll.layer?.borderWidth = 1
        previewScroll.layer?.borderColor = FGTheme.stroke.cgColor
        previewScroll.layer?.backgroundColor = NSColor(white: 0.02, alpha: 0.28).cgColor
        previewScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewScroll)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(summaryLabel)

        applyButton.bezelStyle = .rounded
        applyButton.font = FGTheme.font(12)
        applyButton.contentTintColor = FGTheme.accent
        applyButton.target = self
        applyButton.action = #selector(apply)
        applyButton.keyEquivalent = "\r"

        cancelButton.bezelStyle = .rounded
        cancelButton.font = FGTheme.font(12)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"

        let buttons = NSStackView(views: [cancelButton, applyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(buttons)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            titleStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            fields.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            fields.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            fields.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 18),

            previewTitle.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            previewTitle.topAnchor.constraint(equalTo: fields.bottomAnchor, constant: 16),

            previewScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            previewScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            previewScroll.topAnchor.constraint(equalTo: previewTitle.bottomAnchor, constant: 6),
            previewScroll.heightAnchor.constraint(equalToConstant: 210),

            summaryLabel.leadingAnchor.constraint(equalTo: previewScroll.leadingAnchor),
            summaryLabel.topAnchor.constraint(equalTo: previewScroll.bottomAnchor, constant: 8),

            buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            buttons.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor)
        ])
    }

    private func configureField(_ field: NSTextField, placeholder: String, width: CGFloat = 460) {
        field.font = FGTheme.font(12)
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = FGTheme.overlay(0.055)
        field.wantsLayer = true
        field.layer?.cornerRadius = 6
        field.focusRingType = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 26).isActive = true
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.delegate = self
    }

    private func labeledRow(_ title: String, control: NSView) -> NSStackView {
        let label = FGTheme.label(title, size: 11, color: FGTheme.textFaint)
        label.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        return row
    }

    private func makeFieldRow(_ title: String, _ field: NSTextField) -> NSStackView {
        let label = FGTheme.label(title, size: 11, color: FGTheme.textFaint)
        label.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let row = NSStackView(views: [label, field])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        return row
    }

    private func makeInlineField(_ title: String, _ field: NSView, width: CGFloat) -> NSStackView {
        let label = FGTheme.label(title, size: 10.5, color: FGTheme.textFaint)
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        let row = NSStackView(views: [label, field])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        return row
    }

    // MARK: - Plans

    private var mode: Mode { Mode(rawValue: modePopup.indexOfSelectedItem) ?? .replace }

    private func splitName(_ name: String) -> (base: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        var base = ns.deletingPathExtension
        if base.isEmpty { base = name }
        return (base, ext)
    }

    private func plans() -> [(URL, String)] {
        invalidRegex = false
        let start = max(0, Int(startField.stringValue) ?? 1)
        let step = max(1, Int(stepField.stringValue) ?? 1)
        let digits = max(1, digitsPopup.indexOfSelectedItem + 1)
        let template = templateField.stringValue
        let find = findField.stringValue
        let replacement = replaceField.stringValue
        let usesRegex = regexCheck.state == .on

        return items.enumerated().compactMap { index, item in
            let (base, ext) = splitName(item.name)
            var newBase = base
            var extensionEmbedded = false

            switch mode {
            case .replace:
                if !find.isEmpty {
                    if usesRegex {
                        let options: NSRegularExpression.Options = caseCheck.state == .on ? [] : [.caseInsensitive]
                        guard let regex = try? NSRegularExpression(pattern: find, options: options) else {
                            invalidRegex = true
                            return nil
                        }
                        newBase = regex.stringByReplacingMatches(in: base,
                                                                 range: NSRange(base.startIndex..., in: base),
                                                                 withTemplate: replacement)
                    } else {
                        let options: String.CompareOptions = caseCheck.state == .on ? [] : [.caseInsensitive]
                        newBase = base.replacingOccurrences(of: find, with: replacement, options: options)
                    }
                }
            case .sequence, .template:
                var text = template.isEmpty ? (mode == .sequence ? "{name}_{n}" : "{name}") : template
                if mode == .sequence && !text.contains("{n}") { text += "_{n}" }
                let number = String(format: "%0\(digits)d", start + index * step)
                let modified = Self.dateToken(item.modified)
                let created = Self.dateToken(Self.creationDate(of: item.url))
                let exif = Self.dateToken(Self.exifDate(of: item.url) ?? item.modified)
                text = text.replacingOccurrences(of: "{name}", with: base)
                text = text.replacingOccurrences(of: "{n}", with: number)
                text = text.replacingOccurrences(of: "{date}", with: Self.dateToken(Date()))
                text = text.replacingOccurrences(of: "{mtime}", with: modified)
                text = text.replacingOccurrences(of: "{btime}", with: created)
                text = text.replacingOccurrences(of: "{exif}", with: exif)
                if text.contains("{ext}") {
                    text = text.replacingOccurrences(of: "{ext}", with: transformExtension(ext, isDirectory: item.isDirectory))
                    extensionEmbedded = true
                }
                newBase = text
            }

            newBase = newBase.replacingOccurrences(of: "/", with: "-")
            newBase = transformCase(newBase)
            guard !newBase.isEmpty, newBase != ".", newBase != ".." else { return nil }

            var finalName: String
            if item.isDirectory {
                finalName = newBase
            } else if extensionEmbedded {
                finalName = newBase
            } else {
                let finalExt = transformExtension(ext, isDirectory: false)
                finalName = finalExt.isEmpty ? newBase : "\(newBase).\(finalExt)"
            }
            guard finalName != item.name else { return nil }
            return (item.url, finalName)
        }
    }

    private func transformCase(_ text: String) -> String {
        switch casePopup.indexOfSelectedItem {
        case 1: return text.lowercased()
        case 2: return text.uppercased()
        case 3: return text.capitalized
        default: return text
        }
    }

    private func transformExtension(_ ext: String, isDirectory: Bool) -> String {
        if isDirectory { return ext }
        switch extPopup.indexOfSelectedItem {
        case 1: return ext.lowercased()
        case 2: return ext.uppercased()
        case 3:
            let custom = extField.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return custom.replacingOccurrences(of: "/", with: "")
        default: return ext
        }
    }

    private static func dateToken(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }

    private static func creationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    private static func exifDate(of url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let value = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: value)
    }

    @objc private func modeChanged() {
        replaceStack.isHidden = mode != .replace
        sequenceStack.isHidden = mode == .replace
        refresh()
    }

    @objc private func extChanged() {
        extField.isEnabled = extPopup.indexOfSelectedItem == 3
        refresh()
    }

    @objc private func refresh() {
        let currentPlans = plans()
        if invalidRegex {
            previewText.string = "正则表达式无效，请检查语法"
            previewText.textColor = FGTheme.warn
            summaryLabel.stringValue = "规则错误"
            summaryLabel.textColor = FGTheme.warn
            applyButton.isEnabled = false
            return
        }
        let existingNames = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        let renamedSources = Set(currentPlans.map { $0.0.lastPathComponent.lowercased() })
        var seenTargets: [String: Int] = [:]
        for plan in currentPlans { seenTargets[plan.1.lowercased(), default: 0] += 1 }
        var lines: [String] = []
        var conflicts = 0

        for plan in currentPlans {
            let newName = plan.1
            let lower = newName.lowercased()
            let old = plan.0.lastPathComponent
            var issue = ""
            if seenTargets[lower, default: 0] > 1 {
                issue = "  ⚠ 批次内重名"
                conflicts += 1
            } else if existingNames.contains(newName) || existingNames.contains(where: { $0.lowercased() == lower }),
                      !renamedSources.contains(lower) {
                issue = "  ⚠ 已存在"
                conflicts += 1
            }
            lines.append("\(old)  →  \(newName)\(issue)")
        }

        previewText.string = lines.isEmpty ? "没有可应用的变化" : lines.joined(separator: "\n")
        previewText.textColor = conflicts > 0 ? FGTheme.warn : FGTheme.text
        summaryLabel.stringValue = conflicts > 0
            ? "\(currentPlans.count) 项改名 · \(conflicts) 个冲突，请调整规则"
            : "\(currentPlans.count) 项改名 · 无冲突"
        summaryLabel.textColor = conflicts > 0 ? FGTheme.warn : FGTheme.textDim
        applyButton.isEnabled = !currentPlans.isEmpty && conflicts == 0
    }

    func qaSetRules(template: String, caseIndex: Int, extIndex: Int, extValue: String = "") {
        modePopup.selectItem(at: 2)
        templateField.stringValue = template
        casePopup.selectItem(at: caseIndex)
        extPopup.selectItem(at: extIndex)
        extField.stringValue = extValue
        extField.isEnabled = extIndex == 3
        modeChanged()
    }

    func qaSetRegexRules(find: String, replace: String, caseIndex: Int = 0, extIndex: Int = 0) {
        modePopup.selectItem(at: 0)
        findField.stringValue = find
        replaceField.stringValue = replace
        regexCheck.state = .on
        caseCheck.state = .off
        casePopup.selectItem(at: caseIndex)
        extPopup.selectItem(at: extIndex)
        extField.isEnabled = extIndex == 3
        modeChanged()
    }

    func qaApply() { apply() }

    @objc private func apply() {
        let currentPlans = plans()
        guard !currentPlans.isEmpty else { return }
        if onApply?(currentPlans) == true {
            dismiss(nil)
        }
    }

    @objc private func cancel() {
        onCancel?()
        dismiss(nil)
    }
}

extension BatchRenameViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        refresh()
    }
}
