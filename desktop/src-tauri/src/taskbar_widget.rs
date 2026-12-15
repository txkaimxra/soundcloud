use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use tauri::{AppHandle, Manager, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindowBuilder};

static MINI_ACTIVE: AtomicBool = AtomicBool::new(false);
static WATCHER_STARTED: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MiniPlayerState {
    pub title: String,
    pub artist: String,
    pub cover: String,
    pub is_playing: bool,
    pub liked: bool,
    pub progress: f64,
    pub accent: String,
}

impl Default for MiniPlayerState {
    fn default() -> Self {
        Self {
            title: "Не исполняется".to_string(),
            artist: "SoundCloud+".to_string(),
            cover: String::new(),
            is_playing: false,
            liked: false,
            progress: 0.0,
            accent: "#FA243C".to_string(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MiniCommand {
    pub cmd: String,
    pub fraction: Option<f64>,
}

pub struct MiniBridge {
    pub state: Mutex<MiniPlayerState>,
    pub commands: Mutex<Vec<MiniCommand>>,
}

impl Default for MiniBridge {
    fn default() -> Self {
        Self {
            state: Mutex::new(MiniPlayerState::default()),
            commands: Mutex::new(Vec::new()),
        }
    }
}

#[cfg(windows)]
pub mod win_dock {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FindWindowW, GetForegroundWindow, GetWindowLongPtrW, GetWindowRect,
        SetWindowLongPtrW, SetWindowPos, GWL_EXSTYLE, HWND_TOPMOST, SWP_NOACTIVATE, SWP_SHOWWINDOW,
        WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW,
    };

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(Some(0)).collect()
    }

    #[derive(Clone, Copy)]
    pub struct TaskbarGeometry {
        pub x: i32,
        pub y: i32,
        pub width: i32,
        pub height: i32,
    }

    pub unsafe fn compute_taskbar_slot() -> Result<TaskbarGeometry, String> {
        let tray_class = to_wide("Shell_TrayWnd");
        let tray_hwnd = FindWindowW(tray_class.as_ptr(), std::ptr::null());
        if tray_hwnd.is_null() {
            return Err("Не найдена панель задач Windows (Shell_TrayWnd)".to_string());
        }

        let mut tray_rect = RECT {
            left: 0,
            top: 0,
            right: 0,
            bottom: 0,
        };
        GetWindowRect(tray_hwnd, &mut tray_rect);
        let tray_height = (tray_rect.bottom - tray_rect.top).max(36);
        let tray_width = (tray_rect.right - tray_rect.left).max(800);

        // Ищем конец левого блока (Пуск + Лупа), чтобы встать сразу справа от лупы
        let mut left_offset: i32 = ((tray_height as f32) * 2.45) as i32; // ~98px при 40px панели
        for child_name in ["TrayButton", "Start"] {
            let cls = to_wide(child_name);
            let mut child = std::ptr::null_mut();
            loop {
                child = FindWindowExW(tray_hwnd, child, cls.as_ptr(), std::ptr::null());
                if child.is_null() {
                    break;
                }
                let mut r = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(child, &mut r);
                let rel_right = r.right - tray_rect.left;
                if rel_right > left_offset && rel_right < tray_width / 3 {
                    left_offset = rel_right + 6;
                }
            }
        }

        let widget_width = (((tray_height as f32) * 8.5) as i32).clamp(300, 390);

        Ok(TaskbarGeometry {
            x: tray_rect.left + left_offset,
            y: tray_rect.top,
            width: widget_width,
            height: tray_height,
        })
    }

    pub unsafe fn apply_taskbar_style_and_pos(hwnd: HWND, slot: TaskbarGeometry) {
        let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        let new_ex = ex_style | (WS_EX_NOACTIVATE as isize) | (WS_EX_TOOLWINDOW as isize);
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, new_ex);

        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            slot.x,
            slot.y,
            slot.width,
            slot.height,
            SWP_NOACTIVATE | SWP_SHOWWINDOW,
        );
    }

    pub unsafe fn maintain_topmost_over_taskbar(hwnd: HWND) {
        let slot = match compute_taskbar_slot() {
            Ok(s) => s,
            Err(_) => return,
        };

        // Не перекрываем полноэкранные игры и видео
        let fg = GetForegroundWindow();
        if !fg.is_null() {
            let tray_class = to_wide("Shell_TrayWnd");
            let tray_hwnd = FindWindowW(tray_class.as_ptr(), std::ptr::null());
            if !tray_hwnd.is_null() && fg != tray_hwnd && fg != hwnd {
                let mut tray_rect = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                let mut fg_rect = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(tray_hwnd, &mut tray_rect);
                GetWindowRect(fg, &mut fg_rect);
                let screen_h = tray_rect.bottom;
                let screen_w = tray_rect.right - tray_rect.left;
                let fg_w = fg_rect.right - fg_rect.left;
                let fg_h = fg_rect.bottom - fg_rect.top;
                if fg_w >= screen_w && fg_h >= screen_h && fg_rect.top <= 0 {
                    return;
                }
            }
        }

        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            slot.x,
            slot.y,
            slot.width,
            slot.height,
            SWP_NOACTIVATE,
        );
    }
}

fn ensure_watcher(app: &AppHandle) {
    if WATCHER_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    let handle = app.clone();
    tauri::async_runtime::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_millis(350));
        loop {
            interval.tick().await;
            if !MINI_ACTIVE.load(Ordering::Relaxed) {
                continue;
            }
            if let Some(win) = handle.get_webview_window("taskbar-mini") {
                #[cfg(windows)]
                {
                    if let Ok(raw) = win.hwnd() {
                        unsafe { win_dock::maintain_topmost_over_taskbar(raw.0 as _) };
                    }
                }
            }
        }
    });
}

/// ВАЖНО: функция строго async, чтобы создание WebView2 на Windows шло вне главного UI-потока без дедлока!
pub async fn toggle_taskbar_mini_async(app: AppHandle, show: Option<bool>) -> Result<bool, String> {
    #[cfg(windows)]
    let slot = unsafe { win_dock::compute_taskbar_slot()? };
    #[cfg(not(windows))]
    let (slot_x, slot_y, slot_w, slot_h) = (100, 900, 340, 40);

    if let Some(existing) = app.get_webview_window("taskbar-mini") {
        let currently_active = MINI_ACTIVE.load(Ordering::Relaxed);
        let target = show.unwrap_or(!currently_active);
        if target {
            MINI_ACTIVE.store(true, Ordering::Relaxed);
            let _ = existing.show();
            #[cfg(windows)]
            {
                let _ = existing.set_size(PhysicalSize::new(slot.width as u32, slot.height as u32));
                let _ = existing.set_position(PhysicalPosition::new(slot.x, slot.y));
                if let Ok(raw) = existing.hwnd() {
                    unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot) };
                }
            }
            ensure_watcher(&app);
            return Ok(true);
        } else {
            MINI_ACTIVE.store(false, Ordering::Relaxed);
            let _ = existing.hide();
            return Ok(false);
        }
    }

    if show == Some(false) {
        MINI_ACTIVE.store(false, Ordering::Relaxed);
        return Ok(false);
    }

    let win = WebviewWindowBuilder::new(
        &app,
        "taskbar-mini",
        WebviewUrl::App("mini.html".into()),
    )
    .title("SoundCloud+ Mini")
    .inner_size(340.0, 40.0)
    .decorations(false)
    .transparent(false)
    .resizable(false)
    .skip_taskbar(true)
    .always_on_top(true)
    .focused(false)
    .visible(true)
    .build()
    .map_err(|e| format!("Не удалось создать мини-плеер: {}", e))?;

    MINI_ACTIVE.store(true, Ordering::Relaxed);

    #[cfg(windows)]
    {
        let _ = win.set_size(PhysicalSize::new(slot.width as u32, slot.height as u32));
        let _ = win.set_position(PhysicalPosition::new(slot.x, slot.y));
        if let Ok(raw) = win.hwnd() {
            unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot) };
        }
    }

    ensure_watcher(&app);
    Ok(true)
}
