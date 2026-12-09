import AppKit
import XCTest

final class ShelfClipboardTests: XCTestCase {
    @MainActor
    private func withShelf(_ body: (ShelfStateViewModel, NSPasteboard, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("items.json")
        let board = NSPasteboard(name: .init("ShelfClipboardTests." + UUID().uuidString))
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        try body(ShelfStateViewModel(persistence: ShelfPersistenceService(fileURL: file)), board, file)
    }

    @MainActor
    func testExactMultilineTextPersistsAndCopiesWithoutTrimming() throws {
        try withShelf { shelf, board, file in
            let text = "  first line\nsecond line\t  "
            board.setString(text, forType: .string)
            XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
            XCTAssertEqual(shelf.items.first?.kind, .text(string: text))
            XCTAssertEqual(shelf.items.first?.clipboardText, text)
            let restored = ShelfStateViewModel(persistence: ShelfPersistenceService(fileURL: file))
            XCTAssertEqual(restored.items, shelf.items)
            restored.remove(try XCTUnwrap(restored.items.first))
            XCTAssertTrue(ShelfPersistenceService(fileURL: file).load().isEmpty)
        }
    }

    @MainActor
    func testCompleteWebAddressesBecomeLinksAndCopyWithScheme() throws {
        for value in ["https://example.com/path?q=1#section", "http://example.com", "HTTPS://example.com/path"] {
            try withShelf { shelf, board, _ in
                board.setString(" \n" + value + "\t", forType: .string)
                XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
                XCTAssertEqual(shelf.items.first?.kind, .link(url: try XCTUnwrap(URL(string: value))))
                XCTAssertEqual(shelf.items.first?.clipboardText, value)
            }
        }
    }

    @MainActor
    func testURLRepresentationCanBeCapturedWithoutPlainText() throws {
        try withShelf { shelf, board, _ in
            board.setString("https://example.com/native", forType: .URL)
            XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
            XCTAssertEqual(shelf.items.first?.clipboardText, "https://example.com/native")
        }
    }

    @MainActor
    func testEmbeddedMultipleAndNonWebLinksRemainExactText() throws {
        for text in ["Read https://example.com next", "https://example.com\nhttps://other.example", "https://example.com/two words", "mailto:hello@example.com", "file:///tmp/example.txt", "www.example.com", "https://"] {
            try withShelf { shelf, board, _ in
                board.setString(text, forType: .string)
                XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
                XCTAssertEqual(shelf.items.first?.kind, .text(string: text))
            }
        }
    }

    @MainActor
    func testEmptyAndWhitespaceClipboardDoNotAddEntries() throws {
        try withShelf { shelf, board, _ in
            XCTAssertEqual(shelf.captureClipboard(from: board), .unsupported)
            board.setString(" \n\t ", forType: .string)
            XCTAssertEqual(shelf.captureClipboard(from: board), .unsupported)
            XCTAssertTrue(shelf.items.isEmpty)
        }
    }

    @MainActor
    func testConcealedClipboardIsRejectedBeforeTextFallback() throws {
        try withShelf { shelf, board, file in
            board.setString("private test content", forType: .string)
            board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            XCTAssertEqual(shelf.captureClipboard(from: board), .protectedContent)
            XCTAssertTrue(shelf.items.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    @MainActor
    func testFilesAndImagesAreRejectedEvenWithStringRepresentations() throws {
        for type in [NSPasteboard.PasteboardType.fileURL, .png, .tiff, .init("public.jpeg"), .init("NSFilenamesPboardType")] {
            try withShelf { shelf, board, _ in
                board.setString("test content", forType: .string)
                board.setData(Data(), forType: type)
                XCTAssertEqual(shelf.captureClipboard(from: board), .unsupported)
                XCTAssertTrue(shelf.items.isEmpty)
            }
        }
    }

    @MainActor
    func testCaptureKeepsExistingOrderAndDeduplicatesExactContent() throws {
        try withShelf { shelf, board, _ in
            shelf.add([ShelfItem(kind: .text(string: "existing"))])
            board.setString("new text", forType: .string)
            XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
            let original = shelf.items
            XCTAssertEqual(shelf.captureClipboard(from: board), .alreadyPresent)
            XCTAssertEqual(shelf.items, original)
            XCTAssertEqual(shelf.items.map(\.clipboardText), ["existing", "new text"])
            board.clearContents()
            board.setString(" new text ", forType: .string)
            XCTAssertEqual(shelf.captureClipboard(from: board), .saved)
            XCTAssertEqual(shelf.items.count, 3)
        }
    }

    @MainActor
    func testWriteFailureKeepsContentAndDuplicateCaptureRetriesSaving() throws {
        try withShelf { shelf, board, file in
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            board.setString("retry me", forType: .string)
            XCTAssertEqual(shelf.captureClipboard(from: board), .saveFailed)
            XCTAssertEqual(shelf.items.first?.clipboardText, "retry me")
            try FileManager.default.removeItem(at: file)
            XCTAssertEqual(shelf.captureClipboard(from: board), .alreadyPresent)
            XCTAssertEqual(shelf.items.count, 1)
            XCTAssertEqual(ShelfPersistenceService(fileURL: file).load(), shelf.items)
        }
    }

    @MainActor
    func testCleanupPreservesConcurrentCaptureAndRemoval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let shelf = ShelfStateViewModel(persistence: ShelfPersistenceService(fileURL: directory.appendingPathComponent("items.json")))
        var files: [ShelfItem] = []
        for index in 0..<12 {
            let url = directory.appendingPathComponent("test-\(index).txt")
            try Data("test".utf8).write(to: url)
            files.append(ShelfItem(kind: .file(bookmark: try Bookmark(url: url).data)))
        }
        let removed = ShelfItem(kind: .text(string: "remove me"))
        shelf.add(files + [removed])
        board.setString("keep new capture", forType: .string)

        let cleanup = Task { @MainActor in await shelf.cleanupInvalidItems() }
        let capture = Task { @MainActor in
            shelf.remove(removed)
            return shelf.captureClipboard(from: board)
        }
        await cleanup.value
        let result = await capture.value
        XCTAssertEqual(result, .saved)
        XCTAssertTrue(shelf.items.contains { $0.clipboardText == "keep new capture" })
        XCTAssertFalse(shelf.items.contains { $0.id == removed.id })
        XCTAssertEqual(ShelfPersistenceService(fileURL: directory.appendingPathComponent("items.json")).load(), shelf.items)
    }

    @MainActor
    func testCleanupRemovesInvalidFilesButKeepsTextsAndLinks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("items.json")
        let shelf = ShelfStateViewModel(persistence: ShelfPersistenceService(fileURL: file))
        let text = ShelfItem(kind: .text(string: "keep text"))
        let link = ShelfItem(kind: .link(url: URL(string: "https://example.com")!))
        shelf.add([ShelfItem(kind: .file(bookmark: Data())), text, link])

        await shelf.cleanupInvalidItems()

        XCTAssertEqual(shelf.items, [text, link])
        XCTAssertEqual(ShelfPersistenceService(fileURL: file).load(), [text, link])
    }

    @MainActor
    func testNewFeedbackIsNotClearedByPreviousCapture() async throws {
        var model: ShelfStateViewModel!
        try withShelf { shelf, board, _ in
            model = shelf
            board.setString("test", forType: .string)
            shelf.captureClipboard(from: board)
        }
        try await Task.sleep(for: .seconds(1.6))
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        XCTAssertEqual(model.captureClipboard(from: board), .unsupported)
        try await Task.sleep(for: .seconds(1.6))
        XCTAssertEqual(model.clipboardCaptureResult, .unsupported)
        try await Task.sleep(for: .seconds(1.6))
        XCTAssertNil(model.clipboardCaptureResult)
    }
}
