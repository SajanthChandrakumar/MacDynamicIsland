import AppKit
import UniformTypeIdentifiers

enum ClipboardCaptureResult: Equatable {
    case saved, alreadyPresent, unsupported, protectedContent, saveFailed

    var message: String {
        switch self {
        case .saved: return String(localized: "Added to Shelf")
        case .alreadyPresent: return String(localized: "Already in Shelf")
        case .unsupported: return String(localized: "Copy text or a web link first")
        case .protectedContent: return String(localized: "This clipboard content is marked private")
        case .saveFailed: return String(localized: "Could not save. Try adding the clipboard again.")
        }
    }
}

enum ShelfClipboardReader {
    enum ReadError: Error { case unsupported, protectedContent }

    @MainActor
    static func read(from pasteboard: NSPasteboard) throws -> ShelfItem {
        let types = pasteboard.types ?? []
        guard !types.contains(.init("org.nspasteboard.ConcealedType")) else {
            throw ReadError.protectedContent
        }
        guard !types.contains(where: { type in
            type == .fileURL || type.rawValue == "NSFilenamesPboardType"
                || UTType(type.rawValue)?.conforms(to: .image) == true
        }) else {
            throw ReadError.unsupported
        }
        guard let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL) else {
            throw ReadError.unsupported
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ReadError.unsupported }

        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty {
            return ShelfItem(kind: .link(url: url))
        }
        return ShelfItem(kind: .text(string: text))
    }
}
