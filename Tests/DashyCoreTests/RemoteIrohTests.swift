import Foundation
import Testing
@testable import DashyCore

@MainActor
@Suite struct RemoteIrohTests {
    @Test func sidecarStatusLinesSetTheEndpointAndState() {
        var changes = 0
        let iroh = RemoteIroh { changes += 1 }
        iroh.handle(line: #"{"event":"starting","id":"abc"}"#)
        #expect(iroh.endpointId == "abc")
        #expect(iroh.state == .off)
        iroh.handle(line: #"{"event":"ready","id":"abc","relay":"https://r.example/"}"#)
        #expect(iroh.state == .online)
        #expect(iroh.relay == "https://r.example/")
        #expect(changes >= 2)
    }

    @Test func junkAndPerConnectionErrorsAreIgnored() {
        let iroh = RemoteIroh {}
        iroh.handle(line: "not json")
        iroh.handle(line: #"{"event":"error","message":"target down"}"#)
        iroh.handle(line: #"{"event":"peer","id":"p"}"#)
        #expect(iroh.state == .off)
        #expect(iroh.endpointId == nil)
    }

    @Test func noPairLinkWhileIrohIsOffline() {
        let host = RemoteHost(store: AgentStore(persistence: nil), devices: RemoteDevices(url: nil))
        host.newPairCode()
        #expect(host.irohLink() == nil)
    }
}
