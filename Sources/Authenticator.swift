import Foundation
import LocalAuthentication

protocol Authenticator: AnyObject {
    func authenticate(reason: String, completion: @escaping (Bool) -> Void)
    func cancel()
}

/// Touch ID / Apple Watch を先に試し、使えないときはMacのログインパスワードで確認する。
final class SystemAuthenticator: Authenticator {
    private var context: LAContext?

    func authenticate(reason: String, completion: @escaping (Bool) -> Void) {
        let quick = LAContext()
        quick.localizedFallbackTitle = "パスワードを入力"
        guard quick.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, error: nil) else {
            return password(reason: reason, completion: completion)
        }
        context = quick
        quick.evaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, localizedReason: reason) { ok, error in
            DispatchQueue.main.async {
                guard self.context === quick else { return completion(false) }
                if ok { return self.finish(true, completion) }
                switch (error as? LAError)?.code {
                case .userCancel, .appCancel, .systemCancel, .invalidContext:
                    self.finish(false, completion)
                default:
                    self.password(reason: reason, completion: completion)
                }
            }
        }
    }

    private func password(reason: String, completion: @escaping (Bool) -> Void) {
        let c = LAContext()
        context = c
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                // cancel() のあとに届いた結果は、成功でも採用しない
                guard self.context === c else { return completion(false) }
                self.finish(ok, completion)
            }
        }
    }

    private func finish(_ ok: Bool, _ completion: (Bool) -> Void) {
        context = nil
        completion(ok)
    }

    func cancel() {
        let c = context
        context = nil
        c?.invalidate()
    }
}
