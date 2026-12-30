import AppKit
// ロックされる側の小さなテスト用アプリ
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 360, height: 200), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
w.title = "ロックのテスト"
w.collectionBehavior = [.fullScreenPrimary]
w.makeKeyAndOrderFront(nil)
DistributedNotificationCenter.default().addObserver(forName: .init(Bundle.main.bundleIdentifier! + ".fullscreen"), object: nil, queue: .main) { _ in w.toggleFullScreen(nil) }
app.activate()
app.run()
