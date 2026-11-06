import Testing
@testable import DashyCore

@Suite struct ShellCommandTests {
    @Test func splitsStatementsOutsideQuotesAndSubshells() {
        let s = "cd /x; echo \"a; b\" && prev=$(az account show; true)\nls | wc"
        #expect(ShellCommand.statements(s) == ["cd /x", "echo \"a; b\"", "prev=$(az account show; true)", "ls | wc"])
    }
}
