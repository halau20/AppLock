import AppKit
// テスト用ビルドのロックアプリを起動し、実際のアプリを相手に動作を確かめる
let root = CommandLine.arguments[1], dir = CommandLine.arguments[2]
let part = CommandLine.arguments[3]
let target = "local.halau20.applock.target.\(part)", lock = "local.halau20.applock.test.\(part)"
let ws = NSWorkspace.shared
var failed = 0
func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func wait(_ s: Double, _ f: () -> Bool) -> Bool { let e = Date().addingTimeInterval(s); while Date() < e { if f() { return true }; pump(0.05) }; return f() }
func check(_ n: String, _ ok: Bool) { print(ok ? "OK  " : "NG  ", n); if !ok { failed += 1; print("      ", state()) } }
func t() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: target).first { !$0.isTerminated } }
func hidden() -> Bool { t()?.isHidden == true }
func front() -> String { ws.frontmostApplication?.bundleIdentifier ?? "-" }
func log() -> [String] { ((try? String(contentsOfFile: dir + "/log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
func prompts() -> Int { log().filter { $0.hasPrefix("prompt") }.count }
func state() -> String { "操作から\(String(format: "%.1f", CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)))秒 hidden=\(String(describing: t()?.isHidden)) front=\(front()) log=\(log().suffix(4)) windows=\(onscreen(target)) covers=\(onscreen(lock))" }
func answer(_ s: String) { try! s.write(toFile: dir + "/answer", atomically: true, encoding: .utf8) }
func open(_ p: String, env: [String: String] = [:]) { let c = NSWorkspace.OpenConfiguration(); c.activates = true; c.environment = env; ws.openApplication(at: URL(fileURLWithPath: p), configuration: c) { _, e in if let e { print("open error", e) } } }
func post(_ n: String) { DistributedNotificationCenter.default().postNotificationName(.init(n), object: nil, userInfo: nil, deliverImmediately: true) }
func set(_ k: String, _ v: Any?) { CFPreferencesSetAppValue(k as CFString, v as CFPropertyList?, lock as CFString); CFPreferencesAppSynchronize(lock as CFString) }
func onscreen(_ id: String) -> [CGRect] {
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier))
    let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    return l.filter { pids.contains($0[kCGWindowOwnerPID as String] as! pid_t) }.filter { ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0.99 }.compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! NSDictionary) }.filter { $0.height > 60 }
}
func finish() -> Never {
    t()?.forceTerminate(); NSRunningApplication.runningApplications(withBundleIdentifier: lock).forEach { $0.forceTerminate() }
    pump(1)
    for k in ["apps", "relockSeconds", "testIdle"] { set(k, nil) }
    print(failed == 0 ? "全部成功" : "失敗 \(failed)件"); exit(failed == 0 ? 0 : 1)
}
var activations = 0
ws.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
    if (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == target { activations += 1 }
}
/// 対象を開いて確認を待つ。macOSが前面化を見送ったとき（ほかのアプリを操作中など）だけ開き直す。
/// 前面に来たのに確認が出ないのは不具合なので、開き直さず失敗にする
func openForPrompt(_ n: Int) -> Bool {
    for _ in 0..<4 {
        let a = activations
        open(targetApp)
        if wait(2.5, { prompts() == n }) { return true }
        if activations > a { print("     前面に来たのに確認が出ない:", state()); return false }
        print("     macOSが前面化を見送ったので開き直す hidden=\(hidden())")
        if t() != nil, !hidden() { print("     見送り時に隠れていない:", state()); return false }
    }
    return false
}
let targetApp = root + "/build/test/\(part)/LockTarget.app"
set("apps", [target: "テスト対象"]); set("relockSeconds", 300.0); set("testIdle", 0.0)
open(root + "/build/test/\(part)/AppLockTest.app", env: ["APPLOCK_TEST_DIR": dir]); pump(1.5)
let before = front()

/// 対象のウインドウが、目隠しなしで画面に出ていた時間（ミリ秒）を測る
func exposed(_ seconds: Double, _ start: () -> Void) -> Double {
    let q = DispatchQueue(label: "probe", qos: .userInteractive), g = DispatchGroup()
    let a = Set(NSRunningApplication.runningApplications(withBundleIdentifier: target).map(\.processIdentifier))
    let b = Set(NSRunningApplication.runningApplications(withBundleIdentifier: lock).map(\.processIdentifier))
    var total = 0.0
    q.async(group: g) {
        let end = CACurrentMediaTime() + seconds
        var last = CACurrentMediaTime()
        while last < end {
            var covers: [CGRect] = [], open = false
            for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]] {
                let pid = w[kCGWindowOwnerPID as String] as! pid_t
                guard a.contains(pid) || b.contains(pid), let r = CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! NSDictionary), r.height > 60 else { continue }
                if b.contains(pid) { if (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.99 { covers.append(r.insetBy(dx: -2, dy: -2)) } } else if !covers.contains(where: { $0.contains(r) }) { open = true }
            }
            let now = CACurrentMediaTime()
            if open { total += now - last }
            last = now
            usleep(500)
        }
    }
    start()
    while g.wait(timeout: .now()) == .timedOut { pump(0.02) }
    return total * 1000
}
if part == "relaunch" {
    // 解除した後に終了し、間を変えて開き直す。毎回、確認が出なければならない
    var open0 = 0
    // 旧プロセスの終了を処理する前に新しいプロセスが立ち上がった状態を、2つ目を起動して確実に作る
    for i in 1...3 {
        let n = prompts()
        open(targetApp); _ = wait(3) { prompts() == n + 1 }; answer("ok"); _ = wait(3) { !hidden() }; pump(0.8)
        let old = t(), m = prompts()
        let c = NSWorkspace.OpenConfiguration(); c.activates = true; c.createsNewApplicationInstance = true
        ws.openApplication(at: URL(fileURLWithPath: targetApp), configuration: c) { _, _ in }
        _ = wait(3) { NSRunningApplication.runningApplications(withBundleIdentifier: target).count == 2 }
        old?.forceTerminate(); _ = wait(2) { old?.isTerminated == true }
        let ok = wait(2.5) { prompts() > m && hidden() }
        print("     引き継ぎ\(i): \(ok ? "確認あり" : "確認なしで開いた " + state())")
        if !ok { open0 += 1 }
        if prompts() > m { answer("cancel"); pump(0.4) }
        NSRunningApplication.runningApplications(withBundleIdentifier: target).forEach { $0.forceTerminate() }
        _ = wait(2) { t() == nil }; pump(1.2)
        try? FileManager.default.removeItem(atPath: dir + "/answer")
    }
    for d in [0.0, 0.1, 0.5, 0.5] {
        let n = prompts()
        open(targetApp); _ = wait(3) { prompts() == n + 1 }; answer("ok"); _ = wait(3) { !hidden() }; pump(d == 0.5 ? 0 : 0.5)
        let old = t()?.processIdentifier
        t()?.terminate(); _ = wait(3) { t() == nil }; pump(d)
        let m = prompts()
        open(targetApp)
        let ok = wait(2.5) { prompts() > m && hidden() }
        print("     \(Int(d * 1000))ms後に開き直し: \(ok ? "確認あり" : "確認なしで開いた") 別プロセス=\(t()?.processIdentifier != old) \(ok ? "" : state())")
        if !ok { open0 += 1 }
        try? FileManager.default.removeItem(atPath: dir + "/answer")
        if prompts() > m { answer("cancel"); pump(0.4) }
        t()?.forceTerminate(); _ = wait(2) { t() == nil }; pump(1.2)
        try? FileManager.default.removeItem(atPath: dir + "/answer")
    }
    check("終了して開き直すと毎回確認が出る", open0 == 0)
    finish()
}
if part == "reclick" {
    open(targetApp); _ = wait(4) { prompts() == 1 && hidden() }; answer("ok"); _ = wait(3) { !hidden() && front() == target }; pump(1.5)
    post(lock + ".screenIsLocked"); _ = wait(2) { hidden() }; pump(0.5)
    var ms: [Double] = []
    for i in 0..<10 {
        ms.append(exposed(1.2) { open(targetApp) })
        let shown = wait(2) { prompts() == 2 + i }
        if !shown { print("     \(i + 1)回目: 確認が出ない", prompts(), state()) }
        answer("cancel"); pump(0.7)
        try? FileManager.default.removeItem(atPath: dir + "/answer")
        if front() == target { print("     \(i + 1)回目: キャンセル後も前面のまま") }
    }
    print("     再クリック時に見えていた時間(ms):", ms.map { Int($0.rounded()) })
    check("キャンセル後の再クリックで中身が見えない", prompts() == 11 && ms.allSatisfy { $0 < 8 })
    finish()
}
if part == "launch" {
    // 終了した状態からの起動を繰り返し、毎回確認が出るかを見る
    var events: [String] = [], t0 = Date()
    for (n, l) in [(NSWorkspace.didLaunchApplicationNotification, "起動"), (NSWorkspace.didActivateApplicationNotification, "前面"), (NSWorkspace.didHideApplicationNotification, "隠れた")] {
        ws.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { n in
            let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            events.append("\(Int(Date().timeIntervalSince(t0) * 1000))ms \(l):\(a?.bundleIdentifier?.split(separator: ".").suffix(2).joined(separator: ".") ?? "-") active=\(a?.isActive == true)")
        }
    }
    var missed = 0
    for i in 1...4 {
        let n = prompts(); events = []; t0 = Date()
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        open(targetApp)
        let ok = wait(2.5) { prompts() == n + 1 && hidden() }
        if !ok { missed += 1 }
        print("     \(i)回目 \(ok ? "確認あり" : "確認なし") 操作から\(String(format: "%.1f", idle))秒 hidden=\(hidden()) front=\(front())")
        if !ok || i == 1 { events.forEach { print("        ", $0) } }
        if prompts() > n { answer("cancel"); pump(0.4) }
        t()?.forceTerminate(); _ = wait(2) { t() == nil }; pump(0.3)
        try? FileManager.default.removeItem(atPath: dir + "/answer")
    }
    check("起動するたびに確認が出る", missed == 0)
    // 起動の途中で別のアプリへ移った場合：隠れたままで、次に開けば確認が出ること
    var bad = 0, silent = 0
    for (i, d) in [0.05, 0.2].enumerated() {
        let n = prompts(); events = []; t0 = Date()
        open(targetApp); pump(d)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        _ = wait(1.5) { prompts() == n + 1 }
        let first = prompts() == n + 1, hid = wait(1) { hidden() }
        if first { answer("cancel"); pump(0.5) } else { silent += 1 }
        try? FileManager.default.removeItem(atPath: dir + "/answer")
        let m = prompts()
        open(targetApp)
        let again = wait(2) { prompts() == m + 1 && hidden() }
        if !hid || !again { bad += 1 }
        print("     割り込み\(i + 1) (\(Int(d * 1000))ms後): 起動時の確認=\(first ? "あり" : "なし") 隠れた=\(hid) 次に開くと確認=\(again ? "あり" : "なし")")
        if !first { events.forEach { print("        ", $0) } }
        answer("cancel"); pump(0.4)
        t()?.forceTerminate(); _ = wait(2) { t() == nil }; pump(0.3)
        try? FileManager.default.removeItem(atPath: dir + "/answer")
    }
    print("     起動時に確認が出なかった回数:", silent)
    check("起動中に別のアプリへ移っても隠れ、次に開けば確認が出る", bad == 0)
    finish()
}
check("起動すると隠れて確認が出る", openForPrompt(1) && wait(2) { hidden() })
if part == "timeout" {
    pump(63)
    check("63秒放置しても開かない", hidden() && prompts() == 1 && !log().contains("result true"))
    finish()
}
answer("cancel"); pump(1)
check("キャンセルすると隠れたまま", hidden() && onscreen(target).isEmpty)
check("もう一度開くと再び確認が出る", openForPrompt(2) && wait(2) { hidden() })
answer("ok")
check("認証すると開いて前面に来る", wait(3) { !hidden() && front() == target && !onscreen(target).isEmpty })
ws.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate(); pump(0.8)
open(targetApp); pump(1)
check("認証後の切り替えでは確認しない", prompts() == 2 && !hidden())
post(lock + ".screenIsLocked")
check("画面ロックで再びロック", wait(2) { hidden() })
if !openForPrompt(3) { check("確認が出る（3回目）", false) }
post(lock + ".screenIsLocked"); pump(0.5); answer("ok"); pump(1)
check("確認中に画面ロックが入ったら開かない", hidden())
try? FileManager.default.removeItem(atPath: dir + "/answer")
if !openForPrompt(4) { check("確認が出る（4回目）", false) }; answer("ok"); _ = wait(3) { !hidden() }
t()?.terminate(); _ = wait(3) { t() == nil }; pump(0.5)
check("終了して開き直すと確認が出る", openForPrompt(5) && wait(2) { hidden() })
answer("ok"); _ = wait(3) { !hidden() && front() == target }
set("relockSeconds", 2.0); set("testIdle", 100.0)
check("使わないと自動でロック", wait(6) { hidden() })
set("relockSeconds", 300.0); set("testIdle", 0.0)
if !openForPrompt(6) { check("確認が出る（6回目）", false) }; answer("ok"); _ = wait(3) { !hidden() && front() == target }
post(target + ".fullscreen"); pump(2.5)
let full = onscreen(target)
post(lock + ".screenIsLocked"); pump(2)
let c = onscreen(lock), left = onscreen(target)
print("     フルスクリーン時:", full, "→ 対象", left, "目隠し", c)
check("フルスクリーンでも中身が見えない", !full.isEmpty && left.allSatisfy { r in c.contains { $0.insetBy(dx: -2, dy: -2).contains(r) } })
if !openForPrompt(7) { check("確認が出る（7回目）", false) }; answer("ok"); pump(2)
check("フルスクリーンも認証すると見える", onscreen(lock).isEmpty && !onscreen(target).isEmpty && front() == target)
finish()
