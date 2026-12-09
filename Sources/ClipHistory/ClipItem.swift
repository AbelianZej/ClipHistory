import AppKit

/// A single entry in the clipboard history.
/// Stores both text and image representations so it can be copied back faithfully.
final class ClipItem: Identifiable {
    let id: String
    let text: String?
    let image: NSImage?
    var timestamp: Date
    var sourceApp: String?
    var isPinned: Bool = false

    init(id: String, text: String?, image: NSImage?, timestamp: Date, sourceApp: String?, isPinned: Bool = false) {
        self.id = id
        self.text = text
        self.image = image
        self.timestamp = timestamp
        self.sourceApp = sourceApp
        self.isPinned = isPinned
    }

    /// One-line human preview used in the menu.
    var preview: String {
        if let text = text, !text.isEmpty {
            var t = text
            if t.count > 40 { t = String(t.prefix(40)) + "…" }
            return t.replacingOccurrences(of: "\n", with: " ↵ ")
                .replacingOccurrences(of: "\t", with: " · ")
        }
        if image != nil { return "🖼️ \(imagePreviewString)" }
        return "(空)"
    }

    var previewWithSize: String {
        if image != nil { return "🖼️ \(imagePreviewString)" }
        return preview
    }

    var imagePreviewString: String {
        guard let img = image else { return "?" }
        return "\(Int(img.size.width)) × \(Int(img.size.height))px"
    }

    /// A stable key for de-duplication. Text items key on the exact string so
    /// different clips never merge; image items key on a byte-length + dimension
    /// hash (full byte-hash would require keeping raw data around).
    var fingerprint: String {
        if let text = text {
            return "text:\(text)"
        }
        if let image = image {
            var digest = 0
            if let tiff = image.tiffRepresentation {
                for byte in tiff {
                    digest = (digest &* 31 &+ Int(byte)) & 0x7fffffff
                }
            }
            return "img:\(Int(image.size.width)):\(Int(image.size.height)):\(digest)"
        }
        return "empty:\(timestamp.timeIntervalSince1970)"
    }
}
