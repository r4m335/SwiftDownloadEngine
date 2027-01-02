import Foundation

/// Snapshot-based undo/redo history for PDF editing sessions.
///
/// Stores immutable validated PDF `Data` snapshots rather than native PDFium
/// object pointers, eliminating use-after-free or stale-handle crashes across reloads.
public struct PDFEditHistory: Sendable {
    public struct Entry: Sendable, Equatable {
        public let label: String
        public let data: Data
        public let timestamp: Date

        public init(label: String, data: Data, timestamp: Date = Date()) {
            self.label = label
            self.data = data
            self.timestamp = timestamp
        }
    }

    public let maxEntries: Int
    public let maxTotalBytes: Int64
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    public init(maxEntries: Int = 25, maxTotalBytes: Int64 = 128 * 1024 * 1024) {
        self.maxEntries = max(1, maxEntries)
        self.maxTotalBytes = max(1024 * 1024, maxTotalBytes)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }
    public var nextUndoLabel: String? { undoStack.last?.label }
    public var nextRedoLabel: String? { redoStack.last?.label }

    public var totalBytes: Int64 {
        let undoBytes = undoStack.reduce(Int64(0)) { $0 + Int64($1.data.count) }
        let redoBytes = redoStack.reduce(Int64(0)) { $0 + Int64($1.data.count) }
        return undoBytes + redoBytes
    }

    /// Records the pre-edit snapshot onto the undo stack and clears redo history.
    public mutating func recordBeforeEdit(label: String, previousData: Data) {
        undoStack.append(Entry(label: label, data: previousData))
        redoStack.removeAll()
        trimIfNeeded()
    }

    /// Pops the latest undo snapshot, pushing `currentData` onto the redo stack.
    public mutating func undo(currentData: Data) -> Entry? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(Entry(label: previous.label, data: currentData))
        return previous
    }

    /// Pops the latest redo snapshot, pushing `currentData` onto the undo stack.
    public mutating func redo(currentData: Data) -> Entry? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(Entry(label: next.label, data: currentData))
        return next
    }

    public mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func trimIfNeeded() {
        while undoStack.count > maxEntries {
            undoStack.removeFirst()
        }
        while totalBytes > maxTotalBytes && undoStack.count > 1 {
            undoStack.removeFirst()
        }
    }
}
