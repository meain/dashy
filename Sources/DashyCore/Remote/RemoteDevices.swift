import CryptoKit
import Foundation

/// A phone that has paired with this Mac. Only the hash of its token is kept.
public struct RemoteDevice: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var tokenHash: String
    public var pairedAt: Date
    public var lastSeen: Date?
    /// The Mac's own switch for `!` shell commands from this phone (Settings → Remote). Nil is off: a phone can't enable it.
    public var shellEnabled: Bool?
}

/// Paired devices (`remote.json`) and the one-time pairing code shown in Settings → Remote.
public final class RemoteDevices: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var devices: [RemoteDevice] = []
    private var pairing: (code: String, expires: Date, failures: Int)?

    public init(url: URL? = DashyPaths.appSupport.appendingPathComponent("remote.json")) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            devices = (try? dec.decode([RemoteDevice].self, from: data)) ?? []
        }
    }

    public var all: [RemoteDevice] { lock.withLock { devices } }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func random(bytes: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: bytes)
        if SecRandomCopyBytes(kSecRandomDefault, bytes, &b) != errSecSuccess {
            b = (0..<bytes).map { _ in UInt8.random(in: 0...255) }
        }
        return b
    }

    /// A fresh code, valid for `ttl` seconds. Replaces any earlier one.
    public func newPairCode(ttl: TimeInterval = 300) -> String {
        // No look-alike characters, since it may be typed by hand.
        let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        let code = Self.random(bytes: 8).map { String(alphabet[Int($0) % alphabet.count]) }.joined()
        lock.withLock { pairing = (code, Date().addingTimeInterval(ttl), 0) }
        return code
    }

    public var activeCode: (code: String, expires: Date)? {
        lock.withLock {
            guard let p = pairing, p.expires > Date() else { return nil }
            return (p.code, p.expires)
        }
    }

    public func cancelPairing() { lock.withLock { pairing = nil } }

    /// Spends the code and returns a new device token. Five wrong tries burn the code.
    public func pair(code: String, name: String) -> (device: RemoteDevice, token: String)? {
        let result: (RemoteDevice, String)? = lock.withLock {
            guard var p = pairing, p.expires > Date() else { pairing = nil; return nil }
            guard code.uppercased() == p.code else {
                p.failures += 1
                pairing = p.failures >= 5 ? nil : p
                return nil
            }
            pairing = nil
            let token = Self.random(bytes: 32).map { String(format: "%02x", $0) }.joined()
            let clean = String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let device = RemoteDevice(id: UUID().uuidString, name: clean.isEmpty ? "Phone" : String(clean.prefix(60)),
                                      tokenHash: Self.hash(token), pairedAt: Date(), lastSeen: Date())
            devices.append(device)
            return (device, token)
        }
        if result != nil { save() }
        return result
    }

    public func authenticate(token: String) -> RemoteDevice? {
        let h = Self.hash(token)
        let found: RemoteDevice? = lock.withLock {
            guard let i = devices.firstIndex(where: { $0.tokenHash == h }) else { return nil }
            devices[i].lastSeen = Date()
            return devices[i]
        }
        if found != nil { save() }
        return found
    }

    /// A paired device without the pairing dance (snapshot scenes and tests).
    public func addForPreview(name: String) -> RemoteDevice {
        let d = RemoteDevice(id: UUID().uuidString, name: name, tokenHash: "", pairedAt: Date(), lastSeen: Date())
        lock.withLock { devices.append(d) }
        return d
    }

    /// Turns `!` shell commands on or off for one phone. Only the Mac's Settings call this, never a phone command.
    public func setShell(id: String, enabled: Bool) {
        lock.withLock { if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].shellEnabled = enabled ? true : nil } }
        save()
    }

    public func revoke(id: String) {
        lock.withLock { devices.removeAll { $0.id == id } }
        save()
    }

    private func save() {
        guard let url else { return }
        let snapshot = all
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
