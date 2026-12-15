use tauri::{AppHandle, Manager, WebviewUrl, WebviewWindowBuilder};

#[cfg(windows)]
mod win_dock {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FindWindowW, GetWindowLongPtrW, GetWindowRect, SetParent, SetWindowLongPtrW,
        SetWindowPos, GWL_EXSTYLE, GWL_STYLE, HWND_TOP, SWP_NOACTIVATE, SWP_SHOWWINDOW, WS_CHILD,
        WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_POPUP,
    };

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(Some(0)).collect()
    }

    pub unsafe fn dock_to_taskbar(hwnd: HWND) -> Result<(), String> {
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

        // Определяем правый край кнопки Пуск / Поиска, чтобы встать аккуратно сразу справа от лупы
        let mut left_offset: i32 = ((tray_height as f32) * 2.55) as i32; // ~102px при 40px панели
        let rebar_class = to_wide("ReBarWindow32");
        let rebar_hwnd = FindWindowExW(tray_hwnd, std::ptr::null_mut(), rebar_class.as_ptr(), std::ptr::null());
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

        // Превращаем окно в дочерний элемент панели задач без перехвата фокуса
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE);
        let new_style = (style & !(WS_POPUP as isize)) | (WS_CHILD as isize);
        SetWindowLongPtrW(hwnd, GWL_STYLE, new_style);

        let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        let new_ex = ex_style | (WS_EX_NOACTIVATE as isize) | (WS_EX_TOOLWINDOW as isize);
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, new_ex);

        SetParent(hwnd, tray_hwnd);
        SetWindowPos(
            hwnd,
            HWND_TOP,
            left_offset,
            0,
            widget_width,
            tray_height,
            SWP_NOACTIVATE | SWP_SHOWWINDOW,
        );

        Ok(())
    }
}

pub fn toggle_taskbar_mini(app: &AppHandle, show: Option<bool>) -> Result<bool, String> {
    if let Some(existing) = app.get_webview_window("taskbar-mini") {
        let currently_visible = existing.is_visible().unwrap_or(false);
        let target = show.unwrap_or(!currently_visible);
        if target {
            #[cfg(windows)]
            {
                if let Ok(raw) = existing.hwnd() {
                    let _ = unsafe { win_dock::dock_to_taskbar(raw.0 as _) };
                }
            }
            let _ = existing.show();
            return Ok(true);
        } else {
            let _ = existing.hide();
            return Ok(false);
        }
    }

    if show == Some(false) {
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
    .transparent(true)
    .resizable(false)
    .skip_taskbar(true)
    .always_on_top(true)
    .focused(false)
    .build()
    .map_err(|e| format!("Не удалось создать мини-плеер: {}", e))?;

    #[cfg(windows)]
    {
        if let Ok(raw) = win.hwnd() {
            let _ = unsafe { win_dock::dock_to_taskbar(raw.0 as _) };
        }
    }
    let _ = win.show();
    Ok(true)
}
