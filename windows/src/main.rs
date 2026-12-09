//! ClipHistory for Windows — system-tray clipboard history.
//!
//! No args → run the tray GUI on the main thread.
//! With args → run a headless CLI command that operates on the shared
//! history file (and, for copy, the system clipboard).

mod store;
mod clipboard;
mod winapi;
mod tray;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() > 1 {
        std::process::exit(cli::run(&args[1..]));
    }
    // Tray message loop must run on the primary thread.
    tray::run();
}

/// Headless CLI control.
pub mod cli {
    use super::clipboard;
    use super::store::Store;

    pub fn run(args: &[String]) -> i32 {
        match args[0].as_str() {
            "list" => {
                let s = Store::new();
                let items = s.visible_items();
                if items.is_empty() {
                    println!("（历史为空）");
                    return 0;
                }
                println!("共 {} 条（0 = 最新）", s.items.len());
                for (i, it) in s.items.iter().take(50).enumerate() {
                    let pin = if it.is_pinned { "★" } else { " " };
                    let rel = rel(it.timestamp);
                    let src = it.source_app.as_deref().unwrap_or("?");
                    println!("{pin} {i}. {}  ⏱{rel}  {src}", it.preview());
                }
                let _ = items;
                0
            }
            "show" => {
                let n = args.get(1).and_then(|s| s.parse::<usize>().ok()).unwrap_or(0);
                let s = Store::new();
                if n < s.items.len() {
                    let it = &s.items[n];
                    println!("index  : {n}");
                    println!("pinned : {}", it.is_pinned);
                    println!("source : {:?}", it.source_app);
                    println!("text   : {:?}", it.text);
                    println!("image  : {}", if it.is_image() { "yes" } else { "no" });
                } else {
                    println!("索引 {n} 越界（共 {} 条）", s.items.len());
                }
                0
            }
            "status" => {
                let s = Store::new();
                println!("历史条数: {}", s.items.len());
                println!("配置: maxItems={} persist={}", s.config.max_items, s.config.persist_to_disk);
                0
            }
            "clear" => {
                let mut s = Store::new();
                s.clear_unpinned();
                println!("ok 已清除未固定项（保留 {} 条固定）", s.pinned().len());
                0
            }
            "clearall" => {
                let mut s = Store::new();
                s.clear_all();
                println!("ok 已清除全部");
                0
            }
            "copy" => {
                let n = args.get(1).and_then(|s| s.parse::<usize>().ok()).unwrap_or(0);
                let mut s = Store::new();
                if n < s.items.len() {
                    let item = s.items[n].clone();
                    s.copy_back(&item);
                    println!("ok 已把第 {n} 条放回剪贴板");
                    0
                } else {
                    println!("索引 {n} 越界");
                    1
                }
            }
            "pin" => {
                let n = args.get(1).and_then(|s| s.parse::<usize>().ok()).unwrap_or(0);
                let mut s = Store::new();
                if n < s.items.len() {
                    let id = s.items[n].id.clone();
                    s.pin(&id);
                    println!("ok 已切换第 {n} 条固定状态");
                    0
                } else {
                    println!("索引 {n} 越界");
                    1
                }
            }
            "del" => {
                let n = args.get(1).and_then(|s| s.parse::<usize>().ok()).unwrap_or(0);
                let mut s = Store::new();
                if n < s.items.len() {
                    let id = s.items[n].id.clone();
                    s.delete(&id);
                    println!("ok 已删除第 {n} 条");
                    0
                } else {
                    println!("索引 {n} 越界");
                    1
                }
            }
            "tail" => {
                let limit = args.get(1).and_then(|s| s.parse::<i64>().ok());
                tail(limit.unwrap_or(-1));
                0
            }
            _ => {
                print_usage();
                1
            }
        }
    }

    fn print_usage() {
        println!("ClipHistory 用法:");
        println!("  （无参数）       启动系统托盘 GUI");
        println!("  list           列出历史");
        println!("  show N         查看详情");
        println!("  copy N         把第 N 条放回剪贴板");
        println!("  pin N          固定/取消第 N 条");
        println!("  del N          删除第 N 条");
        println!("  clear          清除未固定项");
        println!("  clearall       清除全部");
        println!("  status         状态");
        println!("  tail [n]       实时跟踪新条目");
    }

    fn tail(limit: i64) {
        let s = Store::new();
        let mut seen: std::collections::HashSet<String> =
            s.items.iter().map(|i| i.id.clone()).collect();
        let mut emitted = 0i64;
        println!("跟踪新条目…（Ctrl-C 停止）");
        loop {
            std::thread::sleep(std::time::Duration::from_millis(600));
            let s = Store::new();
            let fresh: Vec<_> = s.items.iter().filter(|i| !seen.contains(&i.id)).collect();
            for it in &fresh {
                println!(
                    "  + {}  ({})",
                    it.preview(),
                    it.source_app.as_deref().unwrap_or("?")
                );
                seen.insert(it.id.clone());
                emitted += 1;
            }
            if limit >= 0 && emitted >= limit {
                println!("已收到 {limit} 条新条目，停止。");
                break;
            }
        }
    }

    fn rel(unix: f64) -> String {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs_f64())
            .unwrap_or(0.0);
        let dt = (now - unix).max(0.0);
        if dt < 5.0 {
            "刚刚".into()
        } else if dt < 60.0 {
            format!("{}秒前", dt as i64)
        } else if dt < 3600.0 {
            format!("{}分钟前", (dt / 60.0) as i64)
        } else if dt < 86400.0 {
            format!("{}小时前", (dt / 3600.0) as i64)
        } else {
            format!("{}天前", (dt / 86400.0) as i64)
        }
    }
}
