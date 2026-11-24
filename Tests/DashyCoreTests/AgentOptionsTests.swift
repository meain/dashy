import Foundation
import Testing
@testable import DashyCore

private func option(_ id: String, category: String, _ values: [(String, String)]) -> SessionConfigOption {
    SessionConfigOption(json: ["id": .string(id), "name": .string(id), "category": .string(category), "currentValue": .string(values[0].0),
                               "options": .array(values.map { ["value": .string($0.0), "name": .string($0.1)] })])!
}

private func tempFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("dashy-agent-options-\(UUID().uuidString.prefix(8)).json")
}

@Suite struct AgentOptionsTests {
    @Test func defaultsKeepTodaysOrderAndLabels() {
        let o = AgentOptions(file: nil)
        #expect(o.values(.model) == ["default", "opus", "sonnet", "haiku"])
        #expect(o.values(.mode) == ["default", "acceptEdits", "plan", "auto"])
        #expect(o.values(.effort) == ["default", "low", "medium", "high", "xhigh", "max"])
        #expect(o.models.map(\.name) == ["Default", "Opus", "Sonnet", "Haiku"])
        #expect(o.modes.map(\.name) == ["Manual", "Accept edits", "Plan", "Auto"])
        #expect(o.name(.mode, "acceptEdits") == "Accept edits")
        #expect(o.name(.model, "unknown") == "unknown")
    }

    @Test func topUpAddsNewModelsAndEffortsButNeverModes() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let o = AgentOptions(file: file)
        let added = o.absorb([
            option("model", category: "model", [("default", "Default (recommended)"), ("opus", "Opus 5.5"), ("opus[1m]", "Opus (1M context)")]),
            option("mode", category: "mode", [("default", "Default"), ("bypassPermissions", "Bypass")]),
            option("effort", category: "thought_level", [("default", "Default"), ("high", "High"), ("ultra", "Ultra")]),
        ])
        #expect(added)
        // Built-ins first and unrenamed; the new value at the end with the adapter's label.
        #expect(o.values(.model) == ["default", "opus", "sonnet", "haiku", "opus[1m]"])
        #expect(o.name(.model, "opus") == "Opus" && o.name(.model, "opus[1m]") == "Opus (1M context)")
        #expect(o.values(.effort).last == "ultra" && o.name(.effort, "ultra") == "ultra")
        #expect(!o.allows(.mode, "bypassPermissions"))
        // Seeing the same values again changes nothing.
        #expect(!o.absorb([option("model", category: "model", [("opus[1m]", "Opus (1M context)")])]))
        // The cache brings them back at the next launch.
        let again = AgentOptions(file: file)
        #expect(again.allows(.model, "opus[1m]") && again.allows(.effort, "ultra"))
        #expect(again.values(.model).prefix(4) == ["default", "opus", "sonnet", "haiku"])
    }

    @Test func extrasAreCapped() {
        let o = AgentOptions(file: nil)
        let many = (0..<40).map { ("m\($0)", "M\($0)") }
        o.absorb([option("model", category: "model", many)])
        #expect(o.values(.model).count == AgentOptionsTests.builtIns + AgentOptions.maxExtras)
        #expect(o.values(.model).last == "m39")
        #expect(!o.allows(.model, "m0"))
    }

    static let builtIns = AgentOptions.builtInModels.count

    @Test @MainActor func validationFollowsTheTopUp() throws {
        let o = AgentOptions(file: nil)
        #expect(throws: ControlError.self) { try ControlHandler.option("model", ["model": "opus[1m]"], options: o) }
        o.absorb([option("model", category: "model", [("opus[1m]", "Opus (1M context)")])])
        #expect(try ControlHandler.option("model", ["model": "opus[1m]"], options: o) == "opus[1m]")
        #expect(try ControlHandler.option("effort", ["effort": "max"], options: o) == "max")
        #expect(throws: ControlError.self) { try ControlHandler.option("mode", ["mode": "bypassPermissions"], options: o) }
    }

    @Test func everyListUsesTheSharedOne() throws {
        let shared = AgentOptions.shared
        #expect(LinkRouter.models == Set(shared.values(.model)))
        #expect(LinkRouter.modes == Set(shared.values(.mode)))
        #expect(LinkRouter.efforts == Set(shared.values(.effort)))
        #expect(QuickStart.models == shared.values(.model).filter { $0 != "default" })
        #expect(QuickStart.efforts == shared.values(.effort).filter { $0 != "default" })
        #expect(QuickStart.modes == shared.values(.mode))
        // A link with today's values still parses, and a typo is still refused.
        let ok = try LinkRouter.parse(URL(string: "dashy://new?prompt=x&model=haiku&mode=plan&effort=xhigh")!)
        #expect(ok == .new(LinkNew(prompt: "x", mode: "plan", model: "haiku", effort: "xhigh")))
        #expect(throws: LinkError.self) { try LinkRouter.parse(URL(string: "dashy://new?prompt=x&model=opuss")!) }
        #expect(QuickStart.instructions.contains("\"model\": \"opus|sonnet|haiku"))
    }
}
