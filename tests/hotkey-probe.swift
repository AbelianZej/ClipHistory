import AppKit
import Carbon

// 端到端探针：自己当前台窗口（sink），合成按键，观察前台 app 是否被 ClipHistory 抢走
final class Sink: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var gotBareC = false
    var log: [String] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 420, height: 180),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "sink"
        window.makeKeyAndOrderFront(nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == self?.keyCode { self?.gotBareC = true }
            return e
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.step1() }
    }

    func front() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }

    func post(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)!
        down.flags = flags
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)!
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(40_000)
        up.post(tap: .cghidEventTap)
    }

    var keyCode: CGKeyCode = 8
    var comboFlags: CGEventFlags = [.maskCommand, .maskAlternate]

    func step1() {
        log.append("起始前台 = \(front())")
        post(keyCode, flags: [])                // 裸按键（模拟打字）
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.step2() }
    }

    func step2() {
        log.append("按下裸按键之后前台 = \(front())；sink 收到该键 = \(gotBareC)")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.step3() }
    }

    func step3() {
        log.append("复用窗口前前台 = \(front())")
        post(keyCode, flags: comboFlags)        // 组合键
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.step4() }
    }

    func step4() {
        log.append("按下组合键之后前台 = \(front())")
        print(log.joined(separator: "\n"))
        fflush(stdout)
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let sink = Sink()
if CommandLine.arguments.count >= 3, let c = UInt16(CommandLine.arguments[1]),
   let f = UInt64(CommandLine.arguments[2], radix: 16) {
    sink.keyCode = CGKeyCode(c)
    sink.comboFlags = CGEventFlags(rawValue: f)
}
app.delegate = sink
app.run()
