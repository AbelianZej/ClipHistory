import AppKit
import Carbon
import Darwin

final class AppController: NSObject, NSMenuDelegate {

    let statusItem: NSStatusItem
    let store = ClipStore.shared
    let hotKey = GlobalHotKey.sharedInstance
    var menu: NSMenu
    var poller: Timer?
    var ctlSocket: Int32 = -1
    /// 全局快捷键的当前状态（给菜单/CLI 展示用）
    private(set) var hotKeyStatus: String = "未注册"
    /// 唤起菜单前的前台 App，选完条目后把焦点还回去
    private var returnApp: NSRunningApplication?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu()
        super.init()

        if let button = statusItem.button {
            button.title = "📋"
            button.image = nil
            button.toolTip = "ClipHistory"
        }
        buildMenu()
        startPolling()
        installHotKey()
        trackFrontmostApp()
        startControlSocket()
        updateButton()
    }

    // MARK: - Polling
    func startPolling() {
        // Touch the current change count so we don't re-record pre-existing clipboard.
        _ = NSPasteboard.general.changeCount
        let t = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.store.ingest()
            self.updateButton()
        }
        RunLoop.main.add(t, forMode: .common)
        poller = t
    }

    // MARK: - Menu
    func buildMenu() {
        menu.delegate = self
        statusItem.menu = menu
        populateMenu()
    }

    func populateMenu() {
        menu.removeAllItems()

        // Search entry (toggles query; empty clears)
        let searchTitle = store.query.isEmpty ? "🔍 搜索历史…" : "🔍 搜索: \(store.query)"
        let searchItem = NSMenuItem(title: searchTitle, action: #selector(openSearchPanel), keyEquivalent: "")
        searchItem.target = self
        menu.addItem(searchItem)

        // Clear pinned
        let clearItem = NSMenuItem(title: "🧹 清除未固定项", action: #selector(clearUnpinned), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)
        menu.addItem(.separator())

        // Pinned section
        let pinned = store.pinnedItems
        if !pinned.isEmpty {
            let head = NSMenuItem(title: "★ 已固定 (\(pinned.count))", action: nil, keyEquivalent: "")
            head.isEnabled = false
            menu.addItem(head)
            for it in pinned { menu.addItem(makeItem(it)) }
            menu.addItem(.separator())
        }

        // Regular history (searched or full)
        let visible = store.visibleItems()
        let toShow = visible.isEmpty ? [] : Array(visible.prefix(30))
        if toShow.isEmpty {
            let empty = NSMenuItem(title: store.query.isEmpty ? "（历史为空）" : "（无匹配结果）",
                                   action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for it in toShow { menu.addItem(makeItem(it)) }
        }

        menu.addItem(.separator())
        let hotKeyItem = NSMenuItem(title: "⌨ 快捷键: \(hotKeyLabel)（点击修改）",
                                    action: #selector(changeHotKey), keyEquivalent: "")
        hotKeyItem.target = self
        menu.addItem(hotKeyItem)
        let quit = NSMenuItem(title: "退出 ClipHistory (⌘Q)", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    /// 菜单里展示的快捷键文案：优先展示真正注册成功的那一个。
    var hotKeyLabel: String {
        if let current = hotKey.current {
            return current.display
        }
        return "\(store.config.hotKey)（未生效: \(hotKeyStatus)）"
    }

    private func makeItem(_ item: ClipItem) -> NSMenuItem {
        let mi = NSMenuItem(title: "", action: #selector(copyBack(_:)), keyEquivalent: "")
        mi.target = self

        let pin = item.isPinned ? "★" : " "
        let timeStr = Self.relativeTime(item.timestamp)
        let src = item.sourceApp.map { " · \($0)" } ?? ""
        let oneLine = item.previewWithSize.replacingOccurrences(of: "\n", with: " ")
        let previewPart = oneLine.count > 24 ? String(oneLine.prefix(24)) + "…" : oneLine
        mi.title = "\(pin) \(previewPart)\n⏱ \(timeStr)\(src)"

        if let img = ClipImage.makeImage(for: item) {
            mi.image = img
        }
        mi.representedObject = item

        // Action submenu: pin / delete
        let sub = NSMenu()
        let pinItem = NSMenuItem(title: item.isPinned ? "取消固定" : "📌 固定到顶",
                                 action: #selector(togglePin(_:)), keyEquivalent: "")
        pinItem.target = self
        sub.addItem(pinItem)
        let delItem = NSMenuItem(title: "🗑 删除", action: #selector(deleteItem(_:)), keyEquivalent: "")
        delItem.target = self
        sub.addItem(delItem)
        mi.submenu = sub
        return mi
    }

    // MARK: - Item actions
    @objc func copyBack(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipItem else { return }
        store.copyBack(item)
        updateButton()
        restoreFocusIfNeeded()
    }

    /// 选完条目后把焦点还给唤起菜单前的 App，方便直接 ⌘V 粘贴。
    private func restoreFocusIfNeeded() {
        guard store.config.restoreFocus,
              let target = returnApp,
              !target.isTerminated,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if #available(macOS 14.0, *) {
                target.activate()
            } else {
                target.activate(options: [.activateIgnoringOtherApps])
            }
        }
    }

    @objc func togglePin(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipItem else { return }
        store.pin(item)
        populateMenu()
    }

    @objc func deleteItem(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipItem else { return }
        store.delete(item)
        populateMenu()
    }

    @objc func clearUnpinned() {
        store.clearAll()
        populateMenu()
    }

    @objc func openSearchPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "搜索历史"
        alert.informativeText = "输入关键词；留空以清除搜索"
        let input = NSSearchField(frame: NSRect(x: 0, y: 0, width: 280, height: 28))
        input.stringValue = store.query
        alert.accessoryView = input
        alert.addButton(withTitle: "搜索")
        alert.addButton(withTitle: "取消")
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            store.setQuery(input.stringValue)
            populateMenu()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }

    // MARK: - Control socket (for the CLI)
    func startControlSocket() {
        let path = ctlPath()
        try? FileManager.default.removeItem(atPath: path)
        ctlSocket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard ctlSocket >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        path.withCString { cstr in
            let len = min(strlen(cstr), 107)
            withUnsafeMutableBytes(of: &addr.sun_path) { dst in
                _ = memcpy(dst.baseAddress, cstr, len)
            }
        }
        let addrSize = socklen_t(MemoryLayout<sockaddr_un>.stride)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                Darwin.bind(ctlSocket, sp, addrSize)
            }
        }
        if bound != 0 { Darwin.close(ctlSocket); ctlSocket = -1; return }
        guard Darwin.listen(ctlSocket, 4) == 0 else { Darwin.close(ctlSocket); ctlSocket = -1; return }
        DispatchQueue.global().async { [weak self] in self?.acceptLoop() }
    }

    private func ctlPath() -> String { "\(NSTemporaryDirectory())cliphistory-ctl.sock" }

    private func acceptLoop() {
        while ctlSocket >= 0 {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.stride)
            let client = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                    Darwin.accept(ctlSocket, sp, &len)
                }
            }
            if client < 0 { if Darwin.errno == EINTR { continue }; break }
            handleControl(client)
            Darwin.close(client)
        }
    }

    /// 处理 CLI 的 `hotkey` 命令：无参数 = 查询；带参数 = 改组合并即时生效。
    private func handleHotKeyCommand(_ specText: String) -> String {
        if specText.isEmpty {
            var label = ""
            DispatchQueue.main.sync { label = self.hotKeyLabel }
            return "ok hotkey \(label)"
        }
        guard let parsed = HotKeySpec(spec: specText) else {
            return "err 无法识别的写法: \(specText)"
        }
        if let problem = parsed.validationError {
            return "err \(problem)"
        }
        var outcome = ""
        DispatchQueue.main.sync {
            self.store.updateConfig { c in
                c.hotKeyCode = parsed.keyCode
                c.hotKeyModifiers = parsed.modifiers
                c.hotKey = parsed.display
            }
            self.installHotKey()
            self.populateMenu()
            outcome = (self.hotKey.current == parsed)
                ? "ok hotkey \(parsed.display)"
                : "err \(parsed.display) 注册失败: \(self.hotKeyStatus)"
        }
        return outcome
    }

    private func handleControl(_ client: Int32) {
        // 客户端可能提前断开（比如 CLI 被 Ctrl-C），禁掉 SIGPIPE 免得把自己写死。
        var noSigPipe: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                       socklen_t(MemoryLayout<Int32>.size))
        var buf = [UInt8](repeating: 0, count: 1024)
        var data = Data()
        while true {
            let r = Darwin.read(client, &buf, buf.count)
            if r <= 0 { break }
            data.append(contentsOf: buf[0..<r])
            if data.contains(0x0A) { break }
        }
        let line = String(data: data.filter { $0 != 0x0A }, encoding: .utf8) ?? ""
        let parts = line.split(separator: " ")
        let nOpt = parts.count > 1 ? Int(parts[1]) : nil
        let resp: String
        switch parts.first {
        case "copy":
            if let n = nOpt, n >= 0, n < store.items.count {
                store.copyBack(store.items[n]); resp = "ok copied #\(n) to clipboard"
            } else { resp = "err index" }
        case "pin":
            if let n = nOpt, n >= 0, n < store.items.count {
                store.pin(store.items[n]); resp = "ok pin toggled #\(n)"
            } else { resp = "err index" }
        case "del":
            if let n = nOpt, n >= 0, n < store.items.count {
                store.delete(store.items[n]); resp = "ok deleted #\(n)"
            } else { resp = "err index" }
        case "clear":
            store.clearAll(); resp = "ok cleared unpinned"
        case "ping":
            resp = "ok pong"
        case "hotkey":
            resp = handleHotKeyCommand(parts.dropFirst().joined(separator: " "))
        case "stop":
            DispatchQueue.main.async { NSApp.terminate(nil) }
            resp = "ok stopping"
        default:
            resp = "err unknown command"
        }
        var out = Data(resp.utf8); out.append(0x0A)
        out.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let written = Darwin.send(client, b.baseAddress, b.count, 0)
            _ = written
        }
    }

    // MARK: - Global hot key
    /// 注册全局快捷键。
    ///
    /// 注意：修饰键必须是 **Carbon** 掩码（见 `HotKeySpec`）。历史 bug 就是把
    /// NSEvent 的 ⌥⌘（0x09000000）传给了 Carbon，Carbon 只认低字节 ⇒ 有效位为 0
    /// ⇒ 热键变成「裸 C」，于是打字输入 c 就会弹出菜单。
    func installHotKey() {
        let desired = store.config.hotKeySpec
        var candidates: [HotKeySpec] = [desired]
        if desired != HotKeySpec.default {
            candidates.append(HotKeySpec.default)                    // ⌥⌘C
        }
        candidates.append(HotKeySpec(keyCode: UInt32(kVK_ANSI_V),   // ⌃⌥V
                                     modifiers: HotKeySpec.control | HotKeySpec.option))

        for spec in candidates {
            switch hotKey.register(spec, action: { [weak self] in self?.bringToFront() }) {
            case .success:
                if spec != desired {
                    // 目标组合被占用 → 已回退；把回退结果写回配置，避免下次再冲突。
                    store.updateConfig { c in
                        c.hotKeyCode = spec.keyCode
                        c.hotKeyModifiers = spec.modifiers
                        c.hotKey = spec.display
                    }
                    hotKeyStatus = "原组合不可用，已回退到 \(spec.display)"
                } else {
                    hotKeyStatus = "已生效 \(spec.display)"
                }
                log("ClipHistory: 全局快捷键 \(spec.display) 注册成功")
                return
            case .failure(let error):
                log("ClipHistory: 注册快捷键 \(spec.display) 失败 — \(error.description)")
                hotKeyStatus = error.description
            }
        }
        hotKeyStatus = "没有可用的组合，快捷键已禁用"
        log("ClipHistory: 全局快捷键不可用 —— \(hotKeyStatus)")
    }

    /// 手动改快捷键（菜单项）。
    @objc func changeHotKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "设置全局快捷键"
        alert.informativeText = "写法示例：⌥⌘C、ctrl+option+v、⌃⇧F5。必须包含 ⌘ / ⌥ / ⌃ 之一（纯 ⇧ 或裸字母会与打字冲突）。"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        input.stringValue = hotKeyLabel
        alert.accessoryView = input
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = HotKeySpec(spec: text) else {
            warn("无法识别的写法：\(text)")
            return
        }
        if let problem = parsed.validationError {
            warn(problem)
            return
        }
        store.updateConfig { c in
            c.hotKeyCode = parsed.keyCode
            c.hotKeyModifiers = parsed.modifiers
            c.hotKey = parsed.display
        }
        installHotKey()
        populateMenu()
    }

    private func warn(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "快捷键无效"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    func log(_ message: String) {
        FileHandle.standardError.write((message + "\n").data(using: .utf8) ?? Data())
    }

    /// 记录「非本 App」的最近一次前台 App，供选完条目后还原焦点。
    private func trackFrontmostApp() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
                guard let self = self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                self.returnApp = app
        }
    }

    /// Summon the menu / app from anywhere in the system.
    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        statusItem.button?.performClick(nil)
    }

    // MARK: - NSMenuDelegate
    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu()
    }

    // MARK: - Status button
    func updateButton() {
        guard let button = statusItem.button else { return }
        let n = store.items.count
        button.title = n == 0 ? "📋" : "📋 \(n)"
        button.toolTip = "ClipHistory · \(n) 条 · 快捷键 \(hotKeyLabel)"
    }

    static func relativeTime(_ d: Date) -> String {
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: d, relativeTo: Date())
    }
}
