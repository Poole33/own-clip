import AppKit
import Foundation

extension SmokeTests {
    static func testReorderTargets() throws {
        try check(ItemOrder.targetIndex(at: 500, leading: 18, extent: 210, spacing: 12, count: 2) == 1,
                  "The empty area after two items did not target the last slot")
        try check(ItemOrder.targetIndex(at: 0, leading: 9, extent: 44, spacing: 5, count: 3) == 0,
                  "Moving before the first item failed")
        try check(ItemOrder.targetIndex(at: 80, leading: 9, extent: 44, spacing: 5, count: 3) == 1,
                  "Dragging to a middle slot failed")
        try check(ItemOrder.targetIndex(at: 18 + 5 * 222 + 105, leading: 18, extent: 210, spacing: 12, count: 10) == 5,
                  "Dragging in a scrolled collection did not target the document slot")
        try check(ItemOrder.targetIndex(at: 0, leading: 0, extent: 44, spacing: 5, count: 0) == nil,
                  "An empty collection returned a drop target")
    }

    static func testPasteStack(_ clip: ClipSummary) throws {
        var stack = PasteStack()
        try check(stack.mode == .pop, "The stack did not default to pop mode")
        stack.append(clip)
        stack.append(clip)
        let first = stack.entries[0]
        let last = stack.entries[1]
        stack.finishPaste(first)
        try check(stack.next?.id == last.id, "Pop mode skipped the last entry")
        stack.finishPaste(last)
        try check(stack.isEmpty && stack.next == nil, "Pop mode did not remove the final pasted entry")

        stack.setMode(.loop)
        stack.append(clip)
        stack.append(clip)
        let start = stack.entries[0]
        let end = stack.entries[1]
        stack.finishPaste(start)
        try check(stack.entries.count == 2 && stack.pastedIDs == [start.id] && stack.next?.id == end.id,
                  "Loop mode did not retain the pasted entry and advance to the next one")
        stack.finishPaste(end)
        try check(stack.pastedIDs.isEmpty && stack.next?.id == start.id, "Loop mode did not reset after the final entry")
        stack.finishPaste(start)
        stack.removeAll { $0.id == end.id }
        try check(stack.pastedIDs.isEmpty && stack.next?.id == start.id, "Removing the last pending entry stalled the loop")
        stack.setMode(.pop)
        stack.finishPaste(start)
        try check(stack.isEmpty, "Switching back to pop mode did not consume the retained entry")

        stack.setMode(.loop)
        stack.append(clip)
        stack.append(clip)
        stack.append(clip)
        let ids = stack.entries.map(\.id)
        stack.finishPaste(stack.entries[0])
        stack.reorder([ids[2], ids[0], ids[1]])
        try check(stack.entries.map(\.id) == [ids[2], ids[0], ids[1]] && stack.next?.id == ids[2],
                  "Reordering did not update next paste position")
        try check(stack.pastedIDs == [ids[0]], "Reordering reset the current paste cycle")
        stack.reorder([ids[1], ids[2]])
        try check(stack.entries.map(\.id) == [ids[1], ids[0], ids[2]], "Partial reorder moved an unrelated stack entry")
    }

    static func testStackPlainTextPreference() throws {
        let suite = "OwnClip-StackPlainTextTests-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }

        let original = AppController(preferences: preferences)
        try check(original.stackPlainText, "Sequential paste did not default to plain text")
        original.setStackPlainText(false)
        original.closeStack()
        try check(!original.stackPlainText, "Closing the stack reset the plain-text choice")

        let reopened = AppController(preferences: UserDefaults(suiteName: suite)!)
        try check(!reopened.stackPlainText, "The saved off state was lost after relaunch")
        reopened.setStackPlainText(true)
        try check(AppController(preferences: preferences).stackPlainText, "The saved on state was lost after relaunch")
    }
}
