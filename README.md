# ClipHistory — macOS 剪贴板历史管理器

菜单栏常驻的小工具，自动记录你复制过的**文本**和**图片**，随时一键放回剪贴板、搜索、固定常用条目。原生 Swift + AppKit，无第三方依赖。

## 快速开始

```bash
git clone https://github.com/AbelianZej/ClipHistory.git
cd ClipHistory
./build.sh        # 编译并生成 ClipHistory.app（已 ad-hoc 签名）
./run.sh start    # 启动，菜单栏出现 📋 图标
```

启动后：

- **菜单栏**：点 📋 图标展开历史（最新在最上）。点某条即放回剪贴板；
  每条右侧的子菜单可 **固定到顶** / **删除**。
- **全局快捷键** `⌥⌘C`：在任意 App 里按下即可唤起菜单；组合可在菜单底部「⌨ 快捷键」里改，或用 `./run.sh hotkey "⌃⌥V"`。
- **搜索**：菜单顶部「🔍 搜索历史…」可输入关键词过滤。
- **固定项**：固定后会单独分组、不会被「清除未固定项」误删。

## 命令行（内置 CLI，无需 GUI 也可查）

```bash
./run.sh list          # 列出历史（0 = 最新）
./run.sh show 0        # 看第 0 条详情
./run.sh copy 0        # 把第 0 条放回系统剪贴板
./run.sh pin 3         # 固定/取消第 3 条
./run.sh del 1         # 删除第 1 条
./run.sh clear         # 清空未固定项（保留固定项）
./run.sh hotkey        # 查看当前全局快捷键
./run.sh hotkey "⌃⌥V"  # 改快捷键（GUI 在跑则立即生效）
./run.sh status        # 状态 + 配置
./run.sh tail          # 实时跟踪新条目（Ctrl-C 停止）
./run.sh stop          # 让 GUI 退出
```

> CLI 的 `list/show/status/tail` 直接读数据文件，GUI 没开也能用；
> `copy/pin/del/clear/stop` 通过本地 Unix socket 与运行中的 GUI 通信。

## 特性

| 能力 | 说明 |
|------|------|
| 文本 + 图片 | 文本、截图/图片（TIFF/PNG/JPEG）都能存；图片带缩略图与尺寸 |
| 去重 | 相同内容只保留一条，重复复制会把它顶到最新位置 |
| 放回剪贴板 | 点条目或 `copy N` 即写回系统剪贴板，并短暂抑制自循环 |
| 搜索 | 按内容或来源 App 过滤 |
| 固定 | 常用片段置顶，清除历史时不丢失 |
| 持久化 | 历史存于 `~/Library/Application Support/ClipHistory/`，重启不丢 |
| 隐私 | 默认跳过明显像密码/密钥的片段 |
| 可配置 | 改 `maxItems`、快捷键等（见下）；快捷键支持 `⌥⌘C` / `ctrl+option+v` / `⌃⇧F5` 等写法 |
| 焦点还原 | 选完条目自动把焦点还给原来的 App，可直接 ⌘V（`restoreFocus`） |

## Windows 版（`windows/`）

同一套产品思路的 Windows 实现，Rust + Win32 API 直接调用，单个 exe、无第三方 GUI 依赖：

```bash
cd windows
cargo build --release        # 产出 target/release/ClipHistory.exe
```

无参数 = 托盘 GUI；带参数 = 命令行（子命令与 macOS 版对齐）：

```powershell
ClipHistory.exe list          # 列出历史（0 = 最新）
ClipHistory.exe show 0        # 看第 0 条详情
ClipHistory.exe copy 0        # 放回剪贴板
ClipHistory.exe pin 3         # 固定 / 取消固定
ClipHistory.exe del 1         # 删除
ClipHistory.exe clear         # 清空未固定项
ClipHistory.exe clearall      # 全部清空
ClipHistory.exe status        # 状态
ClipHistory.exe tail          # 实时跟踪新条目
```

历史文件存在 `%APPDATA%\ClipHistory\history.json`，与 macOS 版同为 JSON 结构。

## 数据与配置

- 历史：`~/Library/Application Support/ClipHistory/history.json`
- 配置：`~/Library/Application Support/ClipHistory/config.json`
  - `maxItems`：最多保留多少条（默认 100，仅统计未固定项）
  - `persistToDisk`：false 则只在内存里，重启清空
  - `skipSecrets`：默认 true，跳过疑似密码/密钥
  - `hotKeyCode` / `hotKeyModifiers`：改快捷键（**Carbon** keycode 与 **Carbon** 修饰键掩码，
    ⌘=0x0100 ⇧=0x0200 ⌥=0x0800 ⌃=0x1000；**不要填 NSEvent 的掩码**，见文末「修复记录」）
  - `restoreFocus`：默认 true，选完条目后把焦点还给原来的 App

## 权限说明

- 首次启用**全局快捷键**时，macOS 可能要求授予「输入监控 / 辅助功能」权限
  （系统设置 → 隐私与安全性 → 输入监控）。菜单操作与 CLI 不需要额外权限。

## 源码结构

```
Sources/ClipHistory/
  main.swift          入口：带参数=CLI，否则=GUI
  AppController.swift  菜单栏 + 轮询 + 控制 socket + 快捷键唤起
  ClipStore.swift      历史存储、去重、持久化、写回剪贴板
  ClipItem.swift       单条数据模型
  ClipImage.swift      图片缩略图 / JPEG 持久化
  GlobalHotKey.swift   Carbon 全局快捷键封装（注册/注销/冲突回退）
  HotKeySpec.swift     快捷键的组合表示：Carbon 掩码、解析、归一化、校验
  CLI.swift            命令行子命令 + Unix socket 客户端
build.sh              编译 + 打包 .app + ad-hoc 签名
run.sh                启停 / CLI 转发
```

## 重建 / 重新编译

```bash
./build.sh
```

## 修复记录

### 1.1 — 打字输入 `C` 会误触发全局快捷键（2026-12）

**现象**：在任何输入框里打字母 `c`，都会弹出 ClipHistory 菜单；而配置里写的 `⌥⌘C` 反而按不出来。

**根因**：`RegisterEventHotKey` 的修饰键参数要求 **Carbon** 掩码，但代码里用的是 **NSEvent** 的数值：

| 修饰键 | Carbon（正确） | NSEvent（误用） |
|--------|----------------|------------------|
| ⌘ | `0x0100` | `1<<20 = 0x100000` |
| ⌥ | `0x0800` | `1<<19 = 0x080000` |
| ⇧ | `0x0200` | `1<<17 = 0x020000` |
| ⌃ | `0x1000` | `1<<18 = 0x040000` |

于是传给 Carbon 的是 `0x09000000`，而 Carbon 只认低字节的修饰位 ⇒ 有效修饰位为 0
⇒ 热键被注册成「**裸按键 C**」：打字就触发；同时 `⌥⌘C` 因为要求了根本不存在的修饰位而永不匹配。

**修复**：
- 新增 `HotKeySpec`：快捷键统一用 Carbon 掩码表示，提供解析（`⌥⌘C` / `ctrl+option+v`）、
  归一化（把历史配置里的 NSEvent 掩码自动纠回 Carbon 掩码）与合法性校验
  （必须含 ⌘/⌥/⌃ 之一，纯 ⇧ 或裸字母直接拒绝）。
- `GlobalHotKey` 重写：注册前校验、失败返回具体原因，热键被占用时按 `⌥⌘C → ⌃⌥V` 回退并把结果写回配置；
  Carbon 事件处理器改为只装一次（原实现每次重装都会 `InstallEventHandler` 泄漏）。
- 启动时静默迁移旧配置：`hotKeyModifiers: 150994944 (0x09000000)` → `2304 (0x900)`。

**验证**（合成真实按键，用前台 App 切换做判据）：

| 场景 | 修复前 | 修复后 |
|------|--------|--------|
| 单独按 `c`（模拟打字） | 前台被 ClipHistory 抢走，输入框收不到 `c` | 输入框正常收到 `c`，前台不变 |
| 按 `⌥⌘C` | 无反应 | 正常唤起 ClipHistory |

### 1.1 — 其它顺带修复

- `run.sh`：参数转发里的 `shift` 把子命令吃掉，导致 `./run.sh list` 会变成「启动 GUI」；已修。
- 配置解码改为「缺字段用默认值」：原来配置里少一个键会让整份配置被静默丢弃。
- 控制 socket：服务端/客户端都设置 `SO_NOSIGPIPE`；CLI 判断 GUI 是否在跑改为真连一次
  （原来看 socket 文件是否存在，进程被杀后文件残留会误判）。
- CLI 新增 `hotkey` 子命令；`status` 增加「有效快捷键」。
- 选完条目后还原前台 App（`restoreFocus`）。
