import AppKit

/// 対象アプリを監視し、認証が済むまで隠しておく。時間切れで開くことはない。
final class Locker {
    let store: Store
    private let auth: Authenticator
    private let covers = Covers()

    /// 認証済みのアプリ。認証したときに動いていたプロセスだけに効き、開き直した分には引き継がない
    private struct Unlock { var last: Date; let pids: Set<pid_t> }
    private var unlocked: [String: Unlock] = [:]
    private var authing: String?
    private var pending: String?
    private var generation = 0
    private var fastTimer: Timer?
    private var slowTimer: Timer?
    /// 裏で動いていても反応が遅れないようにする
    private var activity: NSObjectProtocol?
    /// ロック対象の前に使っていたアプリ。キャンセルしたらここへ戻す
    private var previous: NSRunningApplication?
    private var watchUntil = Date.distantPast
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(store: Store, auth: Authenticator) {
        self.store = store
        self.auth = auth
        covers.onClick = { [weak self] id in self?.requestUnlock(id) }
    }

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                        reason: "ロック対象のアプリを見張る")
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.appeared($0) }
        observe(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.appeared($0) }
        observe(ws, NSWorkspace.didUnhideApplicationNotification) { [weak self] n in
            guard let self, let app = Self.app(n), self.isLocked(app) else { return }
            self.shield(app)
            // 最前面のまま隠れていたアプリは「前面に来た」通知が出ないので、ここで確認を出す
            if app.isActive, let id = app.bundleIdentifier { self.requestUnlock(id) }
        }
        observe(ws, NSWorkspace.didTerminateApplicationNotification) { [weak self] n in
            guard let self, let id = Self.app(n)?.bundleIdentifier else { return }
            self.expire(id)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observe(ws, name) { [weak self] _ in self?.lockAll() }
        }
        let dist = DistributedNotificationCenter.default()
        for name in Self.lockSignals {
            observe(dist, Notification.Name(name)) { [weak self] _ in self?.lockAll() }
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        slowTimer = t
        lockAll()
    }

    #if TESTING
    static let lockSignals = [Bundle.main.bundleIdentifier! + ".screenIsLocked"]
    #else
    static let lockSignals = ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"]
    #endif

    // MARK: 状態

    func isUnlocked(_ id: String) -> Bool { unlocked[id] != nil }

    private func isLocked(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier, store.apps[id] != nil else { return false }
        if unlocked[id]?.pids.contains(app.processIdentifier) == false { unlocked[id] = nil }
        return unlocked[id] == nil
    }

    /// 認証したプロセスがなくなったか、認証していないプロセスが増えたら、ロックに戻す
    private func expire(_ id: String) {
        guard let u = unlocked[id] else { return }
        let now = Set(Self.running(id).map(\.processIdentifier))
        if now.isEmpty || !now.isSubset(of: u.pids) { unlocked[id] = nil }
    }

    func add(_ id: String, name: String) {
        store.apps[id] = name
        unlocked[id] = nil
        enforce()
    }

    func remove(_ id: String) {
        store.apps[id] = nil
        unlocked[id] = nil
        covers.remove(id)
    }

    func lockAll() {
        unlocked.removeAll()
        generation += 1
        pending = nil
        if authing != nil { auth.cancel() }
        enforce()
    }

    // MARK: ロックと解除

    private func appeared(_ n: Notification) {
        guard let app = Self.app(n), let id = app.bundleIdentifier else { return }
        guard store.apps[id] != nil else {
            if app.activationPolicy == .regular, app.isActive { previous = app }
            return
        }
        if !isLocked(app) { unlocked[id]?.last = Date(); return }
        shield(app)
        // 起動しただけで前面に来ていないアプリは、隠すだけで確認画面は出さない
        if n.name == NSWorkspace.didActivateApplicationNotification || app.isActive { requestUnlock(id) }
    }

    /// 出てきたアプリを、まず覆ってから隠す
    private func shield(_ app: NSRunningApplication) {
        guard let id = app.bundleIdentifier else { return }
        covers.raiseGuard(id, name: store.apps[id] ?? id)
        app.hide()
        watchUntil = Date().addingTimeInterval(1.5)
        startFast()
    }

    func requestUnlock(_ id: String) {
        expire(id)
        guard let name = store.apps[id], unlocked[id] == nil else { return }
        if let current = authing {
            if current != id { pending = id }
            return
        }
        confirm(reason: "「\(name)」のロックを解除", id: id) { [weak self] ok in
            guard let self else { return }
            guard ok, self.store.apps[id] != nil else {
                // 隠したアプリが最前面扱いのまま残ると、次のクリックに気づけない
                if self.pending == nil { self.stepBack() }
                return
            }
            self.unlocked[id] = Unlock(last: Date(), pids: Set(Self.running(id).map(\.processIdentifier)))
            self.covers.remove(id)
            self.show(id)
        }
    }

    /// 設定変更や終了の前の本人確認にも使う。
    func confirm(reason: String, id: String = "", completion: @escaping (Bool) -> Void) {
        guard authing == nil else { return completion(false) }
        authing = id
        let g = generation
        startFast()
        NSApp.activate()
        auth.authenticate(reason: reason) { [weak self] ok in
            guard let self else { return }
            self.authing = nil
            if self.watchUntil < Date() { self.stopFast() }
            // 確認中に画面ロックなどが入ったら、その結果は使わない
            completion(ok && g == self.generation)
            self.enforce()
            if let next = self.pending {
                self.pending = nil
                self.requestUnlock(next)
            }
        }
    }

    private func stepBack() {
        let back = previous.flatMap { $0.isTerminated || $0.isHidden ? nil : $0 }
            ?? Self.running("com.apple.finder").first
        guard let back else { return }
        NSApp.yieldActivation(to: back)
        back.activate(from: .current, options: [])
    }

    private func show(_ id: String) {
        guard let app = Self.running(id).first else { return }
        app.unhide()
        if let url = app.bundleURL {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: c)
        } else {
            app.activate()
        }
    }

    // MARK: 見張り

    private func startFast() {
        fastTimer?.invalidate()
        // 出てきた直後だけ細かく見張り、あとは確認が終わるまで緩める
        let quick = watchUntil > Date()
        let t = Timer(timeInterval: quick ? 0.01 : 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.enforce()
            guard quick, self.watchUntil < Date() else { return }
            if self.authing != nil { self.startFast() } else { self.stopFast() }
        }
        RunLoop.main.add(t, forMode: .common)
        fastTimer = t
    }

    private func stopFast() {
        fastTimer?.invalidate()
        fastTimer = nil
    }

    private func enforce() {
        for id in Array(unlocked.keys) { expire(id) }
        for id in store.apps.keys where unlocked[id] == nil {
            let apps = Self.running(id)
            for app in apps where !app.isHidden { app.hide() }
            // フルスクリーンでは isHidden が true でも画面に残るので、見えているウインドウは必ず覆う
            covers.update(id, name: store.apps[id] ?? id, pids: apps.map(\.processIdentifier))
        }
    }

    private func tick() {
        let now = Date()
        let limit = store.relockSeconds
        let idle = Self.idleSeconds()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for (id, u) in unlocked {
            if id == front, idle < 2 { unlocked[id]?.last = now; continue }
            if limit > 0, now.timeIntervalSince(u.last) >= limit { unlocked[id] = nil }
        }
        for (id, name) in store.apps {
            if unlocked[id] != nil { covers.remember(id, pids: Self.running(id).map(\.processIdentifier)) }
            covers.prepare(id, name: name)
        }
        enforce()
    }

    private static func idleSeconds() -> Double {
        #if TESTING
        if let v = UserDefaults.standard.object(forKey: "testIdle") as? Double { return v }
        #endif
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func observe(_ c: NotificationCenter, _ name: Notification.Name, _ f: @escaping (Notification) -> Void) {
        tokens.append((c, c.addObserver(forName: name, object: nil, queue: .main, using: f)))
    }

    private static func app(_ n: Notification) -> NSRunningApplication? {
        n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    static func running(_ id: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    }
}
