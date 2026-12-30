import AppKit
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = Store()
    private var locker: Locker!
    private var item: NSStatusItem!
    private var quitting = false

    /// ロックすると操作できなくなるもの
    private let excluded: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
                                         Bundle.main.bundleIdentifier ?? ""]

    func applicationDidFinishLaunching(_ n: Notification) {
        #if TESTING
        locker = Locker(store: store, auth: FileAuthenticator())
        #else
        locker = Locker(store: store, auth: SystemAuthenticator())
        #endif
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "アプリロック")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        locker.start()
    }

    // Finderなどからもう一度開いたら、メニューを出す
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        item.button?.performClick(nil)
        return false
    }

    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        // ログアウトやシステム終了は止めない
        if quitting || store.apps.isEmpty { return .terminateNow }
        let why = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        if why != nil { return .terminateNow }
        quit()
        return .terminateCancel
    }

    // MARK: メニュー

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let apps = store.apps.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        menu.addItem(header(apps.isEmpty ? "ロックするアプリはまだありません" : "ロックするアプリ"))
        for (id, name) in apps {
            let m = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            m.image = NSImage(systemSymbolName: locker.isUnlocked(id) ? "lock.open" : "lock.fill", accessibilityDescription: nil)
            let sub = NSMenu()
            sub.addItem(make("ロックの対象から外す…", #selector(removeApp(_:)), id))
            m.submenu = sub
            menu.addItem(m)
        }
        menu.addItem(.separator())

        let running = NSMenuItem(title: "起動中のアプリから追加", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for app in NSWorkspace.shared.runningApplications
            .filter({ $0.activationPolicy == .regular })
            .sorted(by: { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }) {
            guard let id = app.bundleIdentifier, store.apps[id] == nil, !excluded.contains(id) else { continue }
            let m = make(app.localizedName ?? id, #selector(addRunning(_:)), id)
            if let icon = app.icon?.copy() as? NSImage { icon.size = NSSize(width: 16, height: 16); m.image = icon }
            sub.addItem(m)
        }
        running.submenu = sub
        menu.addItem(running)
        menu.addItem(make("アプリを選んで追加…", #selector(chooseApps), nil))
        menu.addItem(.separator())

        let time = NSMenuItem(title: "使わないときに自動でロック", action: nil, keyEquivalent: "")
        let times = NSMenu()
        for (label, s) in [("1分後", 60.0), ("5分後", 300), ("15分後", 900), ("30分後", 1800), ("しない", 0)] {
            let m = make(label, #selector(setTime(_:)), s)
            m.state = store.relockSeconds == s ? .on : .off
            times.addItem(m)
        }
        time.submenu = times
        menu.addItem(time)
        menu.addItem(make("今すぐすべてロック", #selector(lockNow), nil))
        menu.addItem(.separator())
        let login = make("ログイン時に開く", #selector(toggleLogin), nil)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(make("アプリロックを終了…", #selector(quit), nil))
    }

    private func header(_ s: String) -> NSMenuItem {
        let m = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        m.isEnabled = false
        return m
    }

    private func make(_ title: String, _ action: Selector, _ value: Any?) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
        m.target = self
        m.representedObject = value
        return m
    }

    // MARK: 操作（ロックを弱める変更には本人確認を求める）

    @objc private func addRunning(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String else { return }
        locker.add(id, name: m.title)
    }

    @objc private func chooseApps() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.applicationBundle]
        p.allowsMultipleSelection = true
        p.prompt = "ロックする"
        p.message = "ロックするアプリを選んでください"
        NSApp.activate()
        guard p.runModal() == .OK else { return }
        var skipped: [String] = []
        for url in p.urls {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            guard let id = Bundle(url: url)?.bundleIdentifier, !excluded.contains(id) else { skipped.append(name); continue }
            locker.add(id, name: name)
        }
        if !skipped.isEmpty { alert("ロックできないアプリです", skipped.joined(separator: "、")) }
    }

    @objc private func removeApp(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String, let name = store.apps[id] else { return }
        locker.confirm(reason: "「\(name)」をロックの対象から外す") { [weak self] ok in
            if ok { self?.locker.remove(id) }
        }
    }

    @objc private func setTime(_ m: NSMenuItem) {
        guard let s = m.representedObject as? Double, s != store.relockSeconds else { return }
        let old = store.relockSeconds
        let weaker = s == 0 || (old != 0 && s > old)
        guard weaker, !store.apps.isEmpty else { store.relockSeconds = s; return }
        locker.confirm(reason: "自動ロックまでの時間を変更") { [weak self] ok in
            if ok { self?.store.relockSeconds = s }
        }
    }

    @objc private func lockNow() { locker.lockAll() }

    @objc private func toggleLogin() {
        let s = SMAppService.mainApp
        let change = { [weak self] in
            do { if s.status == .enabled { try s.unregister() } else { try s.register() } }
            catch { self?.alert("ログイン時に開く設定を変更できませんでした", error.localizedDescription) }
        }
        guard s.status == .enabled, !store.apps.isEmpty else { return change() }
        locker.confirm(reason: "ログイン時に開く設定をオフにする") { ok in if ok { change() } }
    }

    @objc private func quit() {
        let end = { [weak self] in self?.quitting = true; NSApp.terminate(nil) }
        if store.apps.isEmpty { return end() }
        locker.confirm(reason: "アプリロックを終了") { ok in
            if ok { DispatchQueue.main.async(execute: end) }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate()
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
