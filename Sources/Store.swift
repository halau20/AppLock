import Foundation

/// ロック対象のアプリと設定。パスワードはどこにも保存しない（認証はmacOSに任せる）。
final class Store {
    private let d = UserDefaults.standard

    /// バンドルID → 表示名
    var apps: [String: String] {
        get { d.dictionary(forKey: "apps") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "apps") }
    }

    /// 使わなくなってから自動でロックするまでの秒数。0は「しない」。
    var relockSeconds: Double {
        get { d.object(forKey: "relockSeconds") as? Double ?? 300 }
        set { d.set(newValue, forKey: "relockSeconds") }
    }
}
