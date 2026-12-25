// A short stretch of background time from iOS, for saves that must finish
// after recording has stopped keeping the app awake.

import UIKit

/// Background time for work that must finish after the audio session ends
/// (a Lock Screen Stop or an interruption leaves the app in the background).
@MainActor public final class BackgroundGrace {
    private var token = UIBackgroundTaskIdentifier.invalid
    public init(_ name: String, onExpiration: @escaping @MainActor () -> Void = {}) {
        token = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                onExpiration()
            }
        }
    }
    public func end() {
        guard token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
        token = .invalid
    }
}
