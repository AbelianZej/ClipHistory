//! Win32 system-tray icon, context menu, poll timer, and message loop.

use crate::clipboard;
use crate::store::{ClipItem, Store};
use crate::winapi::*;

/// The single app instance, reachable from the window proc.
static mut APP: *mut App = std::ptr::null_mut();

pub struct App {
    pub store: Store,
    pub hwnd: HWND,
    pub hicon: HICON,
    pub running: bool,
}

fn app() -> Option<*mut App> {
    unsafe {
        let p = APP;
        if p.is_null() {
            None
        } else {
            Some(p)
        }
    }
}

/// Dereference the global app (panics if not initialized).
fn app_mut() -> *mut App {
    unsafe { APP }
}

pub fn run() {
    unsafe {
        CoInitializeEx(std::ptr::null_mut(), COINIT_APARTMENTTHREADED);
    }

    let mut app = App {
        store: Store::new(),
        hwnd: std::ptr::null_mut(),
        hicon: std::ptr::null_mut(),
        running: true,
    };
    unsafe {
        APP = &mut app;
    }

    let hinstance = unsafe { GetModuleHandleW(std::ptr::null()) };

    // ---- window class ----
    let wc = WNDCLASSEXW {
        cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
        style: CS_HREDRAW | CS_VREDRAW,
        lpfnWndProc: wnd_proc,
        cbClsExtra: 0,
        cbWndExtra: 0,
        hInstance: hinstance,
        hIcon: std::ptr::null_mut(),
        hCursor: std::ptr::null_mut(),
        hbrBackground: std::ptr::null_mut(),
        lpszMenuName: std::ptr::null(),
        lpszClassName: wstr("ClipHistoryWindowClass").as_ptr(),
        hIconSm: std::ptr::null_mut(),
    };
    let atom = unsafe { RegisterClassExW(&wc) };
    if atom == 0 {
        eprintln!("RegisterClassExW failed: {}", unsafe { GetLastError() });
        return;
    }

    // ---- message-only hidden window ----
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_TOOLWINDOW,
            wstr("ClipHistoryWindowClass").as_ptr(),
            wstr("ClipHistory").as_ptr(),
            0,
            CW_USEDEFAULT,
            0,
            0,
            0,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            hinstance,
            std::ptr::null_mut(),
        )
    };
    if hwnd.is_null() {
        eprintln!("CreateWindowExW failed: {}", unsafe { GetLastError() });
        return;
    }

    let hicon = make_tray_icon();
    {
        let a = unsafe { &mut *APP };
        a.hwnd = hwnd;
        a.hicon = hicon;
    }
    add_tray_icon(hwnd, hicon, "ClipHistory");

    // ---- poll timer ----
    unsafe {
        SetTimer(hwnd, TIMER_ID as usize, 400, std::ptr::null());
    }

    // ---- message loop ----
    let mut msg = std::mem::zeroed::<MSG>();
    while unsafe { GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) } > 0 {
        unsafe {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    unsafe {
        KillTimer(hwnd, TIMER_ID as usize);
        remove_tray_icon(hwnd);
        PostQuitMessage(0);
    }
}

// ---- window proc ----------------------------------------------------------

extern "system" fn wnd_proc(hwnd: HWND, msg: u32, wparam: usize, lparam: isize) -> isize {
    match msg {
        WM_TIMER => {
            if wparam as u32 == TIMER_ID {
                if let Some(a) = app() {
                    let content = clipboard::read_clipboard();
                    unsafe {
                        (*a).store.ingest(content.text, content.image_png, content.image_size);
                        update_tray_tooltip(&(*a).store, (*a).hwnd, (*a).hicon);
                    }
                }
            }
            0
        }
        u if u == WM_APP => {
            let id = lparam as u32;
            if id == NIN_SELECT || id == NIN_POPUPMENU {
                popup_menu(hwnd);
            }
            0
        }
        WM_COMMAND => {
            handle_command(hwnd, wparam as i32);
            0
        }
        WM_DESTROY => {
            remove_tray_icon(hwnd);
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn handle_command(hwnd: HWND, id: i32) {
    let a = match app() {
        Some(a) => a,
        None => return,
    };
    let app = unsafe { &mut *a };
    let store = &mut app.store;

    if id == CM_QUIT {
        remove_tray_icon(hwnd);
        app.running = false;
        unsafe { DestroyWindow(hwnd) };
        return;
    }
    if id == CM_CLEAR {
        store.clear_unpinned();
        return;
    }
    if id == CM_CLEARALL {
        let confirm = unsafe {
            MessageBoxW(
                hwnd,
                wstr("确定清除全部历史（包括已固定项）？").as_ptr(),
                wstr("ClipHistory").as_ptr(),
                MB_YESNO | MB_ICONWARNING,
            )
        };
        if confirm == IDOK {
            store.clear_all();
        }
        return;
    }
    if id == CM_SEARCH {
        let q = prompt_search(hwnd, &store.query);
        store.set_query(&q);
        return;
    }

    // Copy an item (index into the *filtered, visible* list).
    if id >= CM_COPY_FIRST {
        let i = (id - CM_COPY_FIRST) as usize;
        let visible = store.visible_items();
        if i < visible.len() {
            let target_id = visible[i].id.clone();
            if let Some(idx) = store.items.iter().position(|x| x.id == target_id) {
                store.copy_back(&store.items[idx]);
            }
        }
    }
}

// ---- menu -----------------------------------------------------------------

fn popup_menu(hwnd: HWND) {
    let a = match app() {
        Some(a) => a,
        None => return,
    };
    let store = unsafe { &(*a).store };

    let hmenu = unsafe { CreatePopupMenu() };
    if hmenu.is_null() {
        return;
    }

    let pinned: Vec<&ClipItem> = store.pinned();
    let visible: Vec<&ClipItem> = store.visible_items();
    let mut next_index = 0usize;

    for item in pinned.iter().chain(visible.iter().filter(|i| !i.is_pinned)) {
        let label = menu_label(item);
        let cid = CM_COPY_FIRST + next_index as i32;
        unsafe {
            AppendMenuW(hmenu, MF_STRING, cid as usize, wstr(&label).as_ptr());
        }
        next_index += 1;
    }

    unsafe {
        AppendMenuW(hmenu, MF_SEPARATOR, 0, std::ptr::null());
        AppendMenuW(hmenu, MF_STRING, CM_SEARCH as usize, wstr("🔍 搜索").as_ptr());
        AppendMenuW(hmenu, MF_STRING, CM_CLEAR as usize, wstr("🧹 清除未固定").as_ptr());
        AppendMenuW(hmenu, MF_STRING, CM_CLEARALL as usize, wstr("⚠️ 全部清除").as_ptr());
        AppendMenuW(hmenu, MF_STRING, CM_QUIT as usize, wstr("退出 ClipHistory").as_ptr());

        let mut pt = POINT { x: 0, y: 0 };
        GetCursorPos(&mut pt);
        TrackPopupMenu(hmenu, 0, pt.x, pt.y, 0, hwnd, std::ptr::null());
        DestroyMenu(hmenu);
    }
}

fn menu_label(item: &ClipItem) -> String {
    let pin = if item.is_pinned { "★" } else { " " };
    let rel = relative_time(item.timestamp);
    let src = item.source_app.as_deref().unwrap_or("?");
    let preview = item.preview();
    format!("{pin} {preview}   ⏱{rel}  {src}")
}

/// A modal search prompt using a small edit-box window. Returns the entered
/// text (empty string cancels / clears the filter).
fn prompt_search(hwnd: HWND, initial: &str) -> String {
    unsafe {
        let hinstance = GetModuleHandleW(std::ptr::null());

        // Register a transient input class.
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_HREDRAW | CS_VREDRAW,
            lpfnWndProc: input_wnd_proc,
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: hinstance,
            hIcon: std::ptr::null_mut(),
            hCursor: std::ptr::null_mut(),
            hbrBackground: GetStockObject(BLACK_BRUSH),
            lpszMenuName: std::ptr::null(),
            lpszClassName: wstr("ClipHistoryInputDlg").as_ptr(),
            hIconSm: std::ptr::null_mut(),
        };
        let _ = RegisterClassExW(&wc);

        // Dialog frame.
        let dlg = CreateWindowExW(
            WS_EX_DLGMODALFRAME | WS_EX_TOPMOST,
            wstr("ClipHistoryInputDlg").as_ptr(),
            wstr("搜索历史").as_ptr(),
            WS_CAPTION | WS_POPUP2,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            340,
            130,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            hinstance,
            std::ptr::null_mut(),
        );
        if dlg.is_null() {
            return initial.to_string();
        }
        ShowWindow(dlg, SW_SHOWNORMAL);

        // Edit control.
        let edit = CreateWindowExW(
            WS_EX_CLIENTEDGE,
            wstr("EDIT").as_ptr(),
            wstr(initial).as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_CAPTION,
            12,
            12,
            316,
            26,
            dlg,
            std::ptr::null_mut(),
            hinstance,
            std::ptr::null_mut(),
        );
        if !edit.is_null() {
            SetFocus(edit);
        }
        // Button row.
        // Assign fixed control IDs so WM_COMMAND identifies which button was hit.
        const OK_ID: i32 = 100;
        const CANCEL_ID: i32 = 101;
        let ok_btn = CreateWindowExW(
            0,
            wstr("BUTTON").as_ptr(),
            wstr("确定").as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_CAPTION,
            196,
            48,
            62,
            26,
            dlg,
            OK_ID as HMENU,
            hinstance,
            std::ptr::null_mut(),
        );
        let cancel_btn = CreateWindowExW(
            0,
            wstr("BUTTON").as_ptr(),
            wstr("取消").as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_CAPTION,
            268,
            48,
            62,
            26,
            dlg,
            CANCEL_ID as HMENU,
            hinstance,
            std::ptr::null_mut(),
        );
        let _ = (ok_btn, cancel_btn);

        // Local message loop until the dialog is destroyed.
        let mut msg = std::mem::zeroed::<MSG>();
        let mut chosen: Option<String> = None;
        loop {
            let r = unsafe { GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) };
            if r <= 0 {
                break;
            }
            if msg.message == WM_COMMAND {
                let id = (msg.wParam as i32) & 0xffff;
                let code = (msg.wParam >> 16) as i32;
                // BN_CLICKED = 0
                if code == 0 {
                    if id == OK_ID {
                        chosen = Some(unsafe { read_edit_text(edit) });
                    } else if id == CANCEL_ID {
                        chosen = None; // cancel → clear search
                    }
                    unsafe {
                        DestroyWindow(dlg);
                    }
                    break;
                }
            }
            if msg.message == WM_CLOSE && msg.hwnd == dlg {
                unsafe {
                    DestroyWindow(dlg);
                }
                break;
            }
            unsafe {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }

        match chosen {
            Some(t) => t,
            None => String::new(), // cleared on cancel
        }
    }
}

/// Read the text of an EDIT control into a String.
unsafe fn read_edit_text(edit: HWND) -> String {
    let mut buf = vec![0u16; 4096];
    let n = SendMessageW(edit, 0x00D0 /* WM_GETTEXTLENGTH */, 0, 0) as usize;
    if n > 0 {
        let n = n.min(buf.len() - 1);
        SendMessageW(edit, 0x000D /* WM_GETTEXT */, n as usize, buf.as_mut_ptr() as isize);
        return String::from_utf16_lossy(&buf[..n]);
    }
    String::new()
}

/// WndProc for the search input dialog.
extern "system" fn input_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) -> isize {
    if msg == WM_KEYDOWN {
        if wparam as u32 == VK_RETURN {
            unsafe {
                DestroyWindow(hwnd);
            }
            return 0;
        }
        if wparam as u32 == 0x1B /* ESC */ {
            unsafe {
                DestroyWindow(hwnd);
            }
            return 0;
        }
    }
    if msg == WM_CLOSE {
        unsafe {
            DestroyWindow(hwnd);
        }
        return 0;
    }
    DefWindowProcW(hwnd, msg, wparam, lparam)
}

// ---- tray icon ------------------------------------------------------------

fn add_tray_icon(hwnd: HWND, hicon: HICON, tip: &str) {
    unsafe {
        let mut ni = zero_notificon();
        ni.hWnd = hwnd;
        ni.uID = 1;
        ni.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        ni.uCallbackMessage = WM_APP;
        ni.hIcon = hicon;
        fill_tip(&mut ni.szTip, tip);
        let _ = Shell_NotifyIconW(NIM_ADD, &ni);
    }
}

fn update_tray_tooltip(store: &Store, hwnd: HWND, hicon: HICON) {
    let n = store.items.len();
    let tip = format!("ClipHistory · {n} 条");
    unsafe {
        let mut ni = zero_notificon();
        ni.hWnd = hwnd;
        ni.uID = 1;
        ni.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        ni.uCallbackMessage = WM_APP;
        ni.hIcon = hicon;
        fill_tip(&mut ni.szTip, &tip);
        let _ = Shell_NotifyIconW(NIM_MODIFY, &ni);
    }
}

fn remove_tray_icon(hwnd: HWND) {
    unsafe {
        let mut ni = zero_notificon();
        ni.hWnd = hwnd;
        ni.uID = 1;
        ni.uFlags = NIF_MESSAGE;
        ni.uCallbackMessage = WM_APP;
        let _ = Shell_NotifyIconW(NIM_DELETE, &ni);
    }
}

fn zero_notificon() -> NOTIFICON {
    NOTIFICON {
        cbSize: std::mem::size_of::<NOTIFICON>() as u32,
        hWnd: std::ptr::null_mut(),
        uID: 0,
        uFlags: 0,
        uCallbackMessage: 0,
        hIcon: std::ptr::null_mut(),
        szTip: [0u16; 128],
        dwState: 0,
        dwStateMask: 0,
        szInfo: [0u16; 256],
        uVersion: 0,
        szInfoTitle: [0u16; 64],
        dwInfoFlags: 0,
        guidItem: [0u8; 16],
    }
}

fn fill_tip(dst: &mut [u16; 128], s: &str) {
    let w = wstr(s);
    let n = w.len().min(127);
    dst[..n].copy_from_slice(&w[..n]);
    dst[n] = 0;
}

fn make_tray_icon() -> HICON {
    unsafe {
        let hinstance = GetModuleHandleW(std::ptr::null());
        LoadImage(
            hinstance,
            std::ptr::null(),
            IMAGE_ICON,
            0,
            0,
            LR_DEFAULTSIZE | LR_SHARED,
        ) as HICON
    }
}

// ---- helpers --------------------------------------------------------------

fn wstr(s: &str) -> Vec<u16> {
    s.encode_utf16().collect()
}

fn relative_time(unix: f64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0);
    let dt = (now - unix).max(0.0);
    if dt < 5.0 {
        "刚刚".to_string()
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
