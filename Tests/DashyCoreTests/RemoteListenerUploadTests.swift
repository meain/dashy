import Foundation
import Network
import Testing
@testable import DashyCore

@Test func listenerBindsLoopbackOnlyWhenAsked() {
    let p = NWEndpoint.Port(rawValue: 7878)!
    #expect(RemoteServer.localEndpoint(port: p, loopbackOnly: false) == nil)
    #expect(RemoteServer.localEndpoint(port: p, loopbackOnly: true) == .hostPort(host: .ipv4(.loopback), port: p))
    #expect(RemoteServer.isLoopback(.ipv4(.loopback)))
    #expect(RemoteServer.isLoopback(.ipv6(.loopback)))
    #expect(!RemoteServer.isLoopback(.ipv4(IPv4Address("192.168.1.20")!)))
    #expect(!RemoteServer.isLoopback(.ipv4(IPv4Address("100.64.0.5")!)))
}

@Suite(.serialized) @MainActor struct IrohOnlyHostTests {
    @Test func irohOnlyListensOnLoopbackAndAdvertisesNoAddress() async throws {
        let store = AgentStore(persistence: nil)
        store.settings.remoteIrohOnly = true
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let port = Int.random(in: 40000..<60000)
        host.start(port: port, iroh: false)
        defer { host.stop() }
        for _ in 0..<50 where !host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try #require(host.isRunning, "server didn't start: \(host.error ?? "")")
        #expect(host.loopbackOnly)
        #expect(host.urls().isEmpty)
        host.newPairCode()
        #expect(host.controlStatus(newCode: false)["link"] == nil)
        #expect(host.controlStatus(newCode: false)["irohOnly"]?.boolValue == true)
        // The iroh sidecar's route (127.0.0.1) still reaches it: the server answers, it just refuses the command.
        let c = RemoteHostTests.Client(port: port)
        await #expect(throws: ControlError.self) { _ = try await c.call("agents") }
    }

    @Test func defaultStillListensEverywhere() async throws {
        let host = RemoteHost(store: AgentStore(persistence: nil), devices: RemoteDevices(url: nil))
        host.start(port: Int.random(in: 40000..<60000), iroh: false)
        defer { host.stop() }
        #expect(!host.loopbackOnly)
    }
}

private func tempDir() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dashy-uploads-\(UUID().uuidString)")
}

private func mode(_ path: String) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: path)
    return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func uploadsGoToTmp() {
    let p = RemoteUploads.directory.path
    #expect(p == "/tmp/dashy-remote-uploads" || p == "/tmp/dashy-debug-remote-uploads")
}

@Test func uploadFolderIsCreatedOwnerOnlyAndFilesAre0600() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try RemoteUploads.prepare(dir)
    #expect(try mode(dir.path) == 0o700)
    // A second send reuses the folder.
    try RemoteUploads.prepare(dir)
    let file = dir.appendingPathComponent("a.jpg")
    try RemoteUploads.write(Data("hi".utf8), to: file)
    #expect(try mode(file.path) == 0o600)
    #expect(try Data(contentsOf: file) == Data("hi".utf8))
    // Never replaces or follows what is already there.
    #expect(throws: ControlError.self) { try RemoteUploads.write(Data("x".utf8), to: file) }
}

@Test func untrustedUploadFoldersAreRefused() throws {
    let fm = FileManager.default
    let loose = tempDir()
    defer { try? fm.removeItem(at: loose) }
    try fm.createDirectory(at: loose, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: loose.path)
    #expect(throws: ControlError.self) { try RemoteUploads.prepare(loose) }
    #expect(try fm.contentsOfDirectory(atPath: loose.path).isEmpty)

    // A symlink planted in its place (to a folder that is otherwise fine) is not followed.
    let target = tempDir()
    let link = tempDir()
    defer { try? fm.removeItem(at: target); try? fm.removeItem(at: link) }
    try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    #expect(throws: ControlError.self) { try RemoteUploads.prepare(link) }

    // A plain file in its place.
    let file = tempDir()
    defer { try? fm.removeItem(at: file) }
    try Data().write(to: file)
    #expect(throws: ControlError.self) { try RemoteUploads.prepare(file) }
}
