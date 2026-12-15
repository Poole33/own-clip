import AppKit
import Foundation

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
}
