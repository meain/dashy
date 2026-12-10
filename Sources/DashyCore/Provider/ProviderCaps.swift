import Foundation

/// What a provider's `initialize` said it can do. Features that need one it lacks are hidden, not shown broken.
public struct ProviderCaps: Sendable, Equatable {
    public var load: Bool
    public var resume: Bool
    public var list: Bool
    public var fork: Bool
    public var close: Bool
    public var image: Bool

    public static let all = ProviderCaps(load: true, resume: true, list: true, fork: true, close: true, image: true)

    public init(load: Bool, resume: Bool, list: Bool, fork: Bool, close: Bool, image: Bool) {
        self.load = load; self.resume = resume; self.list = list; self.fork = fork; self.close = close; self.image = image
    }

    public init(_ r: InitializeResponse) {
        self.init(load: r.supportsLoad, resume: r.supportsResume, list: r.supportsList, fork: r.supportsFork,
                  close: r.supportsClose, image: r.supportsImages)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [ProviderID: ProviderCaps] = [:]

    /// Remember what a provider reported, so cards that haven't started yet (no runtime) can still hide what it lacks.
    public static func remember(_ caps: ProviderCaps, for id: ProviderID) { lock.withLock { seen[id] = caps } }

    /// The last caps seen for a provider; everything is assumed on until its first `initialize`.
    public static func known(for id: ProviderID) -> ProviderCaps { lock.withLock { seen[id] } ?? .all }
}
