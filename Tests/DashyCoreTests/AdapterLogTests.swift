import Foundation
import Testing
@testable import DashyCore

@Test func adapterLogRotatesWhenLarge() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-log-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("adapter.log")

    try Data("small".utf8).write(to: log)
    AdapterProcess.rotateLog(at: log, maxBytes: 100)
    #expect(FileManager.default.fileExists(atPath: log.path))
    #expect(!FileManager.default.fileExists(atPath: log.path + ".1"))

    try Data(repeating: 65, count: 200).write(to: log)
    AdapterProcess.rotateLog(at: log, maxBytes: 100)
    #expect(!FileManager.default.fileExists(atPath: log.path))
    #expect((try Data(contentsOf: dir.appendingPathComponent("adapter.log.1"))).count == 200)

    // A second rotation replaces the single kept copy.
    try Data(repeating: 66, count: 300).write(to: log)
    AdapterProcess.rotateLog(at: log, maxBytes: 100)
    #expect((try Data(contentsOf: dir.appendingPathComponent("adapter.log.1"))).count == 300)
}

@Test func staleAgentLogsAreMatchedByUUIDName() throws {
    let id = UUID().uuidString
    #expect(AdapterProcess.isStaleAgentLog("\(id).log"))
    #expect(!AdapterProcess.isStaleAgentLog("adapter.log"))
    #expect(!AdapterProcess.isStaleAgentLog("adapter.log.1"))
    #expect(!AdapterProcess.isStaleAgentLog("\(id).txt"))
    #expect(!AdapterProcess.isStaleAgentLog("\(id).log.1"))

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-log-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for n in ["\(id).log", "adapter.log", "dashy.log"] { try Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
    AdapterProcess.removeStaleAgentLogs(in: dir)
    let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
    #expect(left == ["adapter.log", "dashy.log"])
}
