import Foundation

public struct TimeoutError: Error, CustomStringConvertible {
    public var description: String { "timed out" }
}

/// Run `body`, cancelling it after `seconds`. `body` must react to cancellation
/// (SessionLister does, by killing its adapter process).
public func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimeoutError() }
        return first
    }
}
