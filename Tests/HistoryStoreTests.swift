import AppKit
import Foundation
import SQLite3

extension SmokeTests {
    static func testHistory(at directory: URL, text: ClipboardPayload, image: ClipboardPayload) throws {
        let now = Date()
        let hour = 3_600.0
        let textSummary = text.summary(source: "旧来源", date: now.addingTimeInterval(-30 * hour))
        let imageSummary = image.summary(source: "图片", date: now.addingTimeInterval(-26 * hour))
        let latest = text.summary(source: "新来源", date: now)
        do {
            let store = try HistoryStore(directory: directory)
            try store.save(text, summary: textSummary)
            try store.save(image, summary: imageSummary)
            try store.save(text, summary: latest)
            try check(store.history().map(\.id) == [textSummary.id, imageSummary.id], "Deduplication or order failed")
        }
        let recovered = try HistoryStore(directory: directory)
        try check(recovered.history().first?.source == "新来源", "History failed to survive reopen")
        try check(recovered.read(textSummary.id).plainText == "Rich text", "Stored payload did not survive reopen")
        let cutoff = now.addingTimeInterval(-24 * hour)
        try check(recovered.purge(before: cutoff) == [imageSummary.id], "Purge removed the wrong history rows")
        try check(!FileManager.default.fileExists(atPath: recovered.payloadFile(for: imageSummary.id).path), "Expired payload is still present")
        try recovered.clear()
        try check(recovered.history().isEmpty, "Clear did not remove history")
        try check(!FileManager.default.fileExists(atPath: recovered.payloadFile(for: textSummary.id).path), "Clear left clipboard content")
    }

    static func testFavorites(at directory: URL, text: ClipboardPayload, image: ClipboardPayload) throws {
        let past = Date().addingTimeInterval(-172_800)
        let oldText = text.summary(source: "Text", date: past)
        let recentImage = image.summary(source: "Image")
        let note = "常用模板 📝"
        do {
            let store = try HistoryStore(directory: directory)
            try store.save(text, summary: oldText)
            try store.save(image, summary: recentImage)
            try check(try store.saveFavorite(oldText) == .added, "Could not collect an existing history item")
            try check(try store.saveFavorite(recentImage) == .added, "Could not collect an image")
            try store.updateFavoriteNote(note, for: oldText.id)
            try check(try store.saveFavorite(oldText) == .alreadySaved, "Duplicate collection allocated another slot")
            try check(try store.purge(before: past.addingTimeInterval(1)) == [oldText.id], "Collecting an item extended its history retention")
            try store.clear()
            try check(try store.history().isEmpty, "Collecting an item prevented clearing history")
        }
        let store = try HistoryStore(directory: directory)
        let favorites = try store.favorites()
        try check(favorites.map(\.clip.id) == [recentImage.id, oldText.id] && favorites.last?.note == note,
                  "Favorite order or note changed after duplicate collection or restart")
        try check(try store.read(oldText.id).plainText == text.plainText, "Expired favorite lost its payload")
        try check(try store.read(recentImage.id).imageData == image.imageData, "Clearing history removed a favorite image")
        try store.updateFavoriteNote("", for: oldText.id)
        try check(try store.favorites().last?.note == "", "Removing a note removed the favorite or retained the note")

        for number in 1...29 {
            let item = ClipboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("Item \(number)".utf8))
            let payload = ClipboardPayload(items: [[item]])
            let clip = payload.summary(source: "Test")
            try store.save(payload, summary: clip)
            if number == 29 {
                let full = try store.favorites().map(\.clip.id)
                try check(full.count == 30, "Favorites did not reach the expected capacity")
                try check(try store.saveFavorite(clip) == .full, "Favorites accepted a 31st item")
                try check(try store.saveFavorite(oldText) == .alreadySaved, "A duplicate reported that Favorites was full")
                try check(try store.favorites().map(\.clip.id) == full, "A full collection changed its entries")
                try store.removeFavorite(oldText.id)
                try check(!FileManager.default.fileExists(atPath: store.payloadFile(for: oldText.id).path),
                          "Removing the last reference left the favorite payload behind")
                try check(try store.saveFavorite(clip) == .added, "Removing a favorite did not free a slot")
                try store.removeFavorite(clip.id)
                try check(try store.read(clip.id).plainText == "Item 29", "Removing a favorite deleted the history payload")
            } else {
                try check(try store.saveFavorite(clip) == .added, "Favorites filled before reaching 30 items")
            }
        }
    }

    static func testReordering(at directory: URL, text: ClipboardPayload, image: ClipboardPayload) throws {
        let now = Date()
        let oldest = text.summary(source: "Old", date: now.addingTimeInterval(-172_800))
        let newest = image.summary(source: "New", date: now)
        let extra = ClipboardPayload(items: [[ClipboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue,
                                                                      data: Data("Middle".utf8))]])
        let middle = extra.summary(source: "Middle", date: now.addingTimeInterval(-3_600))
        do {
            let store = try HistoryStore(directory: directory)
            try store.save(image, summary: newest)
            try store.save(text, summary: oldest)
            try store.save(extra, summary: middle)
            try check(try store.saveFavorite(oldest) == .added, "Could not collect oldest item")
            try check(try store.saveFavorite(middle) == .added, "Could not collect middle item")
            try check(try store.saveFavorite(newest) == .added, "Could not collect newest item")
            try store.updateFavoriteNote("Note", for: oldest.id)
        }

        // Recreate the schema used before manual ordering was introduced.
        do {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            try check(sqlite3_open(directory.appendingPathComponent("History.sqlite3").path, &connection) == SQLITE_OK,
                      "Could not open history migration fixture")
            try check(sqlite3_exec(connection, """
                DROP INDEX clips_by_order;
                DROP INDEX favorites_by_order;
                ALTER TABLE clips DROP COLUMN sort_order;
                ALTER TABLE favorites DROP COLUMN sort_order;
                """, nil, nil, nil) == SQLITE_OK, "Could not recreate legacy schema")
        }

        do {
            let store = try HistoryStore(directory: directory)
            let original = [newest.id, middle.id, oldest.id]
            try check(try store.history().map(\.id) == original, "Migration changed history date order")
            try check(try store.favorites().map(\.clip.id) == original, "Migration changed favorite order")
            try check(try store.reorderHistory([oldest.id, newest.id]) == [oldest.id, middle.id, newest.id],
                      "Reordering did not return the committed history order")
            try check(try store.history().map(\.id) == [oldest.id, middle.id, newest.id],
                      "Reordering search results moved a hidden history item")
            try check(try store.favorites().map(\.clip.id) == original, "History reorder changed favorite order")
            try check(try store.reorderFavorites([middle.id, newest.id, oldest.id]) == [middle.id, newest.id, oldest.id],
                      "Reordering did not return the committed favorite order")
            try check(try store.saveFavorite(oldest) == .alreadySaved, "Reordered favorite was duplicated")
        }

        let store = try HistoryStore(directory: directory)
        try check(try store.history().map(\.id) == [oldest.id, middle.id, newest.id], "Manual history order was lost on reopen")
        let favorites = try store.favorites()
        try check(favorites.map(\.clip.id) == [middle.id, newest.id, oldest.id] && favorites.last?.note == "Note",
                  "Manual favorite order or note was lost on reopen")
        try check(try store.history().first?.date == oldest.date, "Reordering changed capture date")
        try check(try store.purge(before: now.addingTimeInterval(-86_400)) == [oldest.id], "Reordering changed history expiration")
        try store.save(image, summary: image.summary(source: "Again"))
        try check(try store.history().map(\.id) == [newest.id, middle.id], "Recopying an item did not move it to the front")
        try check(try store.reorderHistory([middle.id, newest.id]) == [middle.id, newest.id], "Moving one of two items to the end failed")
        try check(try store.reorderHistory([newest.id, middle.id]) == [newest.id, middle.id], "Swapping two items back failed")
        try check(try store.history().map(\.id) == [newest.id, middle.id], "Repeated moves did not preserve database ranks")
        store.reorderAsync([middle.id, newest.id], favorites: false) { _ in }
        try check(try store.history().map(\.id) == [middle.id, newest.id], "A read overtook a queued reorder")
        store.reorderAsync([newest.id, middle.id], favorites: false) { _ in }
        try store.save(extra, summary: extra.summary(source: "Again"))
        try check(try store.history().map(\.id) == [middle.id, newest.id], "A queued reorder overtook a newer capture")
        store.reorderAsync([newest.id, middle.id], favorites: false) { _ in }
        store.waitForPendingWrites()
        let reopened = try HistoryStore(directory: directory)
        try check(try reopened.history().map(\.id) == [newest.id, middle.id], "Pending reorder was not flushed for relaunch")
        try check(try store.favorites().map(\.clip.id) == [middle.id, newest.id, oldest.id], "Recopying changed favorite order")
        try check(try store.read(oldest.id).plainText == text.plainText, "Reordering lost the retained favorite payload")
    }
}
