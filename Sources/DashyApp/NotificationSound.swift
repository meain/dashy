import AppKit

/// Resolves `AppSettings.notificationSound` to something playable.
/// `UNNotificationSound(named:)` only finds sounds in the bundle or ~/Library/Sounds,
/// so anything but the default is played here instead.
@MainActor
enum NotificationSound {
    static let silent = "none"
    /// Starting an NSSound can block for seconds while CoreAudio wakes the output device (Bluetooth, a display),
    /// so it all happens on this queue, never on the main thread. `current` is only touched there.
    private static let queue = DispatchQueue(label: "dashy.sound", qos: .userInitiated)
    nonisolated(unsafe) private static var current: NSSound?

    static let systemNames: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return files.filter { $0.hasSuffix(".aiff") }.map { ($0 as NSString).deletingPathExtension }.sorted()
    }()

    nonisolated static func isPath(_ s: String) -> Bool { s.hasPrefix("/") }

    /// True when the notification itself should carry the system default sound.
    static func usesDefault(_ setting: String?) -> Bool {
        guard let setting else { return true }
        return setting != silent && sound(setting) == nil
    }

    /// Plays the chosen sound; nothing for default (the notification does) or silent.
    static func play(_ setting: String?) {
        guard let setting, setting != silent else { return }
        queue.async {
            guard let s = sound(setting) else { return }
            current?.stop()
            current = s
            s.play()
        }
    }

    nonisolated private static func sound(_ setting: String) -> NSSound? {
        if isPath(setting) {
            return FileManager.default.isReadableFile(atPath: setting)
                ? NSSound(contentsOf: URL(fileURLWithPath: setting), byReference: true) : nil
        }
        return NSSound(named: setting)
    }
}
