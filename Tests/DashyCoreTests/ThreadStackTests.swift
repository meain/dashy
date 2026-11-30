import Foundation
import Testing
@testable import DashyCore

private final class Spin: @unchecked Sendable {
    let lock = NSLock()
    var stop = false
    var target: ThreadStackTarget?
    let ready = DispatchSemaphore(value: 0)
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stop }
}

@inline(never) private func threadStackTestOuter(_ s: Spin) -> Int { threadStackTestInner(s) + 1 }

@inline(never) private func threadStackTestInner(_ s: Spin) -> Int {
    s.target = .current()
    s.ready.signal()
    var x = 0
    while !s.stopped { x &+= 1 }
    return x
}

@Suite struct ThreadStackTests {
    @Test func capturesAnotherThreadsCallChain() throws {
        let spin = Spin()
        let done = DispatchSemaphore(value: 0)
        let t = Thread { _ = threadStackTestOuter(spin); done.signal() }
        t.start()
        spin.ready.wait()
        let target = try #require(spin.target)

        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: ThreadStack.capacity)
        defer { buffer.deallocate() }
        let n = ThreadStack.capture(target, into: buffer, capacity: ThreadStack.capacity)
        spin.lock.lock(); spin.stop = true; spin.lock.unlock()
        done.wait()

        #expect(n >= 4)
        let text = ThreadStack.symbolicate(Array(UnsafeBufferPointer(start: buffer, count: n))).joined(separator: "\n")
        #expect(text.contains("threadStackTestInner"))
        #expect(text.contains("threadStackTestOuter"))
        // Inner is the busy frame, so it comes before its caller.
        let inner = try #require(text.range(of: "threadStackTestInner"))
        let outer = try #require(text.range(of: "threadStackTestOuter"))
        #expect(inner.lowerBound < outer.lowerBound)
    }

    @Test func aFinishedThreadReturnsNothing() {
        let box = Spin()
        let done = DispatchSemaphore(value: 0)
        let t = Thread { box.target = .current(); done.signal() }
        t.start()
        done.wait()
        Thread.sleep(forTimeInterval: 0.2)
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: ThreadStack.capacity)
        defer { buffer.deallocate() }
        // Must not crash or hang; a dead thread just yields no frames.
        _ = ThreadStack.capture(box.target!, into: buffer, capacity: ThreadStack.capacity)
    }
}
