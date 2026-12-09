import AppKit
import Carbon

/// 一套「全局快捷键」的规范化表示：**Carbon keycode + Carbon 修饰键掩码**。
///
/// 为什么单独抽出来：Carbon 的修饰键掩码与 AppKit 的 `NSEvent.ModifierFlags`
/// 数值完全不同，混用会静默地把「⌥⌘C」注册成「裸 C」——
///
/// | 修饰键 | Carbon（RegisterEventHotKey 用） | NSEvent.ModifierFlags |
/// |--------|----------------------------------|------------------------|
/// | ⌘      | 0x0100                           | 1 << 20 = 0x100000     |
/// | ⇧      | 0x0200                           | 1 << 17 = 0x020000     |
/// | ⌥      | 0x0800                           | 1 << 19 = 0x080000     |
/// | ⌃      | 0x1000                           | 1 << 18 = 0x040000     |
///
/// Carbon 只认低字节的修饰位；把 `0x09000000`（NSEvent 的 ⌥⌘）传进去，有效位是 0，
/// 热键就被注册成「裸按键」，于是打字输入 C 就会触发工具栏。
struct HotKeySpec: Equatable {

    var keyCode: UInt32
    var modifiers: UInt32

    // MARK: - Carbon 修饰位（唯一可信来源）
    static let command = UInt32(cmdKey)     // 0x0100
    static let shift   = UInt32(shiftKey)   // 0x0200
    static let option  = UInt32(optionKey)  // 0x0800
    static let control = UInt32(controlKey) // 0x1000

    /// Carbon 认识的全部修饰位；出现别的位就说明传错了编码。
    static let knownMask = command | shift | option | control
    /// 必须至少包含一个「硬修饰键」，否则等于注册裸字母，打字必然冲突。
    static let hardMask = command | option | control

    /// 默认快捷键：⌥⌘C
    static let `default` = HotKeySpec(keyCode: UInt32(kVK_ANSI_C),
                                      modifiers: option | command)

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // MARK: - 归一化

    /// 把任意来源（历史配置、命令行、手改 JSON）的取值纠正成合法 Carbon 掩码。
    /// 同时兼容两种历史编码：Carbon 位与 AppKit 位；两者位不重叠，可安全并集。
    static func resolve(keyCode: UInt32, rawModifiers: UInt32) -> HotKeySpec {
        var mods: UInt32 = 0

        // 1) AppKit / NSEvent 位（旧版本的 bug：把这些值写进了配置）
        if rawModifiers & (1 << 20) != 0 { mods |= command }
        if rawModifiers & (1 << 19) != 0 { mods |= option }
        if rawModifiers & (1 << 18) != 0 { mods |= control }
        if rawModifiers & (1 << 17) != 0 { mods |= shift }

        // 2) 标准 Carbon 位（正常路径）
        if rawModifiers & command != 0 { mods |= command }
        if rawModifiers & option  != 0 { mods |= option }
        if rawModifiers & control != 0 { mods |= control }
        if rawModifiers & shift   != 0 { mods |= shift }

        // 3) 一个硬修饰键都没有（典型：裸 C、或只剩 ⇧）→ 回退默认 ⌥⌘C
        if mods & hardMask == 0 { mods = `default`.modifiers }

        // 4) keycode 不在已知表里 → 回退默认 C
        let code = keyName(for: keyCode) != nil ? keyCode : `default`.keyCode

        return HotKeySpec(keyCode: code, modifiers: mods)
    }

    /// 合法性检查；返回 nil 表示可用。
    var validationError: String? {
        if let unknown = unknownBits, unknown != 0 {
            return String(format: "修饰键掩码含未知位 0x%08X（疑似把 NSEvent 的修饰键值传给了 Carbon）", unknown)
        }
        if modifiers & Self.hardMask == 0 {
            return "快捷键至少要包含 ⌘ / ⌥ / ⌃ 之一，否则等于裸按键，打字就会触发"
        }
        if Self.keyName(for: keyCode) == nil {
            return "无法识别的 keycode \(keyCode)"
        }
        return nil
    }

    var unknownBits: UInt32? {
        let unknown = modifiers & ~Self.knownMask
        return unknown == 0 ? nil : unknown
    }

    var isValid: Bool { validationError == nil }

    // MARK: - 展示 / 解析

    var modifierSymbols: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option  != 0 { s += "⌥" }
        if modifiers & Self.shift   != 0 { s += "⇧" }
        if modifiers & Self.command != 0 { s += "⌘" }
        return s
    }

    var display: String { modifierSymbols + (Self.keyName(for: keyCode) ?? "?") }

    /// 解析 "⌥⌘C" / "option+cmd+c" / "alt + cmd + v" / "ctrl shift f5" 这类写法。
    init?(spec: String) {
        let lowered = spec.lowercased()
        var mods: UInt32 = 0
        var rest = ""

        for ch in lowered {
            switch ch {
            case "⌘", "⌗": mods |= Self.command
            case "⌥": mods |= Self.option
            case "⌃": mods |= Self.control
            case "⇧": mods |= Self.shift
            default: rest.append(ch)
            }
        }

        let tokens = rest
            .split(whereSeparator: { $0 == "+" || $0 == "-" || $0 == " " || $0 == "," || $0 == "_" })
            .map(String.init)

        var keyToken: String?
        for token in tokens {
            switch token {
            case "cmd", "command", "super", "meta", "⌘": mods |= Self.command
            case "opt", "option", "alt", "⌥":           mods |= Self.option
            case "ctrl", "control", "⌃":                mods |= Self.control
            case "shift", "⇧":                          mods |= Self.shift
            case "":                                    break
            default:                                    keyToken = token
            }
        }

        guard let token = keyToken, let code = Self.keyCode(for: token) else { return nil }
        self.init(keyCode: code, modifiers: mods)
    }

    // MARK: - keycode 名字表（US ANSI 布局）

    static func keyName(for code: UInt32) -> String? { keyNames[code] }

    static func keyCode(for name: String) -> UInt32? {
        let n = name.lowercased()
        if let exact = keyCodesByName[n] { return exact }
        // 允许 "c" / "c键" / "key c" 这类冗余写法
        let stripped = n.replacingOccurrences(of: "key", with: "")
            .replacingOccurrences(of: "键", with: "")
            .trimmingCharacters(in: .whitespaces)
        return keyCodesByName[stripped]
    }

    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 105: "F13", 107: "F14", 109: "F10", 111: "F12", 113: "F15", 114: "Help",
        115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘", 120: "F2", 121: "⇟",
        122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static let keyCodesByName: [String: UInt32] = {
        var map: [String: UInt32] = [:]
        for (code, name) in keyNames { map[name.lowercased()] = code }
        map["return"] = 36
        map["enter"] = 36
        map["tab"] = 48
        map["space"] = 49
        map["spacebar"] = 49
        map["delete"] = 51
        map["backspace"] = 51
        map["esc"] = 53
        map["escape"] = 53
        map["left"] = 123
        map["right"] = 124
        map["down"] = 125
        map["up"] = 126
        map["home"] = 115
        map["end"] = 119
        map["pageup"] = 116
        map["pagedown"] = 121
        return map
    }()
}
