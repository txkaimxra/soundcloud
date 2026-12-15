use std::sync::atomic::{AtomicBool, Ordering};
use tauri::{AppHandle, Manager, WebviewUrl, WebviewWindowBuilder};

static MINI_ACTIVE: AtomicBool = AtomicBool::new(false);
static WATCHER_STARTED: AtomicBool = AtomicBool::new(false);

#[cfg(windows)]
mod win_dock {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FindWindowW, GetForegroundWindow, GetWindowLongPtrW, GetWindowRect,
        SetWindowLongPtrW, SetWindowPos, GWL_EXSTYLE, HWND_TOPMOST, SWP_NOACTIVATE, SWP_NOMOVE,
        SWP_NOSIZE, SWP_SHOWWINDOW, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW,
    };

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(Some(0)).collect()
    }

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

        // Правый край кнопки Пуск + Поиска (лупы), чтобы сидеть строго справа от лупы
        let mut left_offset: i32 = ((tray_height as f32) * 2.55) as i32; // ~102px при 40px панели
        let rebar_class = to_wide("ReBarWindow32");
        let rebar_hwnd = FindWindowExW(
            tray_hwnd,
            std::ptr::null_mut(),
            rebar_class.as_ptr(),
            std::ptr::null(),
        );
        if !rebar_hwnd.is_null() {
            let mut rebar_rect = RECT {
                left: 0,
                top: 0,
                right: 0,
                bottom: 0,
            };
            GetWindowRect(rebar_hwnd, &mut rebar_rect);
            let rel_x = rebar_rect.left - tray_rect.left;
            if rel_x > 40 && rel_x < tray_width / 2 {
                left_offset = rel_x + 4;
            }
        }

        let widget_width = (((tray_height as f32) * 8.4) as i32).clamp(290, 390);

        Ok(TaskbarGeometry {
            x: tray_rect.left + left_offset,
            y: tray_rect.top,
            width: widget_width,
            height: tray_height,
        })
    }

    pub unsafe fn position_over_taskbar(hwnd: HWND) -> Result<(), String> {
        let slot = compute_taskbar_slot()?;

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
        Ok(())
    }

    pub unsafe fn keep_on_top(hwnd: HWND) {
        // Если поверх экрана полноэкранная игра/видео — не поднимаем виджет поверх неё
        let fg = GetForegroundWindow();
        if !fg.is_null() {
            let tray_class = to_wide("Shell_TrayWnd");
            let tray_hwnd = FindWindowW(tray_class.as_ptr(), std::ptr::null());
            if !tray_hwnd.is_null() {
                let mut tray_rect = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                let mut fg_rect = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(tray_hwnd, &mut tray_rect);
                GetWindowRect(fg, &mut fg_rect);
                let screen_h = tray_rect.bottom;
                let screen_w = tray_rect.right - tray_rect.left;
                let fg_w = fg_rect.right - fg_rect.left;
                let fg_h = fg_rect.bottom - fg_rect.top;
                // Полноэкранное окно перекрывает весь экран включая панель задач
                if fg != tray_hwnd && fg_w >= screen_w && fg_h >= screen_h && fg_rect.top <= 0 {
                    return;
                }
            }
        }

        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            0,
            0,
            0,
            0,
            SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE,
        );
    }
}

fn ensure_watcher(app: &AppHandle) {
    if WATCHER_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    let handle = app.clone();
    tauri::async_runtime::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_millis(450));
        loop {
            interval.tick().await;
            if !MINI_ACTIVE.load(Ordering::Relaxed) {
                continue;
            }
            if let Some(win) = handle.get_webview_window("taskbar-mini") {
                if win.is_visible().unwrap_or(false) {
                    #[cfg(windows)]
                    {
                        if let Ok(raw) = win.hwnd() {
                            unsafe { win_dock::keep_on_top(raw.0 as _) };
                        }
                    }
                }
            }
        }
    });
}

pub fn toggle_taskbar_mini(app: &AppHandle, show: Option<bool>) -> Result<bool, String> {
    if let Some(existing) = app.get_webview_window("taskbar-mini") {
        let currently_visible = existing.is_visible().unwrap_or(false);
        let target = show.unwrap_or(!currently_visible);
        if target {
            MINI_ACTIVE.store(true, Ordering::Relaxed);
            #[cfg(windows)]
            {
                if let Ok(raw) = existing.hwnd() {
                    let _ = unsafe { win_dock::position_over_taskbar(raw.0 as _) };
                }
            }
            let _ = existing.show();
            ensure_watcher(app);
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
        app,
        "taskbar-mini",
        WebviewUrl::App("mini.html".into()),
    )
    .title("SoundCloud+ Mini")
    .inner_size(336.0, 40.0)
    .decorations(false)
    .transparent(false)
    .resizable(false)
    .skip_taskbar(true)
    .always_on_top(true)
    .focused(false)
    .visible(false)
    .build()
    .map_err(|e| format!("Не удалось создать мини-плеер: {}", e))?;

    MINI_ACTIVE.store(true, Ordering::Relaxed);
    #[cfg(windows)]
    {
        if let Ok(raw) = win.hwnd() {
            let _ = unsafe { win_dock::position_over_taskbar(raw.0 as _) };
        }
    }
    let _ = win.show();
    ensure_watcher(app);
    Ok(true)
}
