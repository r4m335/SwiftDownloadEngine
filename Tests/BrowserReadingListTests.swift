import Foundation
import XCTest
@testable import DownloadEngineKit

final class BrowserReadingListTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserReadingListTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    @MainActor
    func testAddDuplicateDetectionIncognitoAndProgressTracking() {
        let store = BrowserReadingListStore(directoryURL: tempDirectory)
        let offlineStore = BrowserReadingListOfflineStore(directoryURL: tempDirectory)
        let manager = BrowserReadingListManager(store: store, offlineStore: offlineStore)

        XCTAssertEqual(manager.collections.count, 5)

        let articleURL = URL(string: "https://tech.example.com/articles/ai-future")!

        // Incognito must never persist
        let incognitoAdd = manager.addArticle(url: articleURL, title: "AI Future", isIncognito: true)
        XCTAssertNil(incognitoAdd)
        XCTAssertTrue(manager.items.isEmpty)

        // Normal add
        let added = manager.addArticle(
            url: articleURL,
            title: "Understanding Artificial Intelligence",
            description: "Deep dive into modern AI.",
            isIncognito: false
        )
        XCTAssertNotNil(added)
        XCTAssertEqual(manager.items.count, 1)
        XCTAssertEqual(added?.status, .unread)
        XCTAssertEqual(manager.confirmationToast, "Added to Reading List")

        // Duplicate URL triggers duplicatePromptItem instead of creating a duplicate
        let dup = manager.addArticle(url: URL(string: "https://tech.example.com/articles/ai-future#section2")!, title: "AI", isIncognito: false)
        XCTAssertEqual(dup?.id, added?.id)
        XCTAssertEqual(manager.items.count, 1)
        XCTAssertEqual(manager.duplicatePromptItem?.id, added?.id)

        // Progress tracking: 40% -> .reading, 95% -> suggests completion without forcing .completed
        manager.updateProgress(for: articleURL, scrollY: 400, contentHeight: 1000)
        XCTAssertEqual(manager.items.first?.status, .reading)
        XCTAssertEqual(manager.items.first?.progressPercent, 40)

        manager.updateProgress(for: articleURL, scrollY: 950, contentHeight: 1000)
        XCTAssertEqual(manager.items.first?.status, .reading, "Must not auto-mark completed just by scrolling")
        XCTAssertEqual(manager.completionSuggestionItem?.id, added?.id)

        // Manual completion
        if let id = added?.id {
            manager.markAsRead(id: id)
            XCTAssertEqual(manager.items.first?.status, .completed)
            XCTAssertEqual(manager.items.first?.progressPercent, 100)
            manager.markAsUnread(id: id)
            XCTAssertEqual(manager.items.first?.status, .unread)
            XCTAssertEqual(manager.items.first?.progressPercent, 0)
        }
    }

    @MainActor
    func testOfflineExtractionSanitizationSearchAndCollections() async throws {
        let store = BrowserReadingListStore(directoryURL: tempDirectory)
        let offlineStore = BrowserReadingListOfflineStore(directoryURL: tempDirectory)
        let manager = BrowserReadingListManager(store: store, offlineStore: offlineStore)

        let url = URL(string: "https://blog.example.org/rust-guide")!
        let item = try XCTUnwrap(manager.addArticle(url: url, title: "Introduction to Rust"))

        let rawArticle = BrowserReaderArticle(
            title: "Introduction to Rust",
            byline: "Jane Doe",
            siteName: "Example Blog",
            publishDate: nil,
            readingTimeMinutes: 1,
            contentHTML: "<article><h1>Introduction to Rust</h1><script>alert(1)</script><p onclick=\"evil()\">Ownership and borrowing make Rust memory safe.</p></article>",
            plainText: "Introduction to Rust Ownership and borrowing make Rust memory safe.",
            sourceURL: url
        )

        let savedOffline = await manager.saveOfflineArticle(id: item.id, article: rawArticle, downloadImages: false)
        XCTAssertTrue(savedOffline)
        XCTAssertEqual(manager.items.first?.offlineStatus, .available)
        XCTAssertGreaterThan(manager.offlineStorageBytes(), 0)

        let loadedReader = try XCTUnwrap(manager.loadOfflineReaderArticle(for: manager.items[0]))
        XCTAssertFalse(loadedReader.contentHTML.contains("<script"))
        XCTAssertFalse(loadedReader.contentHTML.contains("onclick"))
        XCTAssertTrue(loadedReader.contentHTML.contains("Ownership and borrowing"))

        // Search inside offline extracted plain text
        let textMatches = manager.filteredItems(searchText: "borrowing", filter: .offlineAvailable)
        XCTAssertEqual(textMatches.count, 1)

        // Collections: create, assign, and delete collection without deleting article
        let rustCol = try XCTUnwrap(manager.createCollection(name: "Systems Programming"))
        manager.assign(articleID: item.id, toCollection: rustCol.id)
        XCTAssertEqual(manager.filteredItems(searchText: "", collectionID: rustCol.id).count, 1)

        manager.deleteCollection(id: rustCol.id, deleteArticles: false)
        XCTAssertEqual(manager.items.count, 1)

        // Remove offline copy and verify storage cleanup
        manager.removeOfflineCopy(for: item.id)
        XCTAssertEqual(manager.items.first?.offlineStatus, .notSaved)
        XCTAssertEqual(manager.offlineStorageBytes(), 0)
    }
}
