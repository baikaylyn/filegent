import AppKit

/// 窗格强调色的组合预设。每套都给深浅两组，保证白底和黑底都能看清。
enum FGPanePalette: String, CaseIterable {
    case glacier, sunset, forest, ocean, candy, graphite

    var title: String {
        switch self {
        case .glacier: return "冰川（青 / 绿 / 紫 / 蓝）"
        case .sunset:  return "日落（珊瑚 / 琥珀 / 玫红 / 梅紫）"
        case .forest:  return "森林（翡翠 / 青柠 / 蓝绿 / 苔绿）"
        case .ocean:   return "海盐（天蓝 / 水青 / 靛蓝 / 海沫）"
        case .candy:   return "糖果（粉 / 蜜桃 / 丁香 / 薄荷）"
        case .graphite:return "石墨（暖灰 / 冷灰 / 石板 / 银灰）"
        }
    }

    static var current: FGPanePalette {
        get {
            FGPanePalette(rawValue: UserDefaults.standard.string(forKey: "FileGentPanePalette") ?? "") ?? .glacier
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "FileGentPanePalette")
            NotificationCenter.default.post(name: .fgPanePaletteChanged, object: nil)
        }
    }

    func colors(light: Bool) -> [NSColor] {
        switch self {
        case .glacier:
            return light
                ? [NSColor(srgbRed: 0.02, green: 0.52, blue: 0.74, alpha: 1),
                   NSColor(srgbRed: 0.05, green: 0.58, blue: 0.36, alpha: 1),
                   NSColor(srgbRed: 0.44, green: 0.29, blue: 0.82, alpha: 1),
                   NSColor(srgbRed: 0.11, green: 0.34, blue: 0.84, alpha: 1)]
                : [NSColor(srgbRed: 0.22, green: 0.76, blue: 0.97, alpha: 1),
                   NSColor(srgbRed: 0.34, green: 0.91, blue: 0.60, alpha: 1),
                   NSColor(srgbRed: 0.64, green: 0.48, blue: 0.99, alpha: 1),
                   NSColor(srgbRed: 0.30, green: 0.54, blue: 1.00, alpha: 1)]
        case .sunset:
            return light
                ? [NSColor(srgbRed: 0.78, green: 0.22, blue: 0.16, alpha: 1),
                   NSColor(srgbRed: 0.72, green: 0.40, blue: 0.02, alpha: 1),
                   NSColor(srgbRed: 0.72, green: 0.16, blue: 0.38, alpha: 1),
                   NSColor(srgbRed: 0.52, green: 0.18, blue: 0.70, alpha: 1)]
                : [NSColor(srgbRed: 1.00, green: 0.45, blue: 0.36, alpha: 1),
                   NSColor(srgbRed: 1.00, green: 0.68, blue: 0.28, alpha: 1),
                   NSColor(srgbRed: 0.98, green: 0.40, blue: 0.62, alpha: 1),
                   NSColor(srgbRed: 0.78, green: 0.40, blue: 0.95, alpha: 1)]
        case .forest:
            return light
                ? [NSColor(srgbRed: 0.02, green: 0.50, blue: 0.30, alpha: 1),
                   NSColor(srgbRed: 0.34, green: 0.54, blue: 0.02, alpha: 1),
                   NSColor(srgbRed: 0.02, green: 0.48, blue: 0.46, alpha: 1),
                   NSColor(srgbRed: 0.28, green: 0.44, blue: 0.08, alpha: 1)]
                : [NSColor(srgbRed: 0.30, green: 0.87, blue: 0.55, alpha: 1),
                   NSColor(srgbRed: 0.64, green: 0.90, blue: 0.32, alpha: 1),
                   NSColor(srgbRed: 0.16, green: 0.78, blue: 0.76, alpha: 1),
                   NSColor(srgbRed: 0.48, green: 0.72, blue: 0.34, alpha: 1)]
        case .ocean:
            return light
                ? [NSColor(srgbRed: 0.06, green: 0.36, blue: 0.76, alpha: 1),
                   NSColor(srgbRed: 0.02, green: 0.52, blue: 0.56, alpha: 1),
                   NSColor(srgbRed: 0.22, green: 0.24, blue: 0.76, alpha: 1),
                   NSColor(srgbRed: 0.04, green: 0.46, blue: 0.34, alpha: 1)]
                : [NSColor(srgbRed: 0.34, green: 0.68, blue: 1.00, alpha: 1),
                   NSColor(srgbRed: 0.24, green: 0.86, blue: 0.86, alpha: 1),
                   NSColor(srgbRed: 0.40, green: 0.48, blue: 0.98, alpha: 1),
                   NSColor(srgbRed: 0.36, green: 0.80, blue: 0.64, alpha: 1)]
        case .candy:
            return light
                ? [NSColor(srgbRed: 0.78, green: 0.18, blue: 0.42, alpha: 1),
                   NSColor(srgbRed: 0.76, green: 0.36, blue: 0.12, alpha: 1),
                   NSColor(srgbRed: 0.50, green: 0.24, blue: 0.74, alpha: 1),
                   NSColor(srgbRed: 0.02, green: 0.52, blue: 0.42, alpha: 1)]
                : [NSColor(srgbRed: 1.00, green: 0.50, blue: 0.74, alpha: 1),
                   NSColor(srgbRed: 1.00, green: 0.64, blue: 0.46, alpha: 1),
                   NSColor(srgbRed: 0.78, green: 0.56, blue: 1.00, alpha: 1),
                   NSColor(srgbRed: 0.44, green: 0.92, blue: 0.78, alpha: 1)]
        case .graphite:
            return light
                ? [NSColor(srgbRed: 0.30, green: 0.33, blue: 0.38, alpha: 1),
                   NSColor(srgbRed: 0.36, green: 0.40, blue: 0.46, alpha: 1),
                   NSColor(srgbRed: 0.26, green: 0.30, blue: 0.36, alpha: 1),
                   NSColor(srgbRed: 0.44, green: 0.47, blue: 0.52, alpha: 1)]
                : [NSColor(white: 0.78, alpha: 1),
                   NSColor(white: 0.68, alpha: 1),
                   NSColor(white: 0.58, alpha: 1),
                   NSColor(white: 0.88, alpha: 1)]
        }
    }
}

extension Notification.Name {
    static let fgPanePaletteChanged = Notification.Name("FGPanePaletteChanged")
}
import QuartzCore

enum FGAppearanceMode: String, CaseIterable {
    /// 炫彩：原来的深色 Aurora，彩色光晕最明显。
    case dark
    /// 纯黑：底色压到 #000，只留极少量窗格光晕，适合 OLED / 夜间。
    case black
    /// 薄纱：白色半透明玻璃，桌面模糊透进来，文字仍是深色。
    case frosted
    case light

    var title: String {
        switch self {
        case .dark: return "炫彩"
        case .black: return "纯黑"
        case .frosted: return "薄纱"
        case .light: return "浅色"
        }
    }
}

enum FGTheme {
    // MARK: - 外观模式

    static let appearanceKey = "FileGentAppearanceMode"
    static var mode: FGAppearanceMode =
        FGAppearanceMode(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .black

    /// 薄纱也是浅色文字体系，只是底色从纯白变成半透明雾白。
    static var isLight: Bool { mode == .light || mode == .frosted }
    static var isBlack: Bool { mode == .black }
    static var isFrosted: Bool { mode == .frosted }

    static var windowAppearance: NSAppearance? {
        NSAppearance(named: isLight ? .aqua : .darkAqua)
    }

    /// 切换模式只改全局状态与 NSApp 外观；窗口内容由 AppDelegate 重建。
    static func applyMode(_ newMode: FGAppearanceMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: appearanceKey)
        NSApp.appearance = windowAppearance
    }

    private static func pick(_ dark: NSColor, _ light: NSColor) -> NSColor { isLight ? light : dark }

    /// 叠在底色上的白/黑蒙层：深色模式提亮，浅色模式压暗。
    static func overlay(_ alpha: CGFloat) -> NSColor {
        isLight ? NSColor(white: 0.0, alpha: alpha) : NSColor(white: 1.0, alpha: alpha)
    }

    /// 大面积底衬：深色模式用黑，浅色模式用白。
    static func shade(_ alpha: CGFloat) -> NSColor {
        isLight ? NSColor(white: 1.0, alpha: alpha) : NSColor(white: 0.0, alpha: alpha)
    }

    // MARK: - 色板

    /// 主强调色：偏冷的湖水青；浅色下压深，保证白底上的对比度。
    static var accent: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.04, green: 0.48, blue: 0.67, alpha: 1) }
        return pick(NSColor(srgbRed: 0.38, green: 0.82, blue: 1.00, alpha: 1),
                    NSColor(srgbRed: 0.02, green: 0.50, blue: 0.73, alpha: 1))
    }
    static var accentDeep: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.06, green: 0.30, blue: 0.54, alpha: 1) }
        return pick(NSColor(srgbRed: 0.16, green: 0.46, blue: 0.98, alpha: 1),
                    NSColor(srgbRed: 0.05, green: 0.32, blue: 0.70, alpha: 1))
    }
    /// 治愈系辅色：薄荷、薰衣草、暖桃。只用于光晕与点缀，不抢主色。
    static var mint: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.05, green: 0.55, blue: 0.40, alpha: 1) }
        return pick(NSColor(srgbRed: 0.42, green: 0.95, blue: 0.79, alpha: 1),
                    NSColor(srgbRed: 0.04, green: 0.60, blue: 0.45, alpha: 1))
    }
    static var lavender: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.43, green: 0.29, blue: 0.78, alpha: 1) }
        return pick(NSColor(srgbRed: 0.67, green: 0.58, blue: 0.99, alpha: 1),
                    NSColor(srgbRed: 0.44, green: 0.30, blue: 0.82, alpha: 1))
    }
    static var peach: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.80, green: 0.40, blue: 0.22, alpha: 1) }
        return pick(NSColor(srgbRed: 1.00, green: 0.73, blue: 0.58, alpha: 1),
                    NSColor(srgbRed: 0.82, green: 0.42, blue: 0.24, alpha: 1))
    }

    static var bg: NSColor {
        if isBlack { return NSColor(white: 0.0, alpha: 1) }
        if isFrosted { return NSColor(srgbRed: 0.98, green: 0.985, blue: 0.995, alpha: 0.62) }
        return pick(NSColor(srgbRed: 0.031, green: 0.041, blue: 0.055, alpha: 1),
                    NSColor(srgbRed: 0.955, green: 0.965, blue: 0.980, alpha: 1))
    }
    static var bgLift: NSColor {
        if isBlack { return NSColor(white: 0.055, alpha: 1) }
        if isFrosted { return NSColor(white: 1.0, alpha: 0.84) }
        return pick(NSColor(srgbRed: 0.055, green: 0.072, blue: 0.094, alpha: 1),
                    NSColor(srgbRed: 0.995, green: 0.997, blue: 1.000, alpha: 1))
    }
    /// 给普通不透明白底窗口用：薄纱模式下不能真的半透明，否则会透出窗口后面的黑。
    static var opaqueBG: NSColor {
        if isFrosted { return NSColor(srgbRed: 0.97, green: 0.975, blue: 0.985, alpha: 1) }
        return bg
    }
    static var panel: NSColor { overlay(0.045) }
    static var panelHover: NSColor { overlay(0.075) }
    static var stroke: NSColor { overlay(0.075) }
    static var strokeSoft: NSColor { overlay(0.045) }
    static var strokeStrong: NSColor { overlay(0.13) }
    static var text: NSColor {
        pick(NSColor(white: 0.94, alpha: 1), NSColor(srgbRed: 0.10, green: 0.13, blue: 0.18, alpha: 1))
    }
    static var textDim: NSColor {
        pick(NSColor(white: 0.72, alpha: 1), NSColor(srgbRed: 0.32, green: 0.36, blue: 0.42, alpha: 1))
    }
    static var textFaint: NSColor {
        pick(NSColor(white: 0.54, alpha: 1), NSColor(srgbRed: 0.44, green: 0.48, blue: 0.54, alpha: 1))
    }
    /// 播放器这类固定黑底窗口用的文字，不能跟全局浅色主题一起变黑。
    static let onDarkText = NSColor(white: 0.94, alpha: 1)
    static let onDarkDim = NSColor(white: 0.72, alpha: 1)
    static let onDarkFaint = NSColor(white: 0.54, alpha: 1)
    /// 文件类型的统一着色：全冷色家族，避免系统红/粉/橙把整体配色拉花。
    static var fileImage: NSColor { mint }
    static var fileVideo: NSColor { lavender }
    static var fileAudio: NSColor {
        pick(NSColor(srgbRed: 0.56, green: 0.64, blue: 0.95, alpha: 1),
             NSColor(srgbRed: 0.25, green: 0.40, blue: 0.78, alpha: 1))
    }
    static var filePDF: NSColor {
        pick(NSColor(srgbRed: 0.66, green: 0.78, blue: 0.96, alpha: 1),
             NSColor(srgbRed: 0.28, green: 0.46, blue: 0.78, alpha: 1))
    }

    static var danger: NSColor {
        pick(NSColor(srgbRed: 1.0, green: 0.42, blue: 0.38, alpha: 1),
             NSColor(srgbRed: 0.78, green: 0.16, blue: 0.16, alpha: 1))
    }
    /// 锁定标记色（琥珀），和危险色区分开：锁定不是错误，只是提醒。
    static var warn: NSColor {
        pick(NSColor(srgbRed: 0.98, green: 0.67, blue: 0.31, alpha: 1),
             NSColor(srgbRed: 0.70, green: 0.40, blue: 0.02, alpha: 1))
    }

    /// 多窗格各自的强调色：按用户选的配色组合取色，浅色下整体压深保证白底区分度。
    static var paneAccents: [NSColor] {
        FGPanePalette.current.colors(light: isLight)
    }

    static func paneAccent(_ index: Int) -> NSColor {
        let accents = paneAccents
        return accents[((index % accents.count) + accents.count) % accents.count]
    }

    // MARK: - 字体

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    private static let symbolCache = NSCache<NSString, NSImage>()

    /// SF Symbol 按「名字 + 字号 + 字重」缓存：行视图滚动复用时每帧都会取图标，
    /// 每次都重新建 NSImage + SymbolConfiguration 是白白的开销。
    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        let key = "\(name)|\(size)|\(weight.rawValue)" as NSString
        if let cached = symbolCache.object(forKey: key) { return cached }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let configured = image.withSymbolConfiguration(config) else { return nil }
        symbolCache.setObject(configured, forKey: key)
        return configured
    }

    /// 把「铺满整块」的图标（App 图标、QuickLook 缩略图）收进统一画布再绘制。
    /// 不收的话它们会顶满 21pt 图标位，而 SF Symbol 只有 13pt 左右，
    /// 看上去就像点一下图标被放大了一圈。
    static func paddedIcon(_ image: NSImage, size: CGFloat, inset: CGFloat) -> NSImage {
        let canvas = NSSize(width: size, height: size)
        let output = NSImage(size: canvas)
        output.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        let inner = max(size - inset * 2, 1)
        let source = image.size.width > 0 && image.size.height > 0
            ? image.size : NSSize(width: inner, height: inner)
        let ratio = min(inner / source.width, inner / source.height)
        let drawSize = NSSize(width: source.width * ratio, height: source.height * ratio)
        image.draw(in: NSRect(x: (size - drawSize.width) / 2, y: (size - drawSize.height) / 2,
                              width: drawSize.width, height: drawSize.height),
                   from: .zero, operation: .sourceOver, fraction: 1)
        output.unlockFocus()
        return output
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = FGTheme.text) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font(size, weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        return field
    }

    /// 分组小标题：小字号 + 字距 + 灰阶。侧栏与检查器共用，建立统一的节奏。
    static func sectionLabel(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text.uppercased())
        field.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
            .font: font(9.5, .semibold),
            .foregroundColor: textFaint,
            .kern: 1.4
        ])
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        field.maximumNumberOfLines = 1
        return field
    }

    /// 1px 分隔线。
    static func hairline(_ color: NSColor = FGTheme.strokeSoft) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }
}

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1.0) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                  green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(hex & 0xFF) / 255.0,
                  alpha: alpha)
    }
}

// MARK: - 背景与光晕

final class FGGradientView: NSView {
    private var storedColors: [NSColor]
    var colors: [NSColor] {
        get { storedColors }
        set {
            storedColors = newValue
            applyColors()
        }
    }
    var startPoint = CGPoint(x: 0.5, y: 1.0) {
        didSet { gradient.startPoint = startPoint }
    }
    var endPoint = CGPoint(x: 0.5, y: 0.0) {
        didSet { gradient.endPoint = endPoint }
    }

    private let gradient = CAGradientLayer()

    init(colors: [NSColor]) {
        self.storedColors = colors
        super.init(frame: .zero)
        wantsLayer = true
        layer = gradient
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // 窗口拖拽改变大小时，CALayer 默认会给 bounds 补一段隐式动画，
        // 细横条就会“追着旧宽度跑”留下拖尾。这里必须硬同步。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    /// 渐变颜色平滑过渡（窗格激活 / 取消激活时头部染色换档用）。
    /// 底层渐变层是独立 sublayer，开 CATransaction 就能走隐式动画，不用手动补 CABasicAnimation。
    func setColors(_ newColors: [NSColor], animated: Bool, duration: Double = 0.28) {
        guard animated, !fgReduceMotion, window != nil else {
            colors = newColors
            return
        }
        storedColors = newColors
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(fgNativeTiming)
        gradient.colors = newColors.map { $0.cgColor }
        gradient.locations = gradientLocations(for: newColors.count)
        CATransaction.commit()
    }

    private func gradientLocations(for count: Int) -> [NSNumber] {
        count > 1 ? (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) } : [0, 1]
    }

    private func applyColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        gradient.colors = storedColors.map { $0.cgColor }
        gradient.locations = gradientLocations(for: storedColors.count)
    }
}

/// 窗格 / 面板底下的「极光」：一层很暗的竖向渐变 + 两团几乎看不见的彩色辉光 + 暗角。
/// 只负责氛围，不参与命中测试；所有数值刻意压得很低，避免变成廉价霓虹。
final class FGAuroraBackdropView: NSView {
    private let base = CAGradientLayer()
    private let cool = CAGradientLayer()
    private let warm = CAGradientLayer()
    private let vignette = CAGradientLayer()
    private let glowIntensity: CGFloat

    init(accent: NSColor, intensity: CGFloat = 1.0) {
        glowIntensity = intensity
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        if FGTheme.isBlack {
            // 纯黑模式底色必须是真 #000，光晕只作为极淡的点缀。
            base.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        } else if FGTheme.isFrosted {
            // 白色薄纱：一层半透明雾白盖住 behindWindow 的桌面模糊。
            base.colors = [
                NSColor(white: 1.0, alpha: 0.20).cgColor,
                NSColor(white: 0.93, alpha: 0.36).cgColor,
                NSColor(white: 0.86, alpha: 0.48).cgColor
            ]
        } else if FGTheme.isLight {
            base.colors = [
                NSColor(srgbRed: 0.995, green: 0.997, blue: 1.000, alpha: 1).cgColor,
                NSColor(srgbRed: 0.955, green: 0.965, blue: 0.980, alpha: 1).cgColor,
                NSColor(srgbRed: 0.925, green: 0.940, blue: 0.962, alpha: 1).cgColor
            ]
        } else {
            base.colors = [
                NSColor(srgbRed: 0.052, green: 0.072, blue: 0.098, alpha: 1).cgColor,
                NSColor(srgbRed: 0.031, green: 0.041, blue: 0.055, alpha: 1).cgColor,
                NSColor(srgbRed: 0.024, green: 0.031, blue: 0.041, alpha: 1).cgColor
            ]
        }
        base.locations = [0, 0.55, 1]
        base.startPoint = CGPoint(x: 0.5, y: 1.0)
        base.endPoint = CGPoint(x: 0.5, y: 0.0)

        configure(cool, color: accent,
                  alpha: (FGTheme.isBlack ? 0.095 : (FGTheme.isFrosted ? 0.055 : (FGTheme.isLight ? 0.085 : 0.17))) * intensity,
                  center: CGPoint(x: 0.10, y: 1.02), edge: CGPoint(x: 0.85, y: 0.05))
        configure(warm, color: FGTheme.lavender,
                  alpha: (FGTheme.isBlack ? 0.022 : (FGTheme.isFrosted ? 0.018 : (FGTheme.isLight ? 0.030 : 0.055))) * intensity,
                  center: CGPoint(x: 0.92, y: 0.94), edge: CGPoint(x: 0.25, y: 0.10))

        vignette.type = .radial
        vignette.colors = [NSColor.clear.cgColor,
                           NSColor(white: 0.0, alpha: FGTheme.isBlack ? 0.0 : (FGTheme.isFrosted ? 0.045 : (FGTheme.isLight ? 0.055 : 0.22))).cgColor]
        vignette.locations = [0.42, 1.0]
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.45, y: 1.45)

        [base, cool, warm, vignette].forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 多窗格各用各的强调色时，只换那团冷光，不动底层渐变。
    /// animated = true 时让光晕颜色平滑过渡（切换活动窗格时用）。
    func setAccent(_ accent: NSColor, animated: Bool = false) {
        let alpha = (FGTheme.isBlack ? 0.095 : (FGTheme.isFrosted ? 0.055 : (FGTheme.isLight ? 0.085 : 0.17))) * glowIntensity
        CATransaction.begin()
        if animated && !fgReduceMotion {
            CATransaction.setAnimationDuration(0.32)
            CATransaction.setAnimationTimingFunction(fgNativeTiming)
            cool.colors = [accent.withAlphaComponent(alpha).cgColor, accent.withAlphaComponent(0).cgColor]
        } else {
            CATransaction.setDisableActions(true)
            configure(cool, color: accent, alpha: alpha,
                      center: CGPoint(x: 0.10, y: 1.02), edge: CGPoint(x: 0.85, y: 0.05))
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        [base, cool, warm, vignette].forEach { $0.frame = bounds }
        CATransaction.commit()
    }

    private func configure(_ layer: CAGradientLayer, color: NSColor, alpha: CGFloat,
                           center: CGPoint, edge: CGPoint) {
        layer.type = .radial
        layer.colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor]
        layer.locations = [0, 1]
        layer.startPoint = center
        layer.endPoint = edge
    }
}

/// 检查器 / 卡片用的玻璃底：深色半透明 + 1px 内描边，角落里有一点高光。
final class FGCardView: NSView {
    private let sheen = CAGradientLayer()

    init(radius: CGFloat = 12, fill: NSColor = FGTheme.panel,
         border: NSColor = FGTheme.strokeSoft) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor
        layer?.borderWidth = 1

        sheen.colors = [FGTheme.overlay(0.05).cgColor, NSColor.clear.cgColor]
        sheen.locations = [0, 0.6]
        sheen.startPoint = CGPoint(x: 0.5, y: 1.0)
        sheen.endPoint = CGPoint(x: 0.5, y: 0.0)
        layer?.addSublayer(sheen)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheen.frame = bounds
        CATransaction.commit()
    }
}

/// 侧栏 / 检查器共用的背景：真·材质模糊 + 一层很淡的色调。
/// 纯 `backgroundColor` 叠 alpha 只是变暗，不会透出后面的内容，也谈不上玻璃。
final class FGGlassBackground: NSVisualEffectView {
    private let aurora: FGAuroraBackdropView

    init(material: NSVisualEffectView.Material, tint: NSColor, accent: NSColor = FGTheme.accent) {
        aurora = FGAuroraBackdropView(accent: accent, intensity: 0.85)
        super.init(frame: .zero)
        blendingMode = FGTheme.isFrosted ? .behindWindow : .withinWindow
        state = .active
        self.material = material
        wantsLayer = true

        let wash = FGPassThroughView()
        wash.wantsLayer = true
        // 纯黑模式不要材质透出的灰雾：整块铺黑，再把极光放到黑底上面。
        let washColor: NSColor = FGTheme.isBlack
            ? .black
            : (FGTheme.isFrosted ? NSColor(white: 1.0, alpha: 0.48) : tint)
        wash.layer?.backgroundColor = washColor.cgColor
        wash.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wash)
        NSLayoutConstraint.activate([
            wash.leadingAnchor.constraint(equalTo: leadingAnchor),
            wash.trailingAnchor.constraint(equalTo: trailingAnchor),
            wash.topAnchor.constraint(equalTo: topAnchor),
            wash.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // 极光压在色调层下面，透过材质只是极淡的一层氛围色。
        aurora.translatesAutoresizingMaskIntoConstraints = false
        addSubview(aurora, positioned: FGTheme.isBlack ? .above : .below, relativeTo: wash)
        NSLayoutConstraint.activate([
            aurora.leadingAnchor.constraint(equalTo: leadingAnchor),
            aurora.trailingAnchor.constraint(equalTo: trailingAnchor),
            aurora.topAnchor.constraint(equalTo: topAnchor),
            aurora.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 只做背景色的覆盖层，不参与命中测试。
final class FGPassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FGGlassPanel: NSView {
    var fillColor: NSColor = FGTheme.panel {
        didSet { layer?.backgroundColor = fillColor.cgColor }
    }
    var borderColor: NSColor = FGTheme.stroke {
        didSet { layer?.borderColor = borderColor.cgColor }
    }
    var radius: CGFloat = 10 {
        didSet { layer?.cornerRadius = radius }
    }

    init(radius: CGFloat = 10, fill: NSColor = FGTheme.panel, border: NSColor = FGTheme.stroke) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - 控件

final class FGButton: NSButton {
    private var tracking: NSTrackingArea?
    private let normalFill: NSColor
    private let hoverFill: NSColor
    private let tint: NSColor
    private let hoverTint: NSColor?

    init(symbol: String, tooltip: String, size: CGFloat = 28, tint: NSColor = FGTheme.textDim,
         hoverTint: NSColor? = nil) {
        self.normalFill = FGTheme.overlay(0.035)
        self.hoverFill = FGTheme.overlay(0.105)
        self.tint = tint
        self.hoverTint = hoverTint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        image = FGTheme.symbol(symbol, size: size <= 26 ? 12 : 13)
        imagePosition = .imageOnly
        contentTintColor = tint
        toolTip = tooltip
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = normalFill.cgColor
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        fgTransitionBackground(layer, to: hoverFill, duration: 0.14)
        if let hoverTint { contentTintColor = hoverTint }
    }

    override func mouseExited(with event: NSEvent) {
        fgTransitionBackground(layer, to: normalFill, duration: 0.14)
        contentTintColor = tint
    }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1.0 : 0.32 }
    }
}

/// 框选矩形：不是普通实心浮层，而是「极淡强调色 + 虚线边」，
/// 既看得清范围，又不会把框里的文件名盖住。
final class FGMarqueeView: NSView {
    private let accent: NSColor

    init(accent: NSColor) {
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        accent.withAlphaComponent(0.055).setFill()
        path.fill()
        accent.withAlphaComponent(0.72).setStroke()
        path.lineWidth = 1
        let dashes: [CGFloat] = [4, 3]
        dashes.withUnsafeBufferPointer {
            path.setLineDash($0.baseAddress, count: 2, phase: 0)
        }
        path.stroke()
    }
}

/// 面包屑里的单个路径段：悬停时浮出一层很淡的底，点击依然是原来的跳转行为。
/// 磁盘占用条：细、圆、冷渐变，只做信息可视化，不承接任何交互。
final class FGBarView: NSView {
    private let fraction: CGFloat
    private let tint: NSColor

    init(fraction: CGFloat, tint: NSColor) {
        self.fraction = min(max(fraction, 0), 1)
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        FGTheme.overlay(0.06).setFill()
        track.fill()

        let width = bounds.width * fraction
        guard width > 0.5 else { return }
        let fillRect = NSRect(x: 0, y: 0, width: max(width, bounds.height), height: bounds.height)
        let fill = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        NSGradient(starting: tint.withAlphaComponent(0.55),
                   ending: FGTheme.mint.withAlphaComponent(0.85))?.draw(in: fill, angle: 0)
    }
}

final class FGSegmentButton: NSButton {
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        fgTransitionBackground(layer, to: FGTheme.overlay(0.075), duration: 0.12)
    }

    override func mouseExited(with event: NSEvent) {
        fgTransitionBackground(layer, to: .clear, duration: 0.16)
    }
}

final class FGRowView: NSTableRowView {
    var accent: NSColor = FGTheme.accent
    private var tracking: NSTrackingArea?
    private var hovering = false {
        didSet { needsDisplay = true }
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func drawBackground(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 6, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)

        if isSelected {
            accent.withAlphaComponent(0.14).setFill()
            path.fill()

            // 顶部一条更亮的内高光，像玻璃边缘接住光。
            let shine = NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.maxY - 1.5,
                                                         width: rect.width, height: 1.5),
                                     xRadius: 0.75, yRadius: 0.75)
            accent.withAlphaComponent(0.30).setFill()
            shine.fill()

            accent.withAlphaComponent(0.42).setStroke()
            path.lineWidth = 1
            path.stroke()

            let bar = NSRect(x: rect.minX + 1.5, y: rect.minY + 8, width: 3, height: rect.height - 16)
            accent.withAlphaComponent(0.95).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        } else if hovering {
            FGTheme.overlay(0.04).setFill()
            path.fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

// MARK: - 动效

func fgAnimate(_ duration: Double = 0.22, _ animations: @escaping () -> Void) {
    NSAnimationContext.runAnimationGroup { context in
        context.duration = fgReduceMotion ? 0 : duration
        context.timingFunction = fgNativeTiming
        animations()
    }
}

/// 带一点回弹的缓动，专门给「展开 / 切换 / 浮出」这类动作。
func fgAnimateSpring(_ duration: Double = 0.34, _ animations: @escaping () -> Void) {
    NSAnimationContext.runAnimationGroup { context in
        context.duration = fgReduceMotion ? 0 : duration
        context.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)
        animations()
    }
}

/// 背景色渐变而不是硬切。CALayer 在视图层里默认不加隐式动画，这里显式补一条。
func fgTransitionBackground(_ layer: CALayer?, to color: NSColor, duration: Double = 0.18) {
    guard let layer else { return }
    if duration <= 0 || fgReduceMotion {
        layer.removeAnimation(forKey: "fg.bg")
        layer.backgroundColor = color.cgColor
        return
    }
    let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor
    let animation = CABasicAnimation(keyPath: "backgroundColor")
    animation.fromValue = from
    animation.toValue = color.cgColor
    animation.duration = duration
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(animation, forKey: "fg.bg")
    layer.backgroundColor = color.cgColor
}

/// 柔和呼吸：给空态插画用，慢到几乎察觉不到，只让画面「活着」。
func fgStartBreathing(_ view: NSView, scale: CGFloat = 1.035, duration: Double = 2.8) {
    let animation = CABasicAnimation(keyPath: "transform.scale")
    animation.fromValue = 1.0
    animation.toValue = scale
    animation.duration = duration
    animation.autoreverses = true
    animation.repeatCount = .infinity
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    view.wantsLayer = true
    view.layer?.add(animation, forKey: "fg.breath")
}

/// 空态用的柔光球：一圈极淡的径向光，中心托着一个图标。
/// 呼吸动画由调用方挂上，半径与色彩都刻意做得很低，不刺眼。
final class FGOrbView: NSView {
    private let glow = CAGradientLayer()
    private let core = CAGradientLayer()

    var tint: NSColor = FGTheme.accent {
        didSet { applyTint() }
    }

    init(tint: NSColor = FGTheme.accent, size: CGFloat = 88) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true

        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1.0, y: 1.0)

        core.type = .radial
        core.startPoint = CGPoint(x: 0.5, y: 0.52)
        core.endPoint = CGPoint(x: 0.92, y: 0.98)

        layer?.addSublayer(glow)
        layer?.addSublayer(core)
        applyTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = bounds
        core.frame = bounds
        CATransaction.commit()
    }

    private func applyTint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.colors = [tint.withAlphaComponent(0.16).cgColor, tint.withAlphaComponent(0).cgColor]
        glow.locations = [0, 1]
        core.colors = [FGTheme.overlay(0.055).cgColor,
                       tint.withAlphaComponent(0.035).cgColor,
                       NSColor.clear.cgColor]
        core.locations = [0, 0.55, 1]
        CATransaction.commit()
    }
}
