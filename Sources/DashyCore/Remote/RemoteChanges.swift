import Foundation
import Observation

/// "Something this JSON was built from has changed since": set by Observation, taken by the publisher.
/// Starts set, so the first build always happens. Thread-safe because Observation may call `set` from
/// whichever thread mutates the model (in practice the main actor).
final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = true
    private let onSet: @Sendable () -> Void

    init(onSet: @escaping @Sendable () -> Void = {}) { self.onSet = onSet }

    func set() {
        lock.withLock { dirty = true }
        onSet()
    }

    /// True once per change: clears the flag.
    func take() -> Bool { lock.withLock { defer { dirty = false }; return dirty } }

    var isSet: Bool { lock.withLock { dirty } }

    /// Run `build` and set this flag the first time anything it read changes. Observation registrations are
    /// one-shot, so call this only after `take()` returned true (the previous registration has fired) or for
    /// the first build; otherwise build without tracking, or registrations pile up.
    @MainActor
    func track<T>(_ build: () -> T) -> T {
        withObservationTracking(build, onChange: { [self] in self.set() })
    }
}
