import AppKit
import Carbon

/// Carbon 全局热键封装。
///
/// 纪律：**修饰键只用 `HotKeySpec` 里的 Carbon 常量**，不要直接写数字、更不要用
/// `NSEvent.ModifierFlags` 的值 —— 那正是「打字输入 C 触发工具栏」这个 bug 的根因
/// （见 `HotKeySpec` 顶部说明）。
enum HotKeyError: Error, CustomStringConvertible {
    /// 组合不合法（缺硬修饰键 / 掩码含未知位 / keycode 无法识别）
    case invalidCombination(String)
    /// 与系统或其它 App 的热键冲突（Carbon `eventHotKeyExistsErr`）
    case alreadyInUse(String)
    /// 其它 Carbon/系统错误
    case system(OSStatus)

    init(status: OSStatus, spec: HotKeySpec) {
        switch status {
        case OSStatus(eventHotKeyExistsErr):
            self = .alreadyInUse("\(spec.display) 已被其它程序占用")
        case OSStatus(paramErr):
            self = .invalidCombination("\(spec.display) 参数非法")
        default:
            self = .system(status)
        }
    }

    var description: String {
        switch self {
        case .invalidCombination(let m): return m
        case .alreadyInUse(let m):       return m
        case .system(let s):             return "系统错误 \(s)"
        }
    }
}

/// 全局热键管理器。同一时刻只维护一个热键 + 一个 Carbon 事件处理器。
final class GlobalHotKey {

    static let sharedInstance = GlobalHotKey()

    /// Carbon 回调用的是 C 函数指针，无法捕获 self，所以走静态转发。
    private static var trampoline: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (() -> Void)?

    /// 当前真正注册成功的组合；nil 表示没有生效的热键。
    private(set) var current: HotKeySpec?
    private(set) var lastError: String?

    var isRegistered: Bool { hotKeyRef != nil }

    init() {}

    // MARK: - 注册 / 注销

    @discardableResult
    func register(_ spec: HotKeySpec, action: @escaping () -> Void) -> Result<Void, HotKeyError> {
        unregister()

        if let problem = spec.validationError {
            lastError = problem
            return .failure(.invalidCombination(problem))
        }

        GlobalHotKey.trampoline = action
        self.action = action

        // 事件处理器只装一次，重装热键时复用（避免反复 InstallEventHandler 泄漏）。
        if handlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                          eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, _, _ -> OSStatus in
                GlobalHotKey.trampoline?()
                return noErr
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), callback,
                                             1, &eventType, nil, &handlerRef)
            if status != noErr {
                lastError = "InstallEventHandler 失败（\(status)）"
                return .failure(.system(status))
            }
        }

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x434C5058), id: 1) // 'CLPX'
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let registered = ref else {
            let error = HotKeyError(status: status, spec: spec)
            lastError = error.description
            return .failure(error)
        }

        hotKeyRef = registered
        current = spec
        lastError = nil
        return .success(())
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
        GlobalHotKey.trampoline = nil
        action = nil
        current = nil
    }
}
