//
//  ShelfStateViewModel.swift
//  boringNotch
//
//  Created by Alexander on 2025-10-09.

import Foundation
import AppKit

@MainActor
final class ShelfStateViewModel: ObservableObject {
    static let shared = ShelfStateViewModel()

    @Published private(set) var items: [ShelfItem] {
        didSet { lastSaveSucceeded = persistence.save(items) }
    }

    @Published var isLoading: Bool = false
    @Published private(set) var clipboardCaptureResult: ClipboardCaptureResult?

    private let persistence: ShelfPersistenceService
    private var lastSaveSucceeded = true
    private var clipboardFeedbackTask: Task<Void, Never>?

    var isEmpty: Bool { items.isEmpty }

    // Queue for deferred bookmark updates to avoid publishing during view updates
    private var pendingBookmarkUpdates: [ShelfItem.ID: Data] = [:]
    private var updateTask: Task<Void, Never>?

    init(persistence: ShelfPersistenceService = .shared) {
        self.persistence = persistence
        items = persistence.load()
    }

    deinit {
        clipboardFeedbackTask?.cancel()
    }

    @discardableResult
    func captureClipboard(from pasteboard: NSPasteboard = .general) -> ClipboardCaptureResult {
        let result: ClipboardCaptureResult
        do {
            let item = try ShelfClipboardReader.read(from: pasteboard)
            let alreadyPresent = items.contains { $0.identityKey == item.identityKey }
            add([item])
            result = lastSaveSucceeded ? (alreadyPresent ? .alreadyPresent : .saved) : .saveFailed
        } catch ShelfClipboardReader.ReadError.protectedContent {
            result = .protectedContent
        } catch {
            result = .unsupported
        }
        clipboardFeedbackTask?.cancel()
        clipboardCaptureResult = result
        clipboardFeedbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
                self?.clipboardCaptureResult = nil
            } catch { }
        }
        return result
    }


    func add(_ newItems: [ShelfItem]) {
        guard !newItems.isEmpty else { return }
        var merged = items
        // Deduplicate by identityKey while preserving order (existing first)
        var seen: Set<String> = Set(merged.map { $0.identityKey })
        for it in newItems {
            let key = it.identityKey
            if !seen.contains(key) {
                merged.append(it)
                seen.insert(key)
            }
        }
        items = merged
    }

    func remove(_ item: ShelfItem) {
        item.cleanupStoredData()
        items.removeAll { $0.id == item.id }
    }

    func updateBookmark(for item: ShelfItem, bookmark: Data) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if case .file = items[idx].kind {
            items[idx].kind = .file(bookmark: bookmark)
        }
    }

    private func scheduleDeferredBookmarkUpdate(for item: ShelfItem, bookmark: Data) {
        pendingBookmarkUpdates[item.id] = bookmark
        
        // Cancel existing task and schedule a new one
        updateTask?.cancel()
        updateTask = Task { @MainActor [weak self] in
            await Task.yield()
            
            guard let self = self else { return }
            
            for (itemID, bookmarkData) in self.pendingBookmarkUpdates {
                if let idx = self.items.firstIndex(where: { $0.id == itemID }),
                   case .file = self.items[idx].kind {
                    self.items[idx].kind = .file(bookmark: bookmarkData)
                }
            }
            
            self.pendingBookmarkUpdates.removeAll()
        }
    }


    func load(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }
        isLoading = true
        Task { [weak self] in
            let dropped = await ShelfDropService.items(from: providers)
            await MainActor.run {
                self?.add(dropped)
                self?.isLoading = false
            }
        }
    }

    func cleanupInvalidItems() async {
        var invalid: [ShelfItem] = []
        for item in items {
            guard !Task.isCancelled else { return }
            if case .file(let data) = item.kind, !(await Bookmark(data: data).validate()) {
                invalid.append(item)
            }
        }
        guard !Task.isCancelled, !invalid.isEmpty else { return }
        // Remove only entries that are still unchanged after validation suspended.
        items.removeAll { item in
            guard invalid.contains(item) else { return false }
            item.cleanupStoredData()
            return true
        }
    }


    func resolveFileURL(for item: ShelfItem) -> URL? {
        guard case .file(let bookmarkData) = item.kind else { return nil }
        let bookmark = Bookmark(data: bookmarkData)
        let result = bookmark.resolve()
        if let refreshed = result.refreshedData, refreshed != bookmarkData {
            NSLog("Bookmark for \(item) stale; refreshing")
            scheduleDeferredBookmarkUpdate(for: item, bookmark: refreshed)
        }
        return result.url
    }

    func resolveAndUpdateBookmark(for item: ShelfItem) -> URL? {
        guard case .file(let bookmarkData) = item.kind else { return nil }
        let bookmark = Bookmark(data: bookmarkData)
        let result = bookmark.resolve()
        if let refreshed = result.refreshedData, refreshed != bookmarkData {
            NSLog("Bookmark for \(item) stale; refreshing")
            updateBookmark(for: item, bookmark: refreshed)
        }
        return result.url
    }

    func resolveFileURLs(for items: [ShelfItem]) -> [URL] {
        var urls: [URL] = []
        for it in items {
            if let u = resolveFileURL(for: it) { urls.append(u) }
        }
        return urls
    }
}
