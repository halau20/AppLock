import Foundation

/// テスト専用。ファイルに書かれた ok / cancel を認証結果として扱う。本番のビルドには入らない。
final class FileAuthenticator: Authenticator {
    private let dir = ProcessInfo.processInfo.environment["APPLOCK_TEST_DIR"]!
    private var timer: Timer?
    private var done: ((Bool) -> Void)?

    func authenticate(reason: String, completion: @escaping (Bool) -> Void) {
        log("prompt \(reason)")
        done = completion
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let s = try? String(contentsOfFile: self.dir + "/answer", encoding: .utf8) else { return }
            try? FileManager.default.removeItem(atPath: self.dir + "/answer")
            self.end(s.hasPrefix("ok"))
        }
    }

    func cancel() { log("cancelled"); end(false) }

    private func end(_ ok: Bool) {
        timer?.invalidate()
        let d = done
        done = nil
        log("result \(ok)")
        d?(ok)
    }

    private func log(_ s: String) {
        let path = dir + "/log"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let h = FileHandle(forWritingAtPath: path)!
        h.seekToEndOfFile()
        h.write((s + "\n").data(using: .utf8)!)
        h.closeFile()
    }
}
