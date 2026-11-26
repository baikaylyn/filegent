import Foundation

/// 多窗格相关的持久化设置。
enum PanePreferences {
    private static let defaultCountKey = "FileGentDefaultPaneCount"
    private static let rememberKey = "FileGentRememberPaneLayout"
    private static let lastCountKey = "FileGentLastPaneCount"

    /// 1 / 2 / 3 / 4 四种布局；三栏为三列，四栏为井字。
    static let supportedCounts = [1, 2, 3, 4]

    static var defaultCount: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: defaultCountKey)
            return supportedCounts.contains(value) ? value : 1
        }
        set { UserDefaults.standard.set(newValue, forKey: defaultCountKey) }
    }

    /// 默认开启：关掉之后每次启动都按 `defaultCount` 来，不再记住上次。
    static var remembersLastLayout: Bool {
        get {
            if UserDefaults.standard.object(forKey: rememberKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: rememberKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: rememberKey) }
    }

    static var lastCount: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: lastCountKey)
            return supportedCounts.contains(value) ? value : defaultCount
        }
        set { UserDefaults.standard.set(newValue, forKey: lastCountKey) }
    }

    /// 启动时实际使用的窗格数。
    static var startupCount: Int {
        remembersLastLayout ? lastCount : defaultCount
    }
}
