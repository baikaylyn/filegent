import AppKit
import QuartzCore
import QuickLookThumbnailing

// MARK: - 动效总开关

/// 系统开了「减弱动态效果」时，所有过渡直接到位：不滑动、不缩放，只保留最必要的状态变化。
var fgReduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

/// 苹果原生的那种「快起慢收」曲线：起步利落，收尾柔和，不弹过头。
let fgNativeTiming = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

// MARK: - 图标 / 缩略图缓存

/// 文件图标与 Quick Look 缩略图的统一缓存。
/// 列表和图标视图滚动时行 / 格子会反复复用：没有缓存的话每复用一次都要
/// 重新走 `NSWorkspace.icon(forFile:)` + `lockFocus` 重绘 + QL 缩略图请求，
/// 快速滚动时主线程直接被这些小活儿拖掉帧。这里按「路径 + 尺寸」缓存最终图像，
/// 并发的同尺寸缩略图请求合并成一次。
final class FGIconCache {
    static let shared = FGIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: [(NSImage?) -> Void]] = [:]
    private let lock = NSLock()

    private init() {
        cache.countLimit = 1500
    }

    /// NSWorkspace 拿到的原始文件图标（不缩放），按路径缓存。
    func rawFileIcon(for url: URL) -> NSImage {
        let key = "raw:\(url.path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(icon, forKey: key)
        return icon
    }

    /// 已按统一画布内缩的 NSWorkspace 图标（包 / 未知类型用）。
    func paddedFileIcon(for url: URL, size: CGFloat, inset: CGFloat) -> NSImage {
        let key = "pad:\(url.path)|\(Int(size))|\(Int(inset * 10))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let padded = FGTheme.paddedIcon(rawFileIcon(for: url), size: size, inset: inset)
        cache.setObject(padded, forKey: key)
        return padded
    }

    /// 已缓存就立即在主线程回调；没有就发一次 QL 请求，同参数请求合并。
    /// 回调统一在主线程，传回的图已经按 pointSize / inset 收进统一画布。
    func thumbnail(for url: URL, requestPointSize: CGFloat, pointSize: CGFloat, inset: CGFloat,
                   completion: @escaping (NSImage?) -> Void) {
        let cacheKey = "thumb:\(url.path)|\(Int(requestPointSize))|\(Int(pointSize))|\(Int(inset * 10))"
        if let cached = cache.object(forKey: cacheKey as NSString) {
            completion(cached)
            return
        }
        lock.lock()
        if inFlight[cacheKey] != nil {
            inFlight[cacheKey]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[cacheKey] = [completion]
        lock.unlock()

        let request = QLThumbnailGenerator.Request(fileAt: url,
                                                   size: NSSize(width: requestPointSize, height: requestPointSize),
                                                   scale: 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let self else { return }
            let result = representation.map { FGTheme.paddedIcon($0.nsImage, size: pointSize, inset: inset) }
            DispatchQueue.main.async {
                if let result { self.cache.setObject(result, forKey: cacheKey as NSString) }
                self.lock.lock()
                let callbacks = self.inFlight.removeValue(forKey: cacheKey) ?? []
                self.lock.unlock()
                callbacks.forEach { $0(result) }
            }
        }
    }
}

// MARK: - 内容切换过渡

/// 目录切换 / 标签切换时的方向：新画面从哪一侧轻轻推上来。
enum FGNavDirection {
    case forward   // 进入更深一层 / 前进 / 切到右侧标签
    case backward  // 后退 / 切到左侧标签
    case fade      // 只做淡入

    var slide: CGFloat {
        switch self {
        case .forward: return -1
        case .backward: return 1
        case .fade: return 0
        }
    }
}

/// 新内容入场：极短促的淡入 + 14pt 横向推进归零（纯 layer 动画，不拍快照、不阻塞主线程）。
/// 和系统里的 push / pop 一样，只给「画面换了」一个方向上的呼吸感，不拖慢操作。
func fgPlayContentEntrance(_ view: NSView, direction: FGNavDirection, duration: Double = 0.24) {
    guard !fgReduceMotion, let layer = view.layer else { return }
    layer.removeAnimation(forKey: "fg.navIn")
    let group = CAAnimationGroup()
    group.duration = duration
    group.timingFunction = fgNativeTiming
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = direction == .fade ? 0.0 : 0.35
    fade.toValue = 1.0
    let move = CABasicAnimation(keyPath: "transform.translation.x")
    move.fromValue = -direction.slide * 14
    move.toValue = 0
    group.animations = [fade, move]
    group.isRemovedOnCompletion = true
    layer.add(group, forKey: "fg.navIn")
}

// MARK: - 窗口出场

/// 新建 / 唤起的窗口淡入（不改变尺寸和位置，不和 autosave / 级联摆放打架）。
/// 已经可见的窗口只前置，不重复淡入。
func fgPresentWindow(_ window: NSWindow?) {
    guard let window else { return }
    // 已经可见且不是等待淡入的透明窗口：只前置，不重复淡入。
    if window.isVisible && window.alphaValue > 0.01 {
        window.makeKeyAndOrderFront(nil)
        return
    }
    if fgReduceMotion {
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        return
    }
    window.alphaValue = 0
    window.makeKeyAndOrderFront(nil)
    NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.22
        ctx.timingFunction = fgNativeTiming
        window.animator().alphaValue = 1
    }
}