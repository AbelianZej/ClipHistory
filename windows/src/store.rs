//! Data model + persistent store, mirroring the macOS ClipHistory behaviour.

use std::path::PathBuf;
use std::time::SystemTime;
use crate::clipboard;

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct ClipItem {
    pub id: String,
    /// Plain text content, or `None` for image-only entries.
    #[serde(default)]
    pub text: Option<String>,
    /// Base64 PNG for image entries, `None` for text-only entries.
    #[serde(default)]
    pub image_png_b64: Option<String>,
    /// Image dimensions when present.
    #[serde(default)]
    pub image_size: Option<[u32; 2]>,
    pub timestamp: f64,
    #[serde(default)]
    pub source_app: Option<String>,
    #[serde(default)]
    pub is_pinned: bool,
}

impl ClipItem {
    pub fn fingerprint(&self) -> String {
        if let Some(t) = &self.text {
            // Length-tagged exact text avoids most hash collisions.
            format!("text:{}", t)
        } else if let Some(sz) = &self.image_size {
            format!("img:{}x{}", sz[0], sz[1])
        } else {
            format!("empty:{}", self.timestamp)
        }
    }

    /// One-line menu preview.
    pub fn preview(&self) -> String {
        if let Some(t) = &self.text {
            let t = t.replace('\n', " ↵ ").replace('\t', " · ");
            if t.chars().count() > 40 {
                let short: String = t.chars().take(40).collect();
                format!("{short}…")
            } else {
                t
            }
        } else {
            match &self.image_size {
                Some([w, h]) => format!("🖼️ {w} × {h}px"),
                None => "(空)".to_string(),
            }
        }
    }

    pub fn is_image(&self) -> bool {
        self.image_png_b64.is_some()
    }
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct Config {
    #[serde(default = "default_max")]
    pub max_items: usize,
    #[serde(default = "default_persist")]
    pub persist_to_disk: bool,
    #[serde(default = "default_skip")]
    pub skip_secrets: bool,
}

fn default_max() -> usize { 100 }
fn default_persist() -> bool { true }
fn default_skip() -> bool { true }

impl Default for Config {
    fn default() -> Self {
        Self {
            max_items: 100,
            persist_to_disk: true,
            skip_secrets: true,
        }
    }
}

pub struct Store {
    pub config: Config,
    pub items: Vec<ClipItem>, // index 0 == newest
    pub query: String,
    last_copy_back: Option<f64>,
    disk_url: PathBuf,
    config_url: PathBuf,
}

impl Store {
    pub fn new() -> Self {
        let base = data_dir();
        let _ = std::fs::create_dir_all(&base);
        let disk_url = base.join("history.json");
        let config_url = base.join("config.json");
        let mut store = Self {
            config: load_or_default(&config_url),
            items: Vec::new(),
            query: String::new(),
            last_copy_back: None,
            disk_url,
            config_url,
        };
        store.load_items();
        store
    }

    // ----- Ingest -----------------------------------------------------------

    pub fn ingest(&mut self, text: Option<String>, image_png: Option<Vec<u8>>, image_size: Option<[u32;2]>) {
        let now = now_unix();
        // Suppress re-ingesting something we just wrote via copy_back.
        if let Some(lb) = self.last_copy_back {
            if now - lb < 0.8 {
                return;
            }
        }
        self.last_copy_back = None;

        let text = text.filter(|s| !s.trim().is_empty());
        let is_image = image_png.is_some() || image_size.is_some();
        if !is_image && text.is_none() {
            return; // nothing useful
        }
        if self.config.skip_secrets {
            if let Some(t) = &text {
                if looks_like_secret(t) {
                    return;
                }
            }
        }

        let item = ClipItem {
            id: uuid(),
            text: text.clone(),
            image_png_b64: image_png.as_ref().map(png_to_b64),
            image_size,
            timestamp: now,
            source_app: clipboard::current_app_name(),
            is_pinned: false,
        };
        let fp = item.fingerprint();

        // De-dup: identical to newest → refresh + bump.
        if let Some(front) = self.items.first() {
            if front.fingerprint() == fp {
                let mut moved = self.items.remove(0);
                moved.timestamp = now;
                moved.source_app = clipboard::current_app_name();
                self.items.insert(0, moved);
                self.prune();
                self.save();
                return;
            }
        }
        // Content exists lower in the list → move it to the front.
        if let Some(pos) = self.items.iter().position(|i| i.fingerprint() == fp) {
            let mut moved = self.items.remove(pos);
            moved.timestamp = now;
            moved.source_app = clipboard::current_app_name();
            self.items.insert(0, moved);
            self.prune();
            self.save();
            return;
        }
        self.items.insert(0, item);
        self.prune();
        self.save();
    }

    // ----- Copy back --------------------------------------------------------

    pub fn copy_back(&mut self, item: &ClipItem) -> bool {
        let ok = clipboard::set_clipboard(item);
        if let Some(idx) = self.items.iter().position(|i| i.id == item.id) {
            self.items[idx].timestamp = now_unix();
        }
        self.last_copy_back = Some(now_unix());
        ok
    }

    // ----- Mutations --------------------------------------------------------

    pub fn pin(&mut self, id: &str) {
        if let Some(it) = self.items.iter_mut().find(|i| i.id == id) {
            it.is_pinned = !it.is_pinned;
        }
        if let Some(idx) = self.items.iter().position(|i| i.id == id && i.is_pinned) {
            let it = self.items.remove(idx);
            self.items.insert(0, it);
        }
        self.save();
    }

    pub fn delete(&mut self, id: &str) {
        if let Some(idx) = self.items.iter().position(|i| i.id == id) {
            self.items.remove(idx);
        }
        self.save();
    }

    /// Remove all unpinned items (keep pinned).
    pub fn clear_unpinned(&mut self) {
        self.items.retain(|i| i.is_pinned);
        self.save();
    }

    pub fn clear_all(&mut self) {
        self.items.clear();
        self.save();
    }

    pub fn set_query(&mut self, q: &str) {
        self.query = q.to_string();
    }

    pub fn visible_items(&self) -> Vec<&ClipItem> {
        if self.query.is_empty() {
            return self.items.iter().collect();
        }
        let needle = self.query.to_lowercase();
        self.items
            .iter()
            .filter(|i| {
                i.text.as_deref().map(|t| t.to_lowercase().contains(&needle)).unwrap_or(false)
                    || i.source_app
                        .as_deref()
                        .map(|s| s.to_lowercase().contains(&needle))
                        .unwrap_or(false)
            })
            .collect()
    }

    pub fn pinned(&self) -> Vec<&ClipItem> {
        self.items.iter().filter(|i| i.is_pinned).collect()
    }

    pub fn unpinned(&self) -> Vec<&ClipItem> {
        self.items.iter().filter(|i| !i.is_pinned).collect()
    }

    // ----- Internals --------------------------------------------------------

    fn prune(&mut self) {
        let keep_unpinned = self.config.max_items;
        let extra = self.unpinned().len().saturating_sub(keep_unpinned);
        if extra == 0 {
            return;
        }
        // items[0] is newest. Drop the OLDEST unpinned entries (the tail).
        // Scan from the end; the first `extra` unpinned we encounter are removed.
        let mut to_drop = extra;
        let mut keep: Vec<ClipItem> = Vec::with_capacity(self.items.len());
        for it in self.items.iter().rev() {
            if !it.is_pinned && to_drop > 0 {
                to_drop -= 1;
            } else {
                keep.push(it.clone());
            }
        }
        keep.reverse();
        self.items = keep;
    }

    fn save(&self) {
        if !self.config.persist_to_disk {
            return;
        }
        if let Ok(json) = serde_json::to_string_pretty(&self.items) {
            let _ = std::fs::write(&self.disk_url, json);
        }
    }

    fn load_items(&mut self) {
        if !self.config.persist_to_disk {
            return;
        }
        if let Ok(json) = std::fs::read_to_string(&self.disk_url) {
            if let Ok(items) = serde_json::from_str::<Vec<ClipItem>>(&json) {
                self.items = items;
            }
        }
    }
}

fn load_or_default(url: &std::path::Path) -> Config {
    match std::fs::read_to_string(url) {
        Ok(s) => serde_json::from_str(&s).unwrap_or_default(),
        Err(_) => Config::default(),
    }
}

fn data_dir() -> PathBuf {
    let base = std::env::var("APPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            std::env::var("USERPROFILE")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from("."))
        });
    base.join("ClipHistory")
}

fn now_unix() -> f64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

static COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

fn uuid() -> String {
    let n = COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let time = now_unix().to_bits();
    let pid = std::process::id() as u64;
    // Mix a few independent entropy sources into a 16-hex-char id.
    let a = (time ^ (pid << 32) ^ (n.wrapping_mul(0x9E3779B97F4A7C15))) & 0xffff_ffff;
    let b = time.wrapping_mul(n.wrapping_add(1).wrapping_mul(0x85eb_c6d9)) & 0xffff_ffff;
    format!("{:08X}{:08X}", a, b)
}

fn png_to_b64(bytes: Vec<u8>) -> String {
    base64_encode(&bytes)
}

/// Minimal base64 encoder (no external dep).
pub fn base64_encode(input: &[u8]) -> String {
    const ALPHA: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((input.len() + 2) / 3 * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(ALPHA[(n >> 18) as usize & 63] as char);
        out.push(ALPHA[(n >> 12) as usize & 63] as char);
        if chunk.len() > 1 {
            out.push(ALPHA[(n >> 6) as usize & 63] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(ALPHA[n as usize & 63] as char);
        } else {
            out.push('=');
        }
    }
    out
}

pub fn base64_decode(s: &str) -> Option<Vec<u8>> {
    let mut lut = [255u8; 256];
    let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    for (i, &b) in alphabet.iter().enumerate() {
        lut[b as usize] = i as u8;
    }
    let mut out = Vec::new();
    let mut acc: u32 = 0;
    let mut nbits: u8 = 0;
    for c in s.bytes() {
        if c == b'=' {
            break;
        }
        let v = lut[c as usize];
        if (v as usize) == 255 {
            continue; // invalid / whitespace char
        }
        acc = (acc << 6) | v as u32;
        nbits += 6;
        if nbits >= 8 {
            nbits -= 8;
            out.push(((acc >> nbits) & 0xff) as u8);
        }
    }
    Some(out)
}

fn looks_like_secret(s: &str) -> bool {
    let lower = s.to_lowercase();
    if lower.starts_with("password") || lower.starts_with("passwd") {
        return true;
    }
    if lower.contains("password") && lower.contains(":") {
        return true;
    }
    let single = !s.contains(' ') && !s.contains('\n');
    if s.len() >= 12 && single {
        for kw in ["key", "secret", "token", "api"] {
            if lower.contains(kw) {
                return true;
            }
        }
    }
    false
}
