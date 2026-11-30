import Foundation
import Darwin

/// The call stack of another thread, read while that thread is suspended. The freeze watchdog uses it on the
/// main thread: `sample` attaches a second or more after a stall starts and misses short ones, this takes a
/// stack in microseconds. arm64 only (frame pointers are always kept there).
///
/// While the target is suspended it may hold the allocator or dyld lock, so `capture` only reads registers and
/// stack memory into a caller-provided buffer: no allocation, no `dladdr`, no logging. Symbolication happens
/// afterwards, with the thread running again.
public struct ThreadStackTarget: @unchecked Sendable {
    let port: mach_port_t
    let stackTop: UInt

    /// Describes the calling thread, so call it on the thread you want to watch.
    public static func current() -> ThreadStackTarget {
        ThreadStackTarget(port: mach_thread_self(), stackTop: UInt(bitPattern: pthread_get_stackaddr_np(pthread_self())))
    }
}

@_silgen_name("swift_demangle")
private func swiftDemangle(_ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: UInt,
                           _ outputBuffer: UnsafeMutablePointer<CChar>?, _ outputBufferSize: UnsafeMutablePointer<UInt>?,
                           _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

public enum ThreadStack {
    /// Room for `capture`'s output: pc, lr, then return addresses.
    public static let capacity = 96
    private static let mask: UInt = 0x0000_7FFF_FFFF_FFFF   // strips pointer-authentication bits

    /// Raw addresses of `target`'s stack, innermost first: `buffer[0]` is the program counter, `buffer[1]` the
    /// link register (0 when unknown), the rest are return addresses. Returns the count, 0 when the thread
    /// couldn't be read. Safe to call from any other thread; the target is resumed before it returns.
    public static func capture(_ target: ThreadStackTarget, into buffer: UnsafeMutablePointer<UInt>, capacity: Int) -> Int {
        #if arch(arm64)
        guard capacity >= 3, thread_suspend(target.port) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(target.port) }

        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let kr = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(target.port, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        buffer[0] = UInt(state.__pc) & mask
        buffer[1] = UInt(state.__lr) & mask
        var n = 2
        let sp = UInt(state.__sp) & mask
        var fp = UInt(state.__fp) & mask
        while n < capacity {
            // A frame record is [previous fp, return address]; it must lie on this thread's stack, above sp.
            guard fp >= sp, fp & 0xF == 0, fp + 16 <= target.stackTop, let rec = UnsafePointer<UInt>(bitPattern: fp) else { break }
            let ret = rec[1] & mask
            let next = rec[0] & mask
            if ret == 0 { break }
            buffer[n] = ret
            n += 1
            if next <= fp { break }
            fp = next
        }
        return n
        #else
        return 0
        #endif
    }

    /// Raw addresses from `capture`, as one line per frame: `image  symbol + offset  [0xaddress base 0xloadaddress]`.
    /// The link register is only shown when it points into a different function than the program counter (a leaf
    /// function that hasn't built a frame); otherwise it is just the last call's return address.
    public static func symbolicate(_ raw: [UInt]) -> [String] {
        guard raw.count >= 2 else { return [] }
        var lines: [String] = []
        let pc = raw[0]
        let first = describe(pc, isReturn: false)
        lines.append(first.text)
        let lr = raw[1]
        let rest = Array(raw.dropFirst(2))
        if lr != 0, lr != rest.first {
            let d = describe(lr, isReturn: true)
            if d.symbol != first.symbol || d.image != first.image { lines.append(d.text) }
        }
        for a in rest { lines.append(describe(a, isReturn: true).text) }
        return lines
    }

    private static func demangle(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s") else { return name }
        return name.withCString { c in
            guard let out = swiftDemangle(c, UInt(strlen(c)), nil, nil, 0) else { return name }
            defer { free(out) }
            return String(cString: out)
        }
    }

    private static func describe(_ address: UInt, isReturn: Bool) -> (text: String, symbol: String, image: String) {
        // A return address points at the instruction after the call, which can belong to the next function.
        let lookup = isReturn && address > 0 ? address - 1 : address
        var info = Dl_info()
        guard let p = UnsafeRawPointer(bitPattern: lookup), dladdr(p, &info) != 0 else {
            let hex = String(address, radix: 16)
            return ("???  [0x\(hex)]", "", "")
        }
        let image = info.dli_fname.map { ($0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } as NSString).lastPathComponent } ?? "?"
        let mangled = info.dli_sname.map { String(cString: $0) } ?? "?"
        let symbol = demangle(mangled)
        let offset = info.dli_saddr.map { Int(lookup) - Int(bitPattern: $0) } ?? 0
        let base = info.dli_fbase.map { String(UInt(bitPattern: $0), radix: 16) } ?? "0"
        return ("\(image)  \(symbol) + \(offset)  [0x\(String(address, radix: 16)) base 0x\(base)]", symbol, image)
    }
}
