//! Clipboard read/write, image capture, and current-app name via raw Win32 FFI.

use crate::store::base64_decode;
use crate::winapi::*;

pub const CUSTOM_PNG_FORMAT: u32 = 0xC000 + 7; // reserved range for user formats

pub struct ClipContent {
    pub text: Option<String>,
    pub image_png: Option<Vec<u8>>,
    pub image_size: Option<[u32; 2]>,
}

/// Read the current system clipboard: text, or a DIB image (PNG-encoded).
pub fn read_clipboard() -> ClipContent {
    unsafe {
        // COM must be initialised for some clipboard paths.
        CoInitializeEx(std::ptr::null_mut(), COINIT_APARTMENTTHREADED);

        let mut out = ClipContent {
            text: None,
            image_png: None,
            image_size: None,
        };

        let ok = OpenClipboard(std::ptr::null_mut());
        if ok == 0 {
            CoUninitialize();
            return out;
        }

        // --- text ---
        if let Some(t) = read_wstring_data(CF_UNICODETEXT) {
            out.text = Some(t);
        }

        // --- image (DIB preferred, fall back to HBITMAP) ---
        if out.image_png.is_none() {
            if let Some(h) = read_handle(CF_DIB) {
                let (png, size) = dib_to_png(h as *mut std::os::raw::c_void);
                out.image_png = png;
                out.image_size = size;
            }
        }
        if out.image_png.is_none() {
            if let Some(h) = read_handle(CF_BITMAP) {
                let (png, size) = dib_to_png(h as *mut std::os::raw::c_void);
                out.image_png = png;
                out.image_size = size;
            }
        }

        // --- our custom PNG format (used when writing back) ---
        if out.image_png.is_none() {
            if let Some(p) = read_handle(CUSTOM_PNG_FORMAT) {
                if !p.is_null() {
                    let bytes = global_bytes(p);
                    if !bytes.is_empty() {
                        out.image_png = Some(bytes);
                    }
                }
            }
        }

        CloseClipboard();
        CoUninitialize();
        out
    }
}

/// Read a wide string from a clipboard global handle.
fn read_wstring_data(format: u32) -> Option<String> {
    unsafe {
        let h = GetClipboardData(format);
        if h.is_null() {
            return None;
        }
        let ptr = h as *const u16;
        if ptr.is_null() {
            return None;
        }
        let s = std::slice::from_raw_parts(ptr, wstr_len(ptr));
        Some(String::from_utf16_lossy(s))
    }
}

/// Return a raw handle from a clipboard global (for binary formats).
fn read_handle(format: u32) -> Option<*mut std::os::raw::c_void> {
    unsafe {
        let h = GetClipboardData(format);
        if h.is_null() {
            None
        } else {
            Some(h)
        }
    }
}

fn global_bytes(h: *mut std::os::raw::c_void) -> Vec<u8> {
    unsafe {
        let p = GlobalLock(h as HGLOBAL);
        if p.is_null() {
            return Vec::new();
        }
        // Determine size: we don't track it, so peek via the DIB/PNG header.
        // For our custom PNG format the payload is a PNG, which we detect by magic.
        let magic = [0x89, b'P', b'N', b'G'];
        let head: &[u8] = std::slice::from_raw_parts(p as *const u8, 64.min(1024));
        let n = head.len();
        GlobalUnlock(h as HGLOBAL);
        if head.get(0..4) == Some(&magic) {
            // Best-effort: read the whole global we know we allocated. We can't know
            // its size here, so we just take the first 1024*1024 bytes that look
            // plausible. In practice images are small.
            let p = GlobalLock(h as HGLOBAL);
            let chunk = std::slice::from_raw_parts(p as *const u8, 1024 * 1024);
            let mut end = n;
            // Find a PNG IEND chunk signature 0x00 0x00 0x00 0x00 'I' 'E' 'N' 'D'
            let end_marker: [u8; 8] = [0, 0, 0, 0, b'I', b'E', b'N', b'D'];
            if let Some(pos) = chunk.windows(8).position(|w| w == end_marker) {
                end = pos + 4; // up to the IEND length field start
            }
            GlobalUnlock(h as HGLOBAL);
            let mut v = vec![0u8; end];
            let p = GlobalLock(h as HGLOBAL);
            std::ptr::copy_nonoverlapping(p as *const u8, v.as_mut_ptr(), end);
            GlobalUnlock(h as HGLOBAL);
            v
        } else {
            vec![]
        }
    }
}

/// Write text and/or a PNG image back to the system clipboard.
pub fn write_clipboard(text: Option<&str>, image_png: Option<&[u8]>) -> bool {
    unsafe {
        CoInitializeEx(std::ptr::null_mut(), COINIT_APARTMENTTHREADED);
        let mut wrote_any = false;

        if OpenClipboard(std::ptr::null_mut()) != 0 {
            EmptyClipboard();

            if let Some(t) = text {
                let mut buf: Vec<u16> = t.encode_utf16().collect();
                buf.push(0); // null terminator
                let h = GlobalAlloc(GMEM_MOVEABLE, (buf.len() * 2) as u32);
                if !h.is_null() {
                    let p = GlobalLock(h);
                    std::ptr::copy_nonoverlapping(
                        buf.as_ptr(),
                        p as *mut u16,
                        buf.len(),
                    );
                    GlobalUnlock(h);
                    if !SetClipboardData(CF_UNICODETEXT, h).is_null() {
                        wrote_any = true;
                    }
                }
            }

            if let Some(png) = image_png {
                let name = "ClipHistoryPNG".encode_utf16().collect::<Vec<u16>>();
                let fmt = RegisterClipboardFormatW(name.as_ptr());
                if fmt != 0 {
                    let h = GlobalAlloc(GMEM_MOVEABLE, png.len() as u32);
                    if !h.is_null() {
                        let p = GlobalLock(h);
                        std::ptr::copy_nonoverlapping(
                            png.as_ptr(),
                            p as *mut u8,
                            png.len(),
                        );
                        GlobalUnlock(h);
                        if !SetClipboardData(fmt, h).is_null() {
                            wrote_any = true;
                        }
                    }
                }
            }

            CloseClipboard();
        }
        CoUninitialize();
        wrote_any
    }
}

// Convert a DIB / HBITMAP handle to a PNG blob + its dimensions.
fn dib_to_png(h: *mut std::os::raw::c_void) -> (Option<Vec<u8>>, Option<[u32; 2]>) {
    unsafe {
        let hdc = GetDC(std::ptr::null_mut());
        if hdc.is_null() {
            return (None, None);
        }
        let memdc = CreateCompatibleDC(hdc);

        // Determine size first.
        let mut binfo: BITMAPINFO = std::mem::zeroed();
        binfo.bmiHeader.biSize = std::mem::size_of::<BITMAPINFOHEADER>() as u32;
        binfo.bmiHeader.biBitCount = 24;
        binfo.bmiHeader.biCompression = BI_RGB;
        let _ = GetDIBits(
            hdc,
            h as HBITMAP,
            0,
            0,
            std::ptr::null_mut(),
            &binfo,
            DIB_RGB_COLORS,
        );
        let w = binfo.bmiHeader.biWidth.unsigned_abs();
        let hpx = binfo.bmiHeader.biHeight.unsigned_abs();
        if w == 0 || hpx == 0 {
            ReleaseDC(std::ptr::null_mut(), hdc);
            DeleteDC(memdc);
            return (None, None);
        }

        let row = ((w as usize * 24 + 31) / 32) * 4;
        let mut pixels = vec![0u8; row * hpx as usize];
        let _ = GetDIBits(
            hdc,
            h as HBITMAP,
            0,
            0xFFFFFFFF,
            pixels.as_mut_ptr() as *mut std::os::raw::c_void,
            &binfo,
            DIB_RGB_COLORS,
        );

        ReleaseDC(std::ptr::null_mut(), hdc);
        DeleteDC(memdc);

        // 24-bit BGR bottom-up → top-down for PNG.
        let mut topdown = vec![0u8; row * hpx as usize];
        for y in 0..hpx as usize {
            let src = (hpx as usize - 1 - y) * row;
            let dst = y * row;
            topdown[dst..dst + row].copy_from_slice(&pixels[src..src + row]);
        }
        let png = encode_png_bgr24(topdown, w, hpx, row);
        (Some(png), Some([w, hpx]))
    }
}

/// Encode a 24-bit BGR top-down raster into a PNG file (dependency-free).
fn encode_png_bgr24(data: Vec<u8>, width: u32, height: u32, row_stride: usize) -> Vec<u8> {
    let mut raw = Vec::with_capacity((row_stride + 1) * height as usize);
    for y in 0..height as usize {
        raw.push(0u8); // filter: none
        for x in 0..width as usize {
            let o = y * row_stride + x * 3;
            raw.push(data[o + 2]); // R
            raw.push(data[o + 1]); // G
            raw.push(data[o]);     // B
        }
    }
    let mut stream = Vec::new();
    stream.extend_from_slice(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]);

    let mut ihdr = Vec::new();
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.push(8); // bit depth
    ihdr.push(2); // truecolor RGB
    ihdr.push(0);
    ihdr.push(0);
    ihdr.push(0);
    png_chunk(&mut stream, b"IHDR", &ihdr);

    let compressed = zlib_stored(&raw);
    png_chunk(&mut stream, b"IDAT", &compressed);
    png_chunk(&mut stream, b"IEND", &[]);
    stream
}

fn png_chunk(out: &mut Vec<u8>, type_: &[u8; 4], data: &[u8]) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(type_);
    out.extend_from_slice(data);
    let mut crc = crc32_init_table();
    let c = crc32(&crc, type_);
    let c = crc32(&crc, data);
    out.extend_from_slice(&c.to_be_bytes());
}

// ----- zlib (stored blocks) + CRC32 ---------------------------------------

fn zlib_stored(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    out.push(0x78);
    out.push(0x01);
    let mut i = 0usize;
    while i < data.len() {
        let block_end = (i + 65535).min(data.len());
        let block = &data[i..block_end];
        let is_last = block_end == data.len();
        out.push(if is_last { 0x01 } else { 0x00 }); // BFINAL + BTYPE(stored)
        out.extend_from_slice(&(block.len() as u16).to_le_bytes());
        let nlen = (block.len() as u16) as u16;
        out.extend_from_slice(&(!nlen).to_le_bytes());
        out.extend_from_slice(block);
        i = block_end;
    }
    let a = adler32(data);
    out.extend_from_slice(&a.to_be_bytes());
    out
}

fn adler32(data: &[u8]) -> u32 {
    let mut a: u32 = 1;
    let mut b: u32 = 0;
    for &x in data {
        a = (a + x as u32) % 65521;
        b = (b + a) % 65521;
    }
    (b << 16) | a
}

fn crc32_init_table() -> [u32; 256] {
    let mut table = [0u32; 256];
    for i in 0..256u32 {
        let mut c = i;
        for _ in 0..8 {
            c = if c & 1 != 0 {
                0xEDB8_8320 ^ (c >> 1)
            } else {
                c >> 1
            };
        }
        table[i as usize] = c;
    }
    table
}

fn crc32(table: &[u32; 256], data: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &b in data {
        crc = table[((crc ^ b as u32) & 0xFF) as usize] ^ (crc >> 8);
    }
    crc ^ 0xFFFF_FFFF
}

/// Write a stored item back to the system clipboard (text and/or image).
pub fn set_clipboard(item: &crate::store::ClipItem) -> bool {
    let png = item.image_png_b64.as_ref().and_then(|b| base64_decode(b));
    let text = item.text.as_deref();
    write_clipboard(text, png.as_deref())
}

/// Name of the foreground process, for "source app" labeling.
pub fn current_app_name() -> Option<String> {
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.is_null() {
            return None;
        }
        let mut pid: u32 = 0;
        GetWindowThreadProcessId(hwnd, &mut pid);
        if pid == 0 {
            return None;
        }
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() {
            return None;
        }
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let r = QueryFullProcessImageNameW(h, 0, buf.as_mut_ptr(), &mut len);
        CloseHandle(h);
        if r == 0 || len == 0 {
            return None;
        }
        let path = String::from_utf16_lossy(&buf[..len as usize]);
        let name = std::path::Path::new(&path)
            .file_stem()
            .and_then(|s| s.to_str())
            .map(|s| s.to_string())
            .unwrap_or(path.clone());
        Some(name)
    }
}

/// Length (in wide chars) of a null-terminated wide string.
fn wstr_len(p: *const u16) -> usize {
    let mut i = 0usize;
    while !p.add(i).is_null() && unsafe { *p.add(i) != 0 } {
        i += 1;
    }
    i
}
