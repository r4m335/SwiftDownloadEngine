import XCTest
@testable import DownloadEngineKit

final class DirectoryEntrySortingTests: XCTestCase {
    func testRecentDirectoryEntriesExcludeOldAndUndatedFilesAndSortNewestFirst() {
        let root = URL(fileURLWithPath: "/tmp/RecentDirectoryEntriesTests", isDirectory: true)
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let newest = makeEntry(root: root, name: "newest.pdf", parent: nil, date: cutoff.addingTimeInterval(30))
        let atCutoff = makeEntry(root: root, name: "cutoff.pdf", parent: nil, date: cutoff)
        let old = makeEntry(root: root, name: "old.pdf", parent: nil, date: cutoff.addingTimeInterval(-1))
        let undated = makeEntry(root: root, name: "undated.pdf", parent: nil, date: nil)

        let recent = DownloadsDirectoryManager.recentDirectoryEntries(
            [atCutoff, old, undated, newest],
            since: cutoff
        )

        XCTAssertEqual(recent.map(\.id), [newest.id, atCutoff.id])
    }

    func testEqualSortValuesUseDeterministicTieBreakersAndKeepFoldersFirst() {
        let root = URL(fileURLWithPath: "/tmp/DirectoryEntrySortingTests", isDirectory: true)
        let date = Date(timeIntervalSince1970: 1_000)
        let folder = DownloadsDirectoryManager.DirectoryEntry(
            url: root.appendingPathComponent("ZFolder", isDirectory: true),
            name: "ZFolder",
            isDirectory: true,
            sizeBytes: 0,
            modificationDate: date,
            category: .others
        )
        let files = [
            makeEntry(root: root, name: "same.pdf", parent: "z", date: date),
            makeEntry(root: root, name: "beta.pdf", parent: nil, date: date),
            makeEntry(root: root, name: "same.pdf", parent: "a", date: date),
            makeEntry(root: root, name: "Alpha.pdf", parent: nil, date: date)
        ]
        let entries = [files[0], folder, files[1], files[2], files[3]]
        let ascendingIDs = [
            folder.id,
            files[3].id,
            files[1].id,
            files[2].id,
            files[0].id
        ]
        let descendingIDs = [
            folder.id,
            files[0].id,
            files[2].id,
            files[1].id,
            files[3].id
        ]

        for mode in DownloadsDirectoryManager.DirectoryEntrySortMode.allCases {
            XCTAssertEqual(
                DownloadsDirectoryManager.sortDirectoryEntries(entries, mode: mode, ascending: true).map(\.id),
                ascendingIDs
            )
            XCTAssertEqual(
                DownloadsDirectoryManager.sortDirectoryEntries(entries, mode: mode, ascending: false).map(\.id),
                descendingIDs
            )
        }
    }

    private func makeEntry(
        root: URL,
        name: String,
        parent: String?,
        date: Date?
    ) -> DownloadsDirectoryManager.DirectoryEntry {
        let parentURL = parent.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
        let url = parentURL.appendingPathComponent(name)
        return DownloadsDirectoryManager.DirectoryEntry(
            url: url,
            name: name,
            isDirectory: false,
            sizeBytes: 64,
            modificationDate: date,
            category: .documents
        )
    }
}
