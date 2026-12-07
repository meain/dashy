import CoreImage.CIFilterBuiltins
import DashyCore
import SwiftUI

/// Settings → Remote: turn the phone server on, pair a phone with a QR code, see and revoke paired phones.
struct RemotePage: View {
    @Environment(AppModel.self) private var model
    /// A host to show instead of the app's (snapshot scenes).
    var host: RemoteHost?

    private var remote: RemoteHost { host ?? AppDelegate.shared.remote }
    private var enabled: Bool { model.store.settings.remoteEnabled ?? false }
    private var port: Int { model.store.settings.remotePort ?? RemoteHost.defaultPort }

    @Binding var target: String?

    init(host: RemoteHost? = nil, target: Binding<String?> = .constant(nil)) {
        self.host = host
        self._target = target
    }

    var body: some View {
        SettingsScroll(page: .remote, target: $target) {
            SettingsGroup("Phone") {
                SettingToggle("remoteOn", isOn: Binding(get: { enabled }, set: { setEnabled($0) }), default: false, detail: statusText)
                SettingRow("remotePort", changed: port != RemoteHost.defaultPort, onReset: { setPort(RemoteHost.defaultPort) }) {
                    TextField("", value: Binding(get: { port }, set: { setPort($0) }), format: .number.grouping(.never))
                        .labelsHidden().frame(width: 70)
                }
                SettingToggle("iroh", isOn: Binding(get: { irohOn }, set: { setIroh($0) }), default: true, detail: irohStatusText)
                SettingToggle("irohOnly", isOn: Binding(get: { irohOnly }, set: { setIrohOnly($0) }), default: false,
                              detail: irohOnly && !irohOn ? "iroh is off, so no phone can reach Dashy at all. Turn iroh on, or turn this off." : nil)
            }
            if remote.isRunning {
                SettingsGroup("Pair a phone") { pairRow }
            }
            SettingsGroup("Paired phones") { pairedRows }
        }
    }

    private var statusText: String? {
        if let e = remote.error { return e }
        if remote.isRunning {
            return remote.connected.isEmpty ? "On, listening on \(remote.loopbackOnly ? "127.0.0.1:" : "port ")\(remote.port)."
                : "On, \(remote.connected.joined(separator: ", ")) connected."
        }
        return nil
    }

    private var irohStatusText: String? {
        guard irohOn, remote.isRunning else { return nil }
        if let e = remote.irohError { return "iroh: \(e)" }
        return remote.irohOnline ? "iroh is online." : "iroh is connecting to the relay…"
    }

    @ViewBuilder private var pairRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            let url = remote.urls().first
            if let c = remote.pairCode, let link = remote.irohLink() ?? url.map({ "\($0)/#pair=\(c.code)" }) {
                HStack(alignment: .top, spacing: 18) {
                    QRView(text: link).frame(width: 168, height: 168)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(url == nil ? "Scan with the Dashy app: it connects over iroh. Or type the code."
                             : remote.irohLink() != nil ? "Scan with the Dashy app: it connects on this network or over iroh. Or type the code." : "Scan with the phone camera, or open this address and type the code.")
                            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        if let url { Text(url).font(Typo.mono(size: 12)).textSelection(.enabled) }
                        if let id = remote.irohId, remote.irohOnline {
                            Text("iroh \(id)").font(Typo.mono(size: 10)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                        }
                        Text(c.code).font(Typo.mono(size: 26, weight: .semibold)).textSelection(.enabled)
                        Text("Expires \(c.expires.formatted(date: .omitted, time: .shortened)) and works once.")
                            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        Button("Cancel") { remote.clearPairCode() }.buttonStyle(.dashy)
                    }
                }
            } else if remote.pairCode != nil {
                // iroh only, and iroh isn't online yet: there is no address to put in a QR.
                HStack {
                    Text("Waiting for iroh to come online. With iroh only on there is no local address to pair with.")
                        .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { remote.clearPairCode() }.buttonStyle(.dashy)
                }
            } else {
                Button("Pair a phone") { remote.newPairCode() }.buttonStyle(.dashyProminent)
            }
            ForEach(remote.urls(), id: \.self) { Text($0).font(Typo.mono(size: 11)).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(.vertical, 12).padding(.horizontal, 12)
    }

    @ViewBuilder private var pairedRows: some View {
        let _ = remote.shellVersion  // redraw when a switch changes
        let list = remote.devices.all
        SettingRow("shell", detail: list.isEmpty ? "No phones paired yet." : nil) { EmptyView() }
        ForEach(list) { d in
            HStack(spacing: 10) {
                Circle().fill(remote.connected.contains(d.name) ? Palette.work : Palette.idle).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name).font(Typo.ui(size: 13, weight: .medium))
                    Text(detail(d)).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("Shell commands").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                Toggle("", isOn: Binding(get: { d.shellEnabled == true }, set: { remote.setShell(d.id, enabled: $0) }))
                    .labelsHidden().toggleStyle(DashySwitchStyle())
                Button("Revoke") { remote.revoke(d.id) }.buttonStyle(.dashy)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            if d.shellEnabled == true {
                Text("This phone can run commands on your Mac, as you. Each run is written to remote-audit.log.")
                    .font(Typo.ui(size: 11)).foregroundStyle(Palette.need)
                    .padding(.horizontal, 12).padding(.bottom, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var irohOn: Bool { model.store.settings.irohEnabled }

    private func setIroh(_ on: Bool) {
        model.store.settings.remoteIroh = on
        if enabled { remote.start(port: port, iroh: on) }
    }

    private var irohOnly: Bool { model.store.settings.remoteLoopbackOnly }

    /// Rebinds the listener at once (a restart, which drops connected phones; they reconnect).
    private func setIrohOnly(_ on: Bool) {
        model.store.settings.remoteIrohOnly = on ? true : nil
        if enabled { remote.start(port: port, iroh: irohOn, loopbackOnly: on) }
    }

    private func detail(_ d: RemoteDevice) -> String {
        let seen = d.lastSeen.map { "last seen \($0.formatted(.relative(presentation: .named)))" } ?? "never connected"
        return "Paired \(d.pairedAt.formatted(date: .abbreviated, time: .omitted)), \(seen)"
    }

    private func setEnabled(_ on: Bool) {
        model.store.settings.remoteEnabled = on
        if on { remote.start(port: port, iroh: irohOn) } else { remote.stop(); remote.clearPairCode() }
    }

    private func setPort(_ p: Int) {
        let clamped = min(max(p, 1024), 65535)
        model.store.settings.remotePort = clamped
        if enabled { remote.start(port: clamped, iroh: irohOn) }
    }
}

struct QRView: View {
    let text: String
    var body: some View {
        if let img = Self.image(text) {
            Image(nsImage: img).interpolation(.none).resizable().scaledToFit()
                .padding(6).background(Color.white, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    static func image(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
