import ApplicationServices
import Contacts
import CoreGraphics
import EventKit
import Foundation
import Photos
import UserNotifications
#if canImport(AppKit)
import AppKit
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads the real state for `HealthSnapshot`. Nothing here shows a macOS dialog; the `request…` functions are the
/// only ones that can, and they run when the user presses Allow.
public enum SystemHealth {
    public static let automationApps: [(name: String, bundleID: String)] = [
        ("System Events", "com.apple.systemevents"), ("Finder", "com.apple.finder"), ("Mail", "com.apple.mail"),
        ("Calendar", "com.apple.iCal"), ("Safari", "com.apple.Safari"), ("Terminal", "com.apple.Terminal"),
    ]

    /// Everything, in a few hundred milliseconds (the adapter's `--version` and `claude auth status` are the slow parts).
    public static func gather(roots: [String], adapterOverride: String?, claudeOverride: String?,
                              remoteOn: Bool, folders: [String: PermissionState],
                              providers: [(provider: Provider, needed: Bool)] = [], claudeNeeded: Bool = true) async -> HealthSnapshot {
        var s = HealthSnapshot()
        s.claudeNeeded = claudeNeeded
        s.nodePath = ShellEnvironment.shared.which("node")
        s.adapterPath = ToolDiscovery.adapter(override: adapterOverride)
        s.claudePath = ToolDiscovery.claude(override: claudeOverride)
        s.hasJJ = ShellEnvironment.shared.which("jj") != nil
        s.hasGit = ShellEnvironment.shared.which("git") != nil
        s.roots = roots.map { ($0, rootAccess($0)) }
        s.folders = folders
        s.remoteOn = remoteOn

        s.permissions[.calendar] = eventKit(.event)
        s.permissions[.reminders] = eventKit(.reminder)
        s.permissions[.contacts] = contacts()
        s.permissions[.photos] = photos()
        s.permissions[.accessibility] = AXIsProcessTrusted() ? .allowed : .notAsked
        s.permissions[.screenRecording] = CGPreflightScreenCaptureAccess() ? .allowed : .notAsked
        s.permissions[.fullDiskAccess] = fullDiskAccess()
        s.permissions[.appleIntelligence] = appleIntelligence()
        s.permissions[.notifications] = await notifications()
        s.automation = automationApps.map { app in
            let running = isRunning(app.bundleID)
            return AutomationTarget(name: app.name, bundleID: app.bundleID,
                                    state: running ? automation(app.bundleID, ask: false) : .unknown, running: running)
        }

        let adapter = s.adapterPath, claude = s.claudePath
        async let version = adapterVersion(adapter)
        async let signedIn = claudeSignedIn(claude)
        async let others = providerHealth(providers)
        let (v, signed) = await (version, signedIn)
        s.adapterVersion = v
        s.claudeSignedIn = signed
        s.providers = await others
        return s
    }

    /// The providers besides Claude: where each is, its version and whether it has credentials.
    static func providerHealth(_ list: [(provider: Provider, needed: Bool)]) async -> [ProviderHealth] {
        var out: [ProviderHealth] = []
        for (p, needed) in list where p.kind != .claude {
            var h = ProviderHealth(id: p.id, name: p.name, kind: p.kind, needed: needed)
            switch p.kind {
            case .opencode:
                h.path = ToolDiscovery.opencode(override: p.command)
                if let path = h.path {
                    h.version = await adapterVersion(path)
                    h.signedIn = await opencodeSignedIn(path)
                }
            default:
                h.path = p.command.flatMap { ToolDiscovery.tool($0, override: $0) }
            }
            out.append(h)
        }
        return out
    }

    /// `opencode auth list` says "N credentials" (ANSI-coloured). nil when it can't be read, or says none: free
    /// models need no sign-in, so "none" isn't reported as a failure.
    static func opencodeSignedIn(_ path: String) async -> Bool? {
        guard let out = try? await Shell.run(path, ["auth", "list"], cwd: NSHomeDirectory(), allowFailure: true, timeout: 10) else { return nil }
        return parseOpencodeCredentials(out)
    }

    public static func parseOpencodeCredentials(_ output: String) -> Bool? {
        let plain = output.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        if let r = plain.range(of: "[0-9]+ credentials?", options: .regularExpression),
           let n = Int(plain[r].split(separator: " ")[0]), n > 0 { return true }
        return nil
    }

    // MARK: Roots

    /// Can Dashy list the folder, and write to it? Listing is what macOS guards for Desktop, Documents and Downloads.
    /// The writable test is the POSIX one; a folder macOS refuses to list already failed the read.
    public static func rootAccess(_ path: String) -> RootAccess {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return .missing }
        guard (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil else { return .cannotRead }
        return FileManager.default.isWritableFile(atPath: path) ? .ok : .cannotWrite
    }

    /// Lists Desktop, Documents and Downloads. The first time, macOS asks for each, so this runs on a click.
    public static func checkFolders() -> [String: PermissionState] {
        var out: [String: PermissionState] = [:]
        for name in Health.protectedFolders {
            let path = NSHomeDirectory() + "/" + name
            out[name] = (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil ? .allowed : .denied
        }
        return out
    }

    // MARK: Tools

    static func adapterVersion(_ path: String?) async -> String? {
        guard let path else { return nil }
        guard let out = try? await Shell.run(path, ["--version"], cwd: NSHomeDirectory(), allowFailure: true, timeout: 8) else { return nil }
        let line = out.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty || line.count > 24 ? nil : line
    }

    /// `claude auth status` prints JSON with `loggedIn`. nil when the CLI is too old to have it or it times out.
    static func claudeSignedIn(_ path: String?) async -> Bool? {
        guard let path else { return nil }
        guard let out = try? await Shell.run(path, ["auth", "status"], cwd: NSHomeDirectory(), allowFailure: true, timeout: 15)
        else { return nil }
        return parseSignedIn(out)
    }

    public static func parseSignedIn(_ output: String) -> Bool? {
        guard let data = output.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = obj["loggedIn"] as? Bool else { return nil }
        return v
    }

    // MARK: Permissions (status only)

    static func eventKit(_ kind: EKEntityType) -> PermissionState {
        switch EKEventStore.authorizationStatus(for: kind) {
        case .notDetermined: .notAsked
        case .fullAccess: .allowed
        case .denied, .restricted, .writeOnly: .denied
        @unknown default: .unknown
        }
    }

    static func contacts() -> PermissionState {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: .notAsked
        case .authorized: .allowed
        case .denied, .restricted: .denied
        default: .unknown
        }
    }

    static func photos() -> PermissionState {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: .notAsked
        case .authorized: .allowed
        case .denied, .restricted, .limited: .denied
        @unknown default: .unknown
        }
    }

    /// There is no query for it; reading a file TCC guards is the test, and it needs no dialog.
    static func fullDiskAccess() -> PermissionState {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return .allowed }
        return errno == EPERM || errno == EACCES ? .denied : .unknown
    }

    static func appleIntelligence() -> PermissionState {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .allowed
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .unavailable(reason: "This Mac doesn't support it.")
                case .appleIntelligenceNotEnabled: return .unavailable(reason: "Turn it on in System Settings.")
                case .modelNotReady: return .unavailable(reason: "The model is still downloading.")
                @unknown default: return .unavailable(reason: "Not available right now.")
                }
            }
        }
        #endif
        return .unavailable(reason: "Needs macOS 26 or later.")
    }

    static func notifications() async -> PermissionState {
        // Without an app bundle (tests, the CLI) the notification center aborts the process.
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return .unknown }
        return await withCheckedContinuation { cont in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                switch settings.authorizationStatus {
                case .notDetermined: cont.resume(returning: .notAsked)
                case .authorized, .provisional, .ephemeral: cont.resume(returning: .allowed)
                case .denied: cont.resume(returning: .denied)
                @unknown default: cont.resume(returning: .unknown)
                }
            }
        }
    }

    static func isRunning(_ bundleID: String) -> Bool {
        #if canImport(AppKit)
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        #else
        false
        #endif
    }

    /// Automation is per target app and only readable while the app runs. `ask` shows macOS's dialog.
    public static func automation(_ bundleID: String, ask: Bool) -> PermissionState {
        var addr = AEAddressDesc()
        let id = Array(bundleID.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), id, id.count, &addr) == noErr else { return .unknown }
        defer { AEDisposeDesc(&addr) }
        let status = AEDeterminePermissionToAutomateTarget(&addr, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch Int(status) {
        case 0: return .allowed
        case -1744: return .notAsked      // errAEEventWouldRequireUserConsent
        case -1743: return .denied        // errAEEventNotPermitted
        default: return .unknown          // -600: the app isn't running
        }
    }

    // MARK: Requests (these show the macOS dialog)

    public static func request(_ p: HealthPermission) async {
        switch p {
        case .notifications:
            guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        case .calendar: _ = try? await EKEventStore().requestFullAccessToEvents()
        case .reminders: _ = try? await EKEventStore().requestFullAccessToReminders()
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .accessibility:
            // kAXTrustedCheckOptionPrompt, spelled out: the C global isn't concurrency safe to reference.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .fullDiskAccess, .automation, .folders, .appleIntelligence, .localNetwork: break
        }
    }
}
