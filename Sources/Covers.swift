import AppKit

/// 隠せなかったウインドウの上に置く目隠し。クリックすると解除の確認を出す。
final class Covers {
    var onClick: ((String) -> Void)?
    private var panels: [String: [CGWindowID: NSPanel]] = [:]
    /// 最後に見えていたウインドウの位置。隠れているアプリが出てくる前に覆うために使う
    private var frames: [String: [(CGWindowID, NSRect)]] = [:]
    private var guards: [String: (panels: [NSPanel], until: Date)] = [:]

    func remember(_ id: String, pids: [pid_t]) {
        let w = Self.windows(of: Set(pids))
        if !w.isEmpty { frames[id] = w }
    }

    /// 次に出てくるのに備えて、目隠しを透明なまま画面に出しておく。不透明にするだけなら、新しく出すより早い
    func prepare(_ id: String, name: String) {
        let need = frames[id] ?? []
        var g = guards[id] ?? ([], .distantPast)
        while g.panels.count < need.count { g.panels.append(makePanel(id: id, name: name)) }
        for (p, w) in zip(g.panels, need) where p.frame != w.1 { p.setFrame(w.1, display: true) }
        for p in g.panels.prefix(need.count) where !p.isVisible { Self.setShown(p, false); p.orderFrontRegardless() }
        guards[id] = g
    }

    private static func setShown(_ p: NSPanel, _ on: Bool) {
        p.alphaValue = on ? 1 : 0
        p.ignoresMouseEvents = !on
    }

    /// 前回の位置を先に覆う。アプリが隠れ終わるまで少しの間だけ出しておく
    func raiseGuard(_ id: String, name: String) {
        prepare(id, name: name)
        guard var g = guards[id] else { return }
        g.until = Date().addingTimeInterval(0.4)
        guards[id] = g
        g.panels.prefix(frames[id]?.count ?? 0).forEach { Self.setShown($0, true) }
        CATransaction.flush()
    }

    private func lowerGuard(_ id: String, force: Bool = false) {
        guard let g = guards[id], force || g.until < Date() else { return }
        for p in g.panels where p.alphaValue > 0 { Self.setShown(p, false) }
    }

    func update(_ id: String, name: String, pids: [pid_t]) {
        guard !pids.isEmpty else { return remove(id) }
        remember(id, pids: pids)
        lowerGuard(id)
        var current = panels[id] ?? [:]
        var seen = Set<CGWindowID>()
        for (number, frame) in Self.windows(of: Set(pids)) {
            seen.insert(number)
            let p = current[number] ?? makePanel(id: id, name: name)
            p.setFrame(frame, display: true)
            p.orderFrontRegardless()
            current[number] = p
        }
        for (number, p) in current where !seen.contains(number) {
            p.orderOut(nil)
            current[number] = nil
        }
        panels[id] = current
    }

    func remove(_ id: String) {
        lowerGuard(id, force: true)
        guards[id]?.panels.forEach { $0.orderOut(nil) }
        panels.removeValue(forKey: id)?.values.forEach { $0.orderOut(nil) }
    }

    private func makePanel(id: String, name: String) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.backgroundColor = .windowBackgroundColor
        let b = NSButton(title: "🔒 \(name)はロック中です。クリックして解除", target: nil, action: nil)
        b.isBordered = false
        b.font = .systemFont(ofSize: 16)
        b.autoresizingMask = [.width, .height]
        let action = ClickTarget { [weak self] in self?.onClick?(id) }
        b.target = action
        b.action = #selector(ClickTarget.fire)
        objc_setAssociatedObject(b, &ClickTarget.key, action, .OBJC_ASSOCIATION_RETAIN)
        p.contentView = b
        return p
    }

    /// 画面に出ている通常ウインドウの位置（Cocoa座標）。画面収録の許可は要らない。
    static func windows(of pids: Set<pid_t>) -> [(CGWindowID, NSRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let number = w[kCGWindowNumber as String] as? CGWindowID,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 40, r.height > 40 else { return nil }
            return (number, NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }
}

final class ClickTarget: NSObject {
    static var key: UInt8 = 0
    private let f: () -> Void
    init(_ f: @escaping () -> Void) { self.f = f }
    @objc func fire() { f() }
}
