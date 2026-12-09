import AppKit
import Foundation

/// Owns the clipboard history and all mutation rules.
/// Not UI — purely data. Thread-hopped via mainActor in the app.
final class ClipStore {

    static let shared = ClipStore()

    // MARK: - Configuration (persisted)
    struct Config: Codable {
        var maxItems: Int = 100
        var pinMaxItems: Int = 20
        /// 展示用文案，始终由 keyCode+modifiers 归一化生成，不要手改。
        var hotKey: String = HotKeySpec.default.display
        /// Carbon keycode（8 = C）
        var hotKeyCode: UInt32 = HotKeySpec.default.keyCode
        /// **Carbon** 修饰键掩码（⌥⌘ = 0x0800 | 0x0100）；不是 NSEvent 的掩码。
        var hotKeyModifiers: UInt32 = HotKeySpec.default.modifiers
        var persistToDisk: Bool = true
        var skipSecrets: Bool = true          // skip likely passwords
        /// 选完条目后把焦点还给原来的 App，方便直接 ⌘V 粘贴
        var restoreFocus: Bool = true

        init() {}

        // 手写解码：缺字段时用默认值，避免「配置里少一个键就整份配置被丢弃」。
        enum CodingKeys: String, CodingKey {
            case maxItems, pinMaxItems, hotKey, hotKeyCode, hotKeyModifiers
            case persistToDisk, skipSecrets, restoreFocus
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let fallback = Config()
            maxItems         = try c.decodeIfPresent(Int.self, forKey: .maxItems) ?? fallback.maxItems
            pinMaxItems      = try c.decodeIfPresent(Int.self, forKey: .pinMaxItems) ?? fallback.pinMaxItems
            hotKey           = try c.decodeIfPresent(String.self, forKey: .hotKey) ?? fallback.hotKey
            hotKeyCode       = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyCode) ?? fallback.hotKeyCode
            hotKeyModifiers  = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyModifiers) ?? fallback.hotKeyModifiers
            persistToDisk    = try c.decodeIfPresent(Bool.self, forKey: .persistToDisk) ?? fallback.persistToDisk
            skipSecrets      = try c.decodeIfPresent(Bool.self, forKey: .skipSecrets) ?? fallback.skipSecrets
            restoreFocus     = try c.decodeIfPresent(Bool.self, forKey: .restoreFocus) ?? fallback.restoreFocus
        }

        /// 把（可能被旧版本写坏的）快捷键取值纠正成合法 Carbon 组合。
        /// 返回 true 表示发生了修正，调用方可据此落盘。
        @discardableResult
        mutating func normalizeHotKey() -> Bool {
            let spec = HotKeySpec.resolve(keyCode: hotKeyCode, rawModifiers: hotKeyModifiers)
            let changed = spec.keyCode != hotKeyCode
                || spec.modifiers != hotKeyModifiers
                || hotKey != spec.display
            hotKeyCode = spec.keyCode
            hotKeyModifiers = spec.modifiers
            hotKey = spec.display
            return changed
        }

        /// 当前生效的快捷键组合（已归一化）。
        var hotKeySpec: HotKeySpec {
            HotKeySpec(keyCode: hotKeyCode, modifiers: hotKeyModifiers)
        }
    }

    private(set) var config: Config = .init()
    private(set) var items: [ClipItem] = []          // index 0 == newest
    private(set) var query: String = ""

    private var lastSeenFingerprint: String?          // for de-dup across writes
    private let diskURL: URL

    init() {
        let appDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appDir.appendingPathComponent("ClipHistory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        diskURL = dir.appendingPathComponent("history.json")
        loadConfig()
        loadItems()
    }

    // MARK: - Ingest

    private var lastCopyBack: Date?

    /// Pull whatever is currently on the system clipboard and record it.
    func ingest() {
        // Suppress re-ingesting a clipboard value we just wrote via copyBack(),
        // so the menu stays stable right after the user copies an item back.
        if let lb = lastCopyBack, Date().timeIntervalSince(lb) < 0.8 {
            lastSeenFingerprint = nil
            return
        }
        lastCopyBack = nil

        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != 0 else { return }

        var text: String? = nil
        if let s = pb.string(forType: .string), !s.isEmpty {
            text = s
        }

        var image: NSImage? = nil
        if let data = pb.data(forType: .tiff), let img = NSImage(data: data) {
            image = img
        }
        // Some apps (Finder, dragging a file) put the *file's raw bytes* on the
        // clipboard. Probe the common image data types and, as a fallback, any
        // registered data type whose contents are a known image container.
        if image == nil {
            for ptype in [NSPasteboard.PasteboardType("public.png"),
                         NSPasteboard.PasteboardType("public.jpeg"),
                         NSPasteboard.PasteboardType("com.apple.quicklook.thumbnail"),
                         NSPasteboard.PasteboardType("public.image")] {
                if let data = pb.data(forType: ptype), let img = NSImage(data: data) {
                    image = img
                    break
                }
            }
        }
        // Last resort: raw file bytes that snuck in as a string (binary mangled by
        // the string type). Re-encode and probe the magic bytes.
        if image == nil, let s = text {
            if let img = Self.imageFromPossibleRawBytes(s) {
                image = img
                text = nil            // the "text" was binary garbage; store as image
            }
        }

        // Nothing useful — ignore (e.g. a bare URL with no text, empty, or drag)
        if text == nil && image == nil { return }
        if let t = text, config.skipSecrets && looksLikeSecret(t) { return }

        let source = Self.currentApp()

        // Build the candidate item and derive its fingerprint the same way
        // stored items do, so de-dup keys match exactly.
        let candidate = ClipItem(id: UUID().uuidString, text: text, image: image,
                                 timestamp: Date(), sourceApp: source)
        let fp = candidate.fingerprint

        // De-dup: if identical to the newest, just refresh & bump to front.
        if let newest = items.first, newest.fingerprint == fp {
            let moved = items.removeFirst()
            moved.timestamp = Date()
            moved.sourceApp = source
            items.insert(moved, at: 0)
            lastSeenFingerprint = fp
            prunedIfNeeded()
            saveItems()
            return
        }

        // Content already exists somewhere lower in the list → drop the new copy,
        // move the existing one to the front and refresh its metadata. This keeps
        // the list free of duplicate entries.
        if let existingIdx = items.firstIndex(where: { $0.fingerprint == fp }) {
            let moved = items.remove(at: existingIdx)
            moved.timestamp = Date()
            moved.sourceApp = source
            items.insert(moved, at: 0)
            lastSeenFingerprint = fp
            prunedIfNeeded()
            saveItems()
            return
        }

        items.insert(candidate, at: 0)
        prunedIfNeeded()
        lastSeenFingerprint = fp
        saveItems()
    }

    /// Put a stored item back onto the system clipboard.
    @discardableResult
    func copyBack(_ item: ClipItem) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        var ok = false
        if let text = item.text {
            pb.setString(text, forType: .string)
            ok = true
        }
        if let image = item.image {
            if let tiff = image.tiffRepresentation {
                pb.setData(tiff, forType: .tiff)
            }
        }
        // Refresh its metadata in history and bump to newest
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx].timestamp = Date()
        }
        lastSeenFingerprint = item.fingerprint
        lastCopyBack = Date()
        return ok
    }

    func pin(_ item: ClipItem) {
        item.isPinned.toggle()
        if item.isPinned {
            movePinToFront(item)
        }
        saveItems()
    }

    func delete(_ item: ClipItem) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items.remove(at: idx)
        }
        saveItems()
    }

    func clearAll() {
        items.removeAll { !$0.isPinned }   // keep pinned
        saveItems()
    }

    func clearEverything() {
        items.removeAll()
        saveItems()
    }

    // MARK: - Query / search
    func setQuery(_ q: String) {
        query = q
    }

    func visibleItems() -> [ClipItem] {
        guard !query.isEmpty else { return items }
        let needle = query.lowercased()
        return items.filter { item in
            if let t = item.text, t.lowercased().contains(needle) { return true }
            if let s = item.sourceApp, s.lowercased().contains(needle) { return true }
            return false
        }
    }

    var pinnedItems: [ClipItem] { items.filter { $0.isPinned } }
    var unpinnedItems: [ClipItem] { items.filter { !$0.isPinned } }

    // MARK: - Helpers

    private func prunedIfNeeded() {
        let pinCount = pinnedItems.count
        let keepUnpinned = min(unpinnedItems.count, max(0, config.maxItems))
        let dropCount = max(0, unpinnedItems.count - keepUnpinned)
        if dropCount > 0 {
            // items are newest-first; drop the tail
            var dropped = 0
            var write = items.count - 1
            var result = [ClipItem]()
            result.reserveCapacity(items.count - dropCount)
            while write >= 0 {
                let it = items[write]
                if !it.isPinned && dropped < dropCount {
                    dropped += 1
                    write -= 1
                } else {
                    result.append(it); write -= 1
                }
            }
            items = result.reversed()
        }
        _ = pinCount
    }

    private func movePinToFront(_ item: ClipItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let it = items.remove(at: idx)
        it.isPinned = true
        items.insert(it, at: 0)
    }

    static func currentApp() -> String? {
        return NSWorkspace.shared.frontmostApplication?.localizedName
    }

    /// Decode an NSImage from a string that actually holds raw image bytes
    /// (PNG / JPEG / GIF / TIFF / WebP magic). Returns nil when the string is
    /// ordinary text, so it's a safe, cheap probe.
    static func imageFromPossibleRawBytes(_ s: String) -> NSImage? {
        let bytes = Array(s.utf8)
        guard bytes.count > 12 else { return nil }
        // PNG  89 50 4E 47
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return NSImage(data: Data(bytes))
        }
        // JPEG FF D8 FF
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return NSImage(data: Data(bytes))
        }
        // GIF  47 49 46 38
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return NSImage(data: Data(bytes))
        }
        // TIFF  49 49 2A 00 (little-endian) or 4D 4D 00 2A
        if bytes.count >= 4 && bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A {
            return NSImage(data: Data(bytes))
        }
        if bytes.count >= 4 && bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A {
            return NSImage(data: Data(bytes))
        }
        return nil
    }

    private func looksLikeSecret(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.hasPrefix("password") || lower.hasPrefix("passwd") { return true }
        if lower.contains("pass") && lower.contains("word") { return true }
        // single very short token is usually not a clipboard-worthy password, but be safe
        let tokens = s.split(whereSeparator: { $0 == "\n" || $0 == " " }).count
        if s.count >= 8 && tokens <= 1 && s.range(of: " ") == nil {
            // could be a long token; only skip if it has explicit key-ish words
            if lower.contains("key") || lower.contains("secret") || lower.contains("token") { return true }
        }
        return false
    }

    // MARK: - Persistence

    private func loadConfig() {
        let exists = FileManager.default.fileExists(atPath: configURL.path)
        if let data = try? Data(contentsOf: configURL),
           let decoded = try? JSONDecoder().decode(Config.self, from: data) {
            config = decoded
        }
        // 静默迁移历史配置：旧版本把 NSEvent 的修饰键掩码写进了配置，
        // 导致快捷键被注册成裸按键（打字输入 C 就会触发工具栏）。
        // 首次运行也落一份配置，方便用户直接改文件。
        if config.normalizeHotKey() || !exists {
            saveConfig()
        }
    }

    private var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ClipHistory/config.json")
    }

    func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: configURL)
        }
    }

    func updateConfig(_ mutate: (inout Config) -> Void) {
        mutate(&config)
        _ = config.normalizeHotKey()
        saveConfig()
    }

    private func loadItems() {
        guard config.persistToDisk else { return }
        guard let data = try? Data(contentsOf: diskURL) else { return }
        struct PItem: Codable {
            let id: String
            let text: String?
            let imageDataB64: String?
            let timestamp: Date
            let sourceApp: String?
            let isPinned: Bool
        }
        guard let arr = try? JSONDecoder().decode([PItem].self, from: data) else { return }
        items = arr.map { p in
            let img: NSImage? = p.imageDataB64.flatMap { b64 in
                if let raw = Data(base64Encoded: b64) {
                    return NSImage(data: raw)
                }
                return nil
            }
            return ClipItem(id: p.id, text: p.text, image: img,
                           timestamp: p.timestamp, sourceApp: p.sourceApp, isPinned: p.isPinned)
        }
    }

    private func saveItems() {
        guard config.persistToDisk else { return }
        struct PItem: Codable {
            let id: String
            let text: String?
            let imageDataB64: String?
            let timestamp: Date
            let sourceApp: String?
            let isPinned: Bool
        }
        let payload = items.map {
            let jpegB64 = $0.image.flatMap { ClipImage.jpegData($0)?.base64EncodedString() }
            return PItem(id: $0.id, text: $0.text, imageDataB64: jpegB64,
                         timestamp: $0.timestamp, sourceApp: $0.sourceApp,
                         isPinned: $0.isPinned)
        }
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: diskURL)
        }
    }
}
