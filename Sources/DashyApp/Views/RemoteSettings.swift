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

    var body: some View {
        Form {
            Section("Phone") {
                Toggle("Let paired phones connect", isOn: Binding(get: { enabled }, set: { setEnabled($0) }))
                    .toggleStyle(DashyCheckboxStyle())
                HStack {
                    Text("Port")
                    TextField("", value: Binding(get: { port }, set: { setPort($0) }), format: .number.grouping(.never))
                        .frame(width: 70)
                    Spacer()
                }
                status
                Toggle("Also reach it from anywhere (iroh)", isOn: Binding(get: { irohOn }, set: { setIroh($0) }))
                    .toggleStyle(DashyCheckboxStyle())
                irohStatus
                Text("On the local network or Tailscale the phone connects directly, unencrypted. Over iroh it is end-to-end encrypted, hole punched or relayed by the public n0 servers, and the phone still needs its pairing token. Every approve, send and start from a phone is written to remote-audit.log.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("iroh only: listen on this Mac alone (127.0.0.1)", isOn: Binding(get: { irohOnly }, set: { setIrohOnly($0) }))
                    .toggleStyle(DashyCheckboxStyle())
                Text(irohOnly && !irohOn
                     ? "iroh is off, so no phone can reach Dashy at all. Turn iroh on, or turn this off."
                     : "Only the iroh sidecar can connect, so nothing travels unencrypted. Tailscale and LAN access stop working while this is on, and pairing offers iroh alone.")
                    .font(.caption).foregroundStyle(irohOnly && !irohOn ? Palette.error : .secondary)
            }
            if remote.isRunning {
                Section("Pair a phone") {
                    let url = remote.urls().first
                    if let c = remote.pairCode, let link = remote.irohLink() ?? url.map({ "\($0)/#pair=\(c.code)" }) {
                        HStack(alignment: .top, spacing: 18) {
                            QRView(text: link).frame(width: 168, height: 168)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(url == nil ? "Scan with the Dashy app: it connects over iroh. Or type the code."
                                     : remote.irohLink() != nil ? "Scan with the Dashy app: it connects on this network or over iroh. Or type the code." : "Scan with the phone camera, or open this address and type the code.")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let url { Text(url).font(Typo.mono(size: 12)).textSelection(.enabled) }
                                if let id = remote.irohId, remote.irohOnline {
                                    Text("iroh \(id)").font(Typo.mono(size: 10)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                                }
                                Text(c.code).font(Typo.mono(size: 26, weight: .semibold)).textSelection(.enabled)
                                Text("Expires \(c.expires.formatted(date: .omitted, time: .shortened)) and works once.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button("Cancel") { remote.clearPairCode() }.buttonStyle(.dashy)
                            }
                        }
                    } else if remote.pairCode != nil {
                        // iroh only, and iroh isn't online yet: there is no address to put in a QR.
                        HStack {
                            Text("Waiting for iroh to come online. With iroh only on there is no local address to pair with.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancel") { remote.clearPairCode() }.buttonStyle(.dashy)
                        }
                    } else {
                        Button("Pair a phone") { remote.newPairCode() }.buttonStyle(.dashyProminent)
                    }
                    ForEach(remote.urls(), id: \.self) { Text($0).font(Typo.mono(size: 11)).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
            Section("Paired phones") {
                let _ = remote.shellVersion  // redraw when a switch changes
                let list = remote.devices.all
                if list.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary)
                }
                ForEach(list) { d in
                    HStack {
                        Circle().fill(remote.connected.contains(d.name) ? Palette.work : Palette.idle).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name)
                            Text(detail(d)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Shell commands", isOn: Binding(get: { d.shellEnabled == true }, set: { remote.setShell(d.id, enabled: $0) }))
                            .toggleStyle(DashyCheckboxStyle())
                        Button("Revoke") { remote.revoke(d.id) }.buttonStyle(.dashy)
                    }
                }
                if !list.isEmpty {
                    Text("Shell commands lets that phone run `!command` from its composer: arbitrary code on this Mac, in the agent's folder, as you. Off unless you turn it on here; a phone can't turn it on itself. Each run is written to remote-audit.log with the command.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var status: some View {
        if let e = remote.error {
            Text(e).font(.caption).foregroundStyle(Palette.error)
        } else if remote.isRunning {
            Text(remote.connected.isEmpty ? "On, listening on \(remote.loopbackOnly ? "127.0.0.1:" : "port ")\(remote.port)." : "On, \(remote.connected.joined(separator: ", ")) connected.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Off.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var irohOn: Bool { model.store.settings.irohEnabled }

    @ViewBuilder private var irohStatus: some View {
        if !irohOn || !remote.isRunning {
            EmptyView()
        } else if let e = remote.irohError {
            Text("iroh: \(e)").font(.caption).foregroundStyle(Palette.error)
        } else if remote.irohOnline {
            Text("iroh is online.").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("iroh is connecting to the relay…").font(.caption).foregroundStyle(.secondary)
        }
    }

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
