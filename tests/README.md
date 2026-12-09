# 全局快捷键回归测试（hotkey-probe）

用来复现 / 验收「打字输入某个字母会误触发全局快捷键」这类问题。

## 原理

探针自己开一个空窗口并抢到前台（sink），然后合成两次按键：

1. **裸按键**（相当于用户打字）→ 期望：sink 收到该键、前台**不变**。若前台被 ClipHistory 抢走，
   说明快捷键被注册成了裸按键（历史 bug）。
2. **组合键**（默认 `⌥⌘C`）→ 期望：前台变成 ClipHistory（说明快捷键真的生效）。

前台 App 用 `NSWorkspace.frontmostApplication` 判定；按键用 `CGEvent.post(tap: .cghidEventTap)` 合成。

## 用法

```bash
cd ClipHistory/tests
swiftc -O -o /tmp/hotkey-probe hotkey-probe.swift -framework AppKit -framework Carbon

# 默认测「打字 c + ⌥⌘C」
/tmp/hotkey-probe 8 180000

# 自定义：第一个参数是 Carbon keycode，第二个是 CGEventFlags（16 进制）
#   ⌘=0x100000  ⌥=0x080000  ⌃=0x040000  ⇧=0x020000
/tmp/hotkey-probe 9 C0000     # 打字 v + ⌃⌥V
```

输出示例（修复后的正确结果）：

```
起始前台 = hotkey-probe
按下裸按键之后前台 = hotkey-probe；sink 收到该键 = true
复用窗口前前台 = hotkey-probe
按下组合键之后前台 = ClipHistory
```

## 前置条件

- 运行探针的终端（或调用它的 App）需要在「系统设置 → 隐私与安全性 → 辅助功能」里被勾选，
  否则 `CGEvent` 无法合成按键（静默无效）。
- ClipHistory 需要先在运行状态。

## 对应 bug

`RegisterEventHotKey` 要求 **Carbon** 修饰键掩码（⌘=0x0100 ⌥=0x0800 ⇧=0x0200 ⌃=0x1000），
传 NSEvent 的掩码（⌘=1<<20 ⌥=1<<19）会得到 `0x09000000`，Carbon 只认低字节 ⇒ 有效修饰位为 0
⇒ 注册成「裸按键」。此时本探针第 1 步会看到前台被抢走、sink 收不到按键；第 2 步无反应。
