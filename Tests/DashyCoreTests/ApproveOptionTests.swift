import Foundation
import Testing
@testable import DashyCore

// `PendingRequest.approveOption`: the one option the card's Approve, ↩ on the grid and a notification's Allow send.

private func permission(_ options: [PermissionOption], plan: Bool = false) -> PendingRequest {
    let call = plan
        ? ToolCallFields(toolCallId: "t", rawInput: ["plan": "## Plan"])
        : ToolCallFields(toolCallId: "t", kind: .execute, rawInput: ["command": "ls"])
    return PendingRequest(kind: .permission(RequestPermissionRequest(sessionId: "s", toolCall: call, options: options)), toolCallId: "t")
}

private let auto = PermissionOption(optionId: "exit-plan-auto", name: "Yes, and use auto mode", kind: .allowAlways)
private let clearAuto = PermissionOption(optionId: "exit-plan-clear-auto", name: "Yes, clear context and use auto mode", kind: .allowAlways)
private let bypass = PermissionOption(optionId: "exit-plan-bypass", name: "Yes, and bypass permissions", kind: .allowAlways)
private let manual = PermissionOption(optionId: "exit-plan-default", name: "Yes, and manually approve edits", kind: .allowOnce)
private let keepPlanning = PermissionOption(optionId: "reject", name: "No, keep planning", kind: .rejectOnce)

@Test func planApproveIsAutoAcceptNotFirstAllowOnce() {
    // The adapter's order varies; the choice must not depend on it.
    #expect(permission([auto, clearAuto, bypass, manual, keepPlanning], plan: true).approveOption?.optionId == "exit-plan-auto")
    #expect(permission([manual, bypass, clearAuto, auto, keepPlanning], plan: true).approveOption?.optionId == "exit-plan-auto")
}

@Test func planApproveFallsBack() {
    // Only "clear context" and "bypass" always-options: the first of them, still ahead of allow-once.
    #expect(permission([manual, clearAuto, bypass, keepPlanning], plan: true).approveOption?.optionId == "exit-plan-clear-auto")
    // No always-option at all: allow-once.
    #expect(permission([manual, keepPlanning], plan: true).approveOption?.optionId == "exit-plan-default")
    // Nothing allows.
    #expect(permission([keepPlanning], plan: true).approveOption == nil)
}

@Test func ordinaryPermissionApproveIsAllowOnce() {
    let once = PermissionOption(optionId: "allow", name: "Allow once", kind: .allowOnce)
    let always = PermissionOption(optionId: "always", name: "Always allow ls", kind: .allowAlways)
    let deny = PermissionOption(optionId: "reject", name: "Deny", kind: .rejectOnce)
    #expect(permission([always, once, deny]).approveOption?.optionId == "allow")
    // No allow-once: any allow option.
    #expect(permission([deny, always]).approveOption?.optionId == "always")
    #expect(permission([deny]).approveOption == nil)
}

@Test func approveOptionIsNilForNonPermissions() {
    let url = PendingRequest(kind: .url(message: "Sign in", url: "https://example.com"), toolCallId: nil)
    #expect(url.approveOption == nil)
}
