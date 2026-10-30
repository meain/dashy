import CoreImage.CIFilterBuiltins
import DashyCore
import SwiftUI

/// Settings → Remote: turn the phone server on, pair a phone with a QR code, see and revoke paired phones.
struct RemotePage: View {
    @Environment(AppModel.self) private var model

    private var remote: RemoteHost { AppDelegate.shared.remote }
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
                Text("Phones on this network or your Tailscale network only. The connection isn't encrypted, so use Tailscale away from home. Every approve, send and start from a phone is written to remote-audit.log.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if remote.isRunning {
                Section("Pair a phone") {
                    if let c = remote.pairCode, let url = remote.urls().first {
                        HStack(alignment: .top, spacing: 18) {
                            QRView(text: "\(url)/#pair=\(c.code)").frame(width: 168, height: 168)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Scan with the phone camera, or open this address and type the code.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(url).font(Typo.mono(size: 12)).textSelection(.enabled)
                                Text(c.code).font(Typo.mono(size: 26, weight: .semibold)).textSelection(.enabled)
                                Text("Expires \(c.expires.formatted(date: .omitted, time: .shortened)) and works once.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button("Cancel") { remote.clearPairCode() }.buttonStyle(.dashy)
                            }
                        }
                    } else {
                        Button("Pair a phone") { remote.newPairCode() }.buttonStyle(.dashyProminent)
                    }
                    ForEach(remote.urls(), id: \.self) { Text($0).font(Typo.mono(size: 11)).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
            Section("Paired phones") {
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
                        Button("Revoke") { remote.revoke(d.id) }.buttonStyle(.dashy)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var status: some View {
        if let e = remote.error {
            Text(e).font(.caption).foregroundStyle(Palette.error)
        } else if remote.isRunning {
            Text(remote.connected.isEmpty ? "On, listening on port \(remote.port)." : "On, \(remote.connected.joined(separator: ", ")) connected.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Off.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func detail(_ d: RemoteDevice) -> String {
        let seen = d.lastSeen.map { "last seen \($0.formatted(.relative(presentation: .named)))" } ?? "never connected"
        return "Paired \(d.pairedAt.formatted(date: .abbreviated, time: .omitted)), \(seen)"
    }

    private func setEnabled(_ on: Bool) {
        model.store.settings.remoteEnabled = on
        if on { remote.start(port: port) } else { remote.stop(); remote.clearPairCode() }
    }

    private func setPort(_ p: Int) {
        let clamped = min(max(p, 1024), 65535)
        model.store.settings.remotePort = clamped
        if enabled { remote.start(port: clamped) }
    }
}

private struct QRView: View {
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
