import Foundation
import AppKit
import Darwin

/// Command-line interface so the tool can be driven/inspected from a terminal:
///   ClipHistory list          – print the history (newest first)
///   ClipHistory show N        – show item N as JSON
///   ClipHistory copy N        – copy item N back to the system clipboard
///   ClipHistory pin N         – toggle pin on item N
///   ClipHistory del N         – delete item N
///   ClipHistory clear         – clear all unpinned items
///   ClipHistory status        – running state + config
///   ClipHistory tail [n]      – live-follow new items (Ctrl-C to stop)
///   ClipHistory stop          – ask the running GUI instance to quit
///
/// The GUI instance owns the poller; the CLI talks to it over a Unix-domain
/// socket for state-mutating actions, and reads the same JSON file for listing.
enum CLI {

    static func run(_ argv: [String]) -> Int32 {
        let args = argv
        guard args.count >= 1 else { usage(); return 1 }
        switch args[0] {
        case "list":    return list(showImages: args.count > 1 && args[1] == "--json")
        case "show":    guard args.count > 1, let n = Int(args[1]) else { usage(); return 1 }
                          return show(n)
        case "copy":    guard args.count > 1, let n = Int(args[1]) else { usage(); return 1 }
                          return sendCommand("copy", n: n)
        case "pin":     guard args.count > 1, let n = Int(args[1]) else { usage(); return 1 }
                          return sendCommand("pin", n: n)
        case "del":     guard args.count > 1, let n = Int(args[1]) else { usage(); return 1 }
                          return sendCommand("del", n: n)
        case "clear":   return sendCommand("clear", n: 0)
        case "hotkey":
            let spec = args.dropFirst().joined(separator: " ")
                          .trimmingCharacters(in: .whitespacesAndNewlines)
            return hotkey(spec)
        case "status":  return status()
        case "tail":
            let limit = args.count > 1 ? Int(args[1]) ?? -1 : -1
            return tail(limit)
        case "stop":    return sendCommand("stop", n: 0)
        default:        usage(); return 1
        }
    }

    // MARK: Read-only (safe even if the GUI isn't running)
    private static func itemsURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ClipHistory/history.json")
    }
    private static func configURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ClipHistory/config.json")
    }

    struct RawItem: Decodable {
        let id: String
        let text: String?
        let imageDataB64: String?
        let timestamp: Date
        let sourceApp: String?
        let isPinned: Bool
    }

    private static func loadItems() -> [RawItem] {
        guard let data = try? Data(contentsOf: itemsURL()) else { return [] }
        return (try? JSONDecoder().decode([RawItem].self, from: data)) ?? []
    }

    private static func list(showImages: Bool) -> Int32 {
        let items = loadItems()
        if items.isEmpty { print("（历史为空）"); return 0 }
        if showImages {
            let obj: [[String: Any]] = items.enumerated().map { i, it in
                ["index": i, "text": (it.text as Any?) ?? NSNull(),
                 "has_image": it.imageDataB64 != nil,
                 "source": (it.sourceApp as Any?) ?? NSNull(),
                 "pinned": it.isPinned, "ts": it.timestamp.timeIntervalSince1970]
            }
            if let d = try? JSONSerialization.data(withJSONObject: obj, options: .prettyPrinted) {
                print(String(data: d, encoding: .utf8) ?? "")
            }
            return 0
        }
        print("共 \(items.count) 条（0 = 最新）\n")
        for (i, it) in items.enumerated() {
            let preview = (it.text ?? "[image]").prefix(60)
                .replacingOccurrences(of: "\n", with: " ↵ ")
            let pin = it.isPinned ? "★" : " "
            let ts = it.timestamp.formatted(.relative(presentation: .named))
            let src = it.sourceApp.map { " · \($0)" } ?? ""
            print("\(i == 0 ? pin : " ") \(i). \(preview)… \(ts)\(src)")
        }
        return 0
    }

    private static func show(_ n: Int) -> Int32 {
        let items = loadItems()
        guard n >= 0 && n < items.count else { print("索引 \(n) 越界（共 \(items.count) 条）"); return 1 }
        let it = items[n]
        print("index   : \(n)")
        print("pinned  : \(it.isPinned)")
        print("source  : \(it.sourceApp ?? "?")")
        print("ts      : \(it.timestamp)")
        print("text    : \(it.text ?? "<nil>")")
        print("image   : \(it.imageDataB64 != nil ? "yes (\(it.imageDataB64!.count / 2) bytes b64)" : "no")")
        return 0
    }

    private static func status() -> Int32 {
        let running = isGUIRunning()
        print("GUI 进程: \(running ? "running" : "not running")")
        if let cfgData = try? Data(contentsOf: configURL()),
           let cfg = try? JSONSerialization.jsonObject(with: cfgData) {
            print("配置:\(String(data: try! JSONSerialization.data(withJSONObject: cfg, options: .prettyPrinted), encoding: .utf8) ?? "")")
        } else {
            print("配置: (default) maxItems=100 hotKey=\(HotKeySpec.default.display)")
        }
        print("有效快捷键: \(configHotKey().display)")
        print("历史条数: \(loadItems().count)")
        return 0
    }

    // MARK: - 快捷键配置

    /// `hotkey`        查看当前快捷键（GUI 在跑就问 GUI，否则读配置）
    /// `hotkey ⌥⌘V`    改快捷键（GUI 在跑则即时生效）
    private static func hotkey(_ spec: String) -> Int32 {
        if spec.isEmpty {
            if let reply = sendRaw("hotkey") {
                print(reply)
                return reply.hasPrefix("ok") ? 0 : 3
            }
            print("当前快捷键: \(configHotKey().display)（GUI 未运行，取自配置）")
            return 0
        }

        guard let parsed = HotKeySpec(spec: spec) else {
            print("错误：无法识别 '\(spec)'。示例：⌥⌘C / ctrl+option+v / ⌃⇧F5")
            return 1
        }
        if let problem = parsed.validationError {
            print("错误：\(problem)")
            return 1
        }

        if let reply = sendRaw("hotkey \(parsed.display)") {
            print(reply)
            return reply.hasPrefix("ok") ? 0 : 3
        }

        // GUI 没开：直接写配置，下次启动生效。
        let store = ClipStore()
        store.updateConfig { c in
            c.hotKeyCode = parsed.keyCode
            c.hotKeyModifiers = parsed.modifiers
            c.hotKey = parsed.display
        }
        print("已保存 \(parsed.display)（GUI 未运行，下次启动生效）")
        return 0
    }

    private static func configHotKey() -> HotKeySpec {
        guard let data = try? Data(contentsOf: configURL()),
              let cfg = try? JSONDecoder().decode(ClipStore.Config.self, from: data) else {
            return HotKeySpec.default
        }
        return HotKeySpec.resolve(keyCode: cfg.hotKeyCode, rawModifiers: cfg.hotKeyModifiers)
    }

    /// 发一条原始命令；GUI 未运行时返回 nil。
    private static func sendRaw(_ message: String) -> String? {
        let sockURL = socketPath()
        guard FileManager.default.fileExists(atPath: sockURL) else { return nil }
        var data = Data(message.utf8)
        data.append(0x0A)
        let conn = ConnectUDS(sockURL)
        defer { conn.close() }
        guard conn.writeAll(data), let r = conn.readLine() else { return nil }
        return String(data: r, encoding: .utf8) ?? ""
    }

    private static func isGUIRunning() -> Bool {
        // 只看 socket 文件不够：进程被杀后文件会残留（stale），必须真连一次。
        return sendRaw("ping") != nil
    }

    // MARK: Mutating (talking to the live GUI instance via UDS)
    private static func socketPath() -> String {
        let tmp = NSTemporaryDirectory()
        return "\(tmp)cliphistory-ctl.sock"
    }

    private static func sendCommand(_ cmd: String, n: Int) -> Int32 {
        let sockURL = socketPath()
        guard FileManager.default.fileExists(atPath: sockURL) else {
            print("错误：GUI 未运行，无法执行 '\(cmd)'。先 open ClipHistory.app 启动。")
            return 2
        }
        // Server expects "cmd" or "cmd N".
        let wantsIndex = ["copy", "pin", "del"].contains(cmd)
        let msg = wantsIndex ? "\(cmd) \(n)" : cmd
        var data = Data(msg.utf8)
        data.append(0x0A)

        let conn = ConnectUDS(sockURL)
        defer { conn.close() }
        guard conn.writeAll(data) else { print("无法连接 GUI 控制端点"); return 2 }
        if let r = conn.readLine() {
            let text = String(data: r, encoding: .utf8) ?? ""
            print(text)
            return text.hasPrefix("ok") ? 0 : 3
        }
        print("(GUI 无响应)")
        return 3
    }

    private static func tail(_ limit: Int) -> Int32 {
        print("跟踪新条目…（Ctrl-C 停止）")
        var seen = Set(loadItems().compactMap { $0.id })
        var emitted = 0
        Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { _ in
            let items = loadItems()
            let fresh = items.filter { !seen.contains($0.id) }
            for it in fresh {
                print("  + \(it.text ?? "[image]")  (\(it.sourceApp ?? "?"))")
                seen.insert(it.id)
                emitted += 1
            }
            if limit >= 0 && emitted >= limit {
                print("已收到 \(limit) 条新条目，停止。")
                exit(0)
            }
        }
        RunLoop.main.run()
        return 0
    }

    private static func usage() {
        print("用法: ClipHistory <cmd> [arg]\n" +
              "  list [--json]   列出历史\n" +
              "  show N          查看详情\n" +
              "  copy N          把第 N 条放回剪贴板\n" +
              "  pin N           固定/取消固定第 N 条\n" +
              "  del N           删除第 N 条\n" +
              "  clear          清空未固定项\n" +
              "  hotkey [组合]  查看/设置全局快捷键（如 ⌥⌘C、ctrl+option+v）\n" +
              "  status         查看状态与配置\n" +
              "  tail [n]       实时跟踪新条目\n" +
              "  stop           让 GUI 退出")
    }
}

/// Minimal Unix-domain stream socket client.
final class ConnectUDS {
    private var fd: Int32 = -1
    init(_ path: String) {
        fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        path.withCString { cstr in
            let len = min(strlen(cstr), 107)
            withUnsafeMutableBytes(of: &addr.sun_path) { dst in
                _ = memcpy(dst.baseAddress, cstr, len)
            }
        }
        let addrSize = socklen_t(MemoryLayout<sockaddr_un>.stride)
        let s = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                Darwin.connect(fd, sp, addrSize)
            }
        }
        if s != 0 { fd = -1 }
        if fd >= 0 {
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
    }
    deinit { close() }
    func close() { if fd >= 0 { Darwin.close(fd); fd = -1 } }
    func writeAll(_ data: Data) -> Bool {
        guard fd >= 0 else { return false }
        var off = 0
        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let base = buf.baseAddress else { return true }
            while off < buf.count {
                let remaining = buf.count - off
                let w = Darwin.write(fd, base.advanced(by: off), remaining)
                if w <= 0 { return false }
                off += w
            }
            return true
        }
    }
    func readLine() -> Data? {
        guard fd >= 0 else { return nil }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let r = Darwin.read(fd, &buf, buf.count)
            if r <= 0 { break }
            out.append(contentsOf: buf[0..<r])
            if out.contains(0x0A) { break }
        }
        if let nl = out.firstIndex(of: 0x0A) {
            out = out.subdata(in: out.startIndex..<nl)
        }
        return out.isEmpty ? nil : out
    }
}
