//! Raw Win32 FFI (extern "system") so the build has no `windows`-crate version
//! drift and links straight against MinGW. Libraries are pulled in via the
//! `#[link]` attributes below.

#![allow(non_camel_case_types, dead_code)]

#[link(name = "user32")]
#[link(name = "gdi32")]
#[link(name = "kernel32")]
#[link(name = "shell32")]
#[link(name = "ole32")]
#[link(name = "advapi32")]

// ---- Primitive types ------------------------------------------------------
pub type HWND = *mut std::os::raw::c_void;
pub type HGLOBAL = *mut std::os::raw::c_void;
pub type HANDLE = *mut std::os::raw::c_void;
pub type HMENU = *mut std::os::raw::c_void;
pub type HICON = *mut std::os::raw::c_void;
pub type HBITMAP = *mut std::os::raw::c_void;
pub type HDC = *mut std::os::raw::c_void;
pub type HMODULE = *mut std::os::raw::c_void;
pub type HGDIOBJ = *mut std::os::raw::c_void;

// ---- Structures -----------------------------------------------------------
#[repr(C)]
pub struct POINT {
    pub x: i32,
    pub y: i32,
}

#[repr(C)]
pub struct RECT {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

#[repr(C)]
pub struct BITMAPINFOHEADER {
    pub biSize: u32,
    pub biWidth: i32,
    pub biHeight: i32,
    pub biPlanes: u16,
    pub biBitCount: u16,
    pub biCompression: u32,
    pub biSizeImage: u32,
    pub biXPelsPerMeter: i32,
    pub biYPelsPerMeter: i32,
    pub biClrUsed: u32,
    pub biClrImportant: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct RGBQUAD {
    pub rgbBlue: u8,
    pub rgbGreen: u8,
    pub rgbRed: u8,
    pub rgbReserved: u8,
}

#[repr(C)]
pub struct BITMAPINFO {
    pub bmiHeader: BITMAPINFOHEADER,
    pub bmiColors: [RGBQUAD; 1],
}

#[repr(C)]
pub struct MSG {
    pub hwnd: HWND,
    pub message: u32,
    pub wParam: usize,
    pub lParam: isize,
    pub time: u32,
    pub pt: POINT,
}

#[repr(C)]
pub struct WNDCLASSEXW {
    pub cbSize: u32,
    pub style: u32,
    pub lpfnWndProc: WNDPROC,
    pub cbClsExtra: i32,
    pub cbWndExtra: i32,
    pub hInstance: HMODULE,
    pub hIcon: HICON,
    pub hCursor: *mut std::os::raw::c_void,
    pub hbrBackground: *mut std::os::raw::c_void,
    pub lpszMenuName: *const u16,
    pub lpszClassName: *const u16,
    pub hIconSm: HICON,
}

pub type WNDPROC = extern "system" fn(HWND, u32, usize, isize) -> isize;

#[repr(C)]
pub struct NOTIFICON {
    pub cbSize: u32,
    pub hWnd: HWND,
    pub uID: u32,
    pub uFlags: u32,
    pub uCallbackMessage: u32,
    pub hIcon: HICON,
    pub szTip: [u16; 128],
    pub dwState: u32,
    pub dwStateMask: u32,
    pub szInfo: [u16; 256],
    pub uVersion: u32,
    pub szInfoTitle: [u16; 64],
    pub dwInfoFlags: u32,
    pub guidItem: [u8; 16],
}

// ---- Constants ------------------------------------------------------------
pub const CF_UNICODETEXT: u32 = 13;
pub const CF_BITMAP: u32 = 2;
pub const CF_DIB: u32 = 8;
pub const GMEM_MOVEABLE: u32 = 0x0002;

pub const SM_XVIRTUALSCREEN: u32 = 100;
pub const SM_YVIRTUALSCREEN: u32 = 101;
pub const SM_CXVIRTUALSCREEN: u32 = 112;
pub const SM_CYVIRTUALSCREEN: u32 = 113;

pub const NIM_ADD: u32 = 0;
pub const NIM_MODIFY: u32 = 1;
pub const NIM_DELETE: u32 = 2;
pub const NIF_MESSAGE: u32 = 1;
pub const NIF_ICON: u32 = 2;
pub const NIF_TIP: u32 = 4;
pub const NIN_SELECT: u32 = 0x0400;
pub const NIN_POPUPMENU: u32 = 0x0402;

pub const WM_APP: u32 = 0x8000;
pub const WM_COMMAND: u32 = 0x0111;
pub const WM_DESTROY: u32 = 0x0002;
pub const WM_TIMER: u32 = 0x0113;
pub const WM_CLOSE: u32 = 0x0005;

pub const WS_POPUP: u32 = 0x8000_0000;
pub const CS_HREDRAW: u32 = 0x0002;
pub const CW_USEDEFAULT: i32 = 0x8000_0000 as i32;
pub const SW_SHOWNORMAL: i32 = 1;

pub const MB_OK: u32 = 0;
pub const MB_OKCANCEL: u32 = 1;
pub const MB_YESNO: u32 = 4;
pub const MB_ICONWARNING: u32 = 0x30;
pub const MB_ICONINFORMATION: u32 = 0x40;
pub const IDOK: i32 = 1;
pub const IDCANCEL: i32 = 2;

pub const MF_STRING: u32 = 0x0;
pub const MF_SEPARATOR: u32 = 0x800;
pub const MF_CHECKED: u32 = 8;
pub const MFS_CHECKED: u32 = 8;
pub const MFS_UNCHECKED: u32 = 0;
pub const MFS_GRAYED: u32 = 0x80;

pub const DIB_RGB_COLORS: u32 = 0;
pub const BI_RGB: u32 = 0;
pub const BLACK_BRUSH: u32 = 4;

pub const GWL_STYLE: i32 = -16;
pub const GWL_EXSTYLE: i32 = -20;
pub const WS_CHILD: u32 = 0x4000_0000;
pub const WS_VISIBLE: u32 = 0x1000_0000;
pub const WS_CAPTION: u32 = 0x00C0_0000;
pub const WS_POPUP2: u32 = 0x8000_0000;
pub const WS_EX_DLGMODALFRAME: u32 = 0x0001;
pub const WS_EX_TOPMOST: u32 = 0x0000_0008;
pub const WS_EX_TOOLWINDOW: u32 = 0x0080;
pub const CS_SAVEBITS: u32 = 0x0200;
pub const CS_VREDRAW: u32 = 0x0001;

pub const IDI_APPLICATION: u32 = 32512;
pub const IDC_ARROW: u32 = 32512;
pub const IDC_32CLK: u32 = 32515;
pub const IDC_SCROLL: u32 = 32514;

pub const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;

// Tray command IDs.
pub const CM_COPY_FIRST: i32 = 1000;
pub const CM_PIN_FIRST: i32 = 2000;
pub const CM_DEL_FIRST: i32 = 3000;
pub const CM_SEARCH: i32 = 4000;
pub const CM_CLEAR: i32 = 4001;
pub const CM_CLEARALL: i32 = 4002;
pub const CM_QUIT: i32 = 4003;

// Timer / poll interval
pub const TIMER_ID: u32 = 1;

// COM init flags
pub const COINIT_APARTMENTTHREADED: u32 = 0x2;
pub const COINIT_MULTITHREADED: u32 = 0x0;

// ---- externs: user32 ------------------------------------------------------
extern "system" {
    pub fn RegisterClassExW(lpcWndClass: *const WNDCLASSEXW) -> u16;
    pub fn CreateWindowExW(
        dwExStyle: u32,
        lpClassName: *const u16,
        lpWindowName: *const u16,
        dwStyle: u32,
        x: i32,
        y: i32,
        nWidth: i32,
        nHeight: i32,
        hWndParent: HWND,
        hMenu: HMENU,
        hInstance: HMODULE,
        lpParam: *mut std::os::raw::c_void,
    ) -> HWND;
    pub fn ShowWindow(hWnd: HWND, nCmdShow: i32) -> u32;
    pub fn UpdateWindow(hWnd: HWND) -> i32;
    pub fn DestroyWindow(hWnd: HWND) -> i32;
    pub fn GetMessageW(lpMsg: *mut MSG, hWnd: HWND, wMsgFilterMin: u32, wMsgFilterMax: u32) -> i32;
    pub fn TranslateMessage(lpMsg: *const MSG) -> i32;
    pub fn DispatchMessageW(lpMsg: *const MSG) -> isize;
    pub fn DefWindowProcW(hWnd: HWND, uMsg: u32, wParam: usize, lParam: isize) -> isize;
    pub fn PostQuitMessage(nExitCode: i32);

    pub fn CreatePopupMenu() -> HMENU;
    pub fn DestroyMenu(hMenu: HMENU) -> i32;
    pub fn AppendMenuW(hMenu: HMENU, uFlags: u32, uIDAppend: usize, lpNewItem: *const u16) -> i32;
    pub fn TrackPopupMenu(
        hMenu: HMENU,
        uFlags: u32,
        x: i32,
        y: i32,
        nReserved: i32,
        hWnd: HWND,
        rcLimit: *const RECT,
    ) -> i32;
    pub fn GetMenuItemID(hMenu: HMENU, uPos: u32, fByPos: i32) -> i32;
    pub fn SetMenuItemBitmaps(
        hMenu: HMENU,
        uPosition: u32,
        uFlags: u32,
        hBitmapUnchecked: HBITMAP,
        hBitmapChecked: HBITMAP,
    ) -> u32;

    pub fn SendMessageW(hWnd: HWND, Msg: u32, wParam: usize, lParam: isize) -> isize;
    pub fn MessageBoxW(hWnd: HWND, lpText: *const u16, lpCaption: *const u16, uType: u32) -> i32;
    pub fn GetForegroundWindow() -> HWND;
    pub fn GetWindowThreadProcessId(hWnd: HWND, lpdwProcessId: *mut u32) -> u32;

    pub fn GetDC(hWnd: HWND) -> HDC;
    pub fn ReleaseDC(hWnd: HWND, hdc: HDC) -> i32;
    pub fn GetCursorPos(lpPoint: *mut POINT) -> i32;
    pub fn SetFocus(hWnd: HWND) -> HWND;

    pub fn GetClipboardFormatNameW(iFormat: u32, lpszFormatName: *mut u16, cchMaxCount: u32) -> u32;

    pub fn OpenClipboard(hWnd: HWND) -> i32;
    pub fn EmptyClipboard() -> i32;
    pub fn CloseClipboard() -> i32;
    pub fn GetClipboardData(uFormat: u32) -> HGLOBAL;
    pub fn SetClipboardData(uFormat: u32, hMem: HGLOBAL) -> HGLOBAL;
    pub fn IsClipboardFormatAvailable(uFormat: u32) -> i32;
    pub fn RegisterClipboardFormatW(lpszFormatName: *const u16) -> u32;

    pub fn GetSystemMetrics(nIndex: u32) -> i32;
    pub fn SetTimer(hWnd: HWND, nIDEvent: usize, uElapse: u32, lpTimerProc: *const std::os::raw::c_void) -> u32;
    pub fn KillTimer(hWnd: HWND, nIDEvent: usize) -> i32;
    pub fn GetLastError() -> u32;
    pub fn LoadImage(
        hInst: HMODULE,
        lpszName: *const u16,
        uType: u32,
        cxDesired: i32,
        cyDesired: i32,
        uLoadFlags: u32,
    ) -> HGDIOBJ;
}
pub const IMAGE_ICON: u32 = 1;
pub const LR_DEFAULTSIZE: u32 = 0x0040;
pub const LR_SHARED: u32 = 0x0080;
pub const WS_EX_CLIENTEDGE: u32 = 0x0002;
pub const EM_SETSEL: u32 = 0xB;
pub const WM_KEYDOWN: u32 = 0x0100;
pub const VK_RETURN: u32 = 0x0D;

// ---- externs: gdi32 -------------------------------------------------------
extern "system" {
    pub fn CreateCompatibleDC(hdc: HDC) -> HDC;
    pub fn DeleteDC(hdc: HDC) -> i32;
    pub fn DeleteObject(h: HGDIOBJ) -> i32;
    pub fn SelectObject(hdc: HDC, h: HGDIOBJ) -> HGDIOBJ;
    pub fn GetStockObject(iObj: u32) -> HGDIOBJ;
    pub fn GetDIBits(
        hdc: HDC,
        hbm: HBITMAP,
        StartScanLine: u32,
        cScanLines: u32,
        lpvBits: *mut std::os::raw::c_void,
        lpbi: *const BITMAPINFO,
        Usage: u32,
    ) -> i32;
    pub fn CreateIcon(hInstance: HMODULE, cxWidth: i32, cyWidth: i32) -> HICON;
}

// ---- externs: kernel32 ----------------------------------------------------
extern "system" {
    pub fn GlobalAlloc(uFlags: u32, dwBytes: u32) -> HGLOBAL;
    pub fn GlobalLock(hMem: HGLOBAL) -> *mut std::os::raw::c_void;
    pub fn GlobalUnlock(hMem: HGLOBAL) -> i32;
    pub fn GlobalFree(hMem: HGLOBAL) -> HGLOBAL;
    pub fn GetModuleHandleW(lpModuleName: *const u16) -> HMODULE;
}

// ---- externs: ole32 -------------------------------------------------------
extern "system" {
    pub fn CoInitializeEx(pvReserved: *mut std::os::raw::c_void, dwCoInit: u32) -> i32;
    pub fn CoUninitialize();
}

// ---- externs: shell32 -----------------------------------------------------
extern "system" {
    pub fn Shell_NotifyIconW(uMessage: u32, lpData: *const NOTIFICON) -> i32;
}

// ---- externs: advapi32 / psapi -------------------------------------------
extern "system" {
    pub fn OpenProcess(dwDesiredAccess: u32, bInheritHandle: i32, dwProcessId: u32) -> HANDLE;
    pub fn CloseHandle(hObject: HANDLE) -> i32;
}
#[link(name = "psapi")]
extern "system" {
    pub fn QueryFullProcessImageNameW(
        hProcess: HANDLE,
        dwFlags: u32,
        lpExeName: *mut u16,
        lpdwSize: *mut u32,
    ) -> i32;
}
