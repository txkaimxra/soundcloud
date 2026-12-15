use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::window::Color;
use tauri::{AppHandle, Manager, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindowBuilder};

static MINI_ACTIVE: AtomicBool = AtomicBool::new(false);
static WATCHER_STARTED: AtomicBool = AtomicBool::new(false);

fn default_volume() -> f64 {
    0.85
}

fn default_tb_bg() -> String {
    "#1c1c1c".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MiniPlayerState {
    pub title: String,
    pub artist: String,
    pub cover: String,
    pub is_playing: bool,
    pub liked: bool,
    pub progress: f64,
    #[serde(default = "default_volume")]
    pub volume: f64,
    pub accent: String,
    #[serde(default = "default_tb_bg")]
    pub taskbar_bg: String,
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
            volume: 0.85,
            accent: "#FA243C".to_string(),
            taskbar_bg: default_tb_bg(),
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
    pub taskbar_bg: Mutex<String>,
}

impl Default for MiniBridge {
    fn default() -> Self {
        Self {
            state: Mutex::new(MiniPlayerState::default()),
            commands: Mutex::new(Vec::new()),
            taskbar_bg: Mutex::new(default_tb_bg()),
        }
    }
}

#[cfg(windows)]
pub mod win_dock {
    use core::ffi::c_void;
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::Graphics::Dwm::{
        DwmSetWindowAttribute, DWMNCRP_DISABLED, DWMWA_NCRENDERING_POLICY,
    };
    use windows_sys::Win32::Graphics::Gdi::{GetDC, GetPixel, ReleaseDC};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FindWindowW, GetForegroundWindow, GetWindowLongPtrW, GetWindowRect,
        IsWindowVisible, SetWindowLongPtrW, SetWindowPos, GWL_EXSTYLE, GWL_STYLE, HWND_NOTOPMOST,
        HWND_TOPMOST, SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW,
        WS_BORDER, WS_CAPTION, WS_CLIPCHILDREN, WS_CLIPSIBLINGS, WS_DLGFRAME, WS_EX_NOACTIVATE,
        WS_EX_TOOLWINDOW, WS_POPUP, WS_SYSMENU, WS_THICKFRAME, WS_VISIBLE,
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
        pub tray_rect: RECT,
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
        let tray_height = (tray_rect.bottom - tray_rect.top).max(30);
        let tray_width = (tray_rect.right - tray_rect.left).max(800);

        // Находим точный правый край видимых левых кнопок (Пуск + Лупа/Task View)
        let mut max_left_btn_right: i32 = 0;
        for child_name in ["Start", "TrayButton"] {
            let cls = to_wide(child_name);
            let mut child = std::ptr::null_mut();
            loop {
                child = FindWindowExW(tray_hwnd, child, cls.as_ptr(), std::ptr::null());
                if child.is_null() {
                    break;
                }
                if IsWindowVisible(child) == 0 {
                    continue;
                }
                let mut r = RECT {
                    left: 0,
                    top: 0,
                    right: 0,
                    bottom: 0,
                };
                GetWindowRect(child, &mut r);
                let w = r.right - r.left;
                let rel_right = r.right - tray_rect.left;
                if w > 0 && rel_right > max_left_btn_right && rel_right < tray_width / 3 {
                    max_left_btn_right = rel_right;
                }
            }
        }

        let left_offset = if max_left_btn_right > 0 {
            max_left_btn_right
        } else {
            ((tray_height as f32) * 2.4) as i32
        };

        // Оптимальная ширина с учётом встроенного ползунка громкости
        let mut widget_width = (((tray_height as f32) * 10.3) as i32).clamp(376, 432);

        // Если иконки приложений отцентрированы (MSTaskSwWClass правее), не наезжаем на них
        let rebar_cls = to_wide("ReBarWindow32");
        let rebar = FindWindowExW(tray_hwnd, std::ptr::null_mut(), rebar_cls.as_ptr(), std::ptr::null());
        if !rebar.is_null() {
            let task_cls = to_wide("MSTaskSwWClass");
            let task_sw = FindWindowExW(rebar, std::ptr::null_mut(), task_cls.as_ptr(), std::ptr::null());
            if !task_sw.is_null() && IsWindowVisible(task_sw) != 0 {
                let mut tr = RECT {
                    left: 0,
                    top: 0,
                    right: 0,
                    bottom: 0,
                };
                GetWindowRect(task_sw, &mut tr);
                let task_rel_left = tr.left - tray_rect.left;
                let avail = task_rel_left - left_offset - 6;
                // Если есть выделенное пустое окно слева от центрированных иконок — аккуратно вписываемся в него
                if avail >= 300 && avail < widget_width {
                    widget_width = avail;
                }
            }
        }

        Ok(TaskbarGeometry {
            x: tray_rect.left + left_offset,
            y: tray_rect.top,
            width: widget_width,
            height: tray_height,
            tray_rect,
        })
    }

    /// Снимает реальный цвет фона панели задач Windows (с учётом Acrylic/прозрачности и обоев)
    pub unsafe fn sample_taskbar_rgb(slot: TaskbarGeometry) -> Option<(u8, u8, u8)> {
        let hdc = GetDC(std::ptr::null_mut());
        if hdc.is_null() {
            return None;
        }
        let tr = slot.tray_rect;
        let xs = [
            tr.left + 3,
            tr.left + 44,
            tr.left + 52,
            tr.left + 92,
            slot.x + slot.width + 6,
            slot.x + slot.width + 18,
            slot.x + slot.width + 30,
        ];
        let mut samples: Vec<(u8, u8, u8)> = Vec::with_capacity(14);
        for &x in &xs {
            if x > tr.left && x < tr.right - 220 {
                for dy in [3, 4] {
                    let y = tr.top + dy;
                    if y >= tr.top && y < tr.bottom {
                        let c = GetPixel(hdc, x, y);
                        if c != 0xFFFF_FFFF {
                            let r = (c & 0xFF) as u8;
                            let g = ((c >> 8) & 0xFF) as u8;
                            let b = ((c >> 16) & 0xFF) as u8;
                            samples.push((r, g, b));
                        }
                    }
                }
            }
        }
        ReleaseDC(std::ptr::null_mut(), hdc);

        if samples.len() < 4 {
            return None;
        }
        samples.sort_by_key(|&(r, g, b)| (r as u16) + (g as u16) + (b as u16));
        // Берём нижнюю треть медианы, чтобы игнорировать возможную подсветку hover на кнопке Пуск/Поиск
        Some(samples[samples.len() / 3])
    }

    /// Убирает системную 8px рамку WS_THICKFRAME и DWM-тень, делая окно ровно в высоту панели задач (40px)
    pub unsafe fn strip_frame_and_shadow(hwnd: HWND) {
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
        let clean_style = (style
            & !(WS_CAPTION | WS_THICKFRAME | WS_BORDER | WS_DLGFRAME | WS_SYSMENU))
            | WS_POPUP
            | WS_VISIBLE
            | WS_CLIPSIBLINGS
            | WS_CLIPCHILDREN;
        SetWindowLongPtrW(hwnd, GWL_STYLE, (clean_style as i32) as isize);

        let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        let new_ex = ex_style | (WS_EX_NOACTIVATE as isize) | (WS_EX_TOOLWINDOW as isize);
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, new_ex);

        let policy: i32 = DWMNCRP_DISABLED;
        let _ = DwmSetWindowAttribute(
            hwnd,
            DWMWA_NCRENDERING_POLICY as u32,
            &policy as *const i32 as *const c_void,
            std::mem::size_of::<i32>() as u32,
        );

        // На Windows 11 отключаем скругление углов, чтобы стык с панелью задач был бесшовным
        let corner_pref: i32 = 1; // DWMWCP_DONOTROUND
        let _ = DwmSetWindowAttribute(
            hwnd,
            33u32, // DWMWA_WINDOW_CORNER_PREFERENCE
            &corner_pref as *const i32 as *const c_void,
            std::mem::size_of::<i32>() as u32,
        );
    }

    pub unsafe fn apply_taskbar_style_and_pos(hwnd: HWND, slot: TaskbarGeometry, show: bool) {
        strip_frame_and_shadow(hwnd);
        let mut flags = SWP_NOACTIVATE | SWP_FRAMECHANGED;
        if show {
            flags |= SWP_SHOWWINDOW;
        }
        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            slot.x,
            slot.y,
            slot.width,
            slot.height,
            flags,
        );
    }

    /// Возвращает Some((r,g,b)), если панель задач видна и её цвет удалось замерить
    pub unsafe fn maintain_topmost_over_taskbar(hwnd: HWND) -> Option<(u8, u8, u8)> {
        let slot = match compute_taskbar_slot() {
            Ok(s) => s,
            Err(_) => return None,
        };

        // Не перекрываем полноэкранные игры и видео
        let fg = GetForegroundWindow();
        if !fg.is_null() {
            let tray_class = to_wide("Shell_TrayWnd");
            let tray_hwnd = FindWindowW(tray_class.as_ptr(), std::ptr::null());
            if !tray_hwnd.is_null() && fg != tray_hwnd && fg != hwnd {
                let mut fg_rect = RECT {
                    left: 0,
                    top: 0,
                    right: 0,
                    bottom: 0,
                };
                GetWindowRect(fg, &mut fg_rect);
                let tr = slot.tray_rect;
                if fg_rect.left <= tr.left
                    && fg_rect.top <= 0
                    && fg_rect.right >= tr.right
                    && fg_rect.bottom >= tr.bottom
                {
                    SetWindowPos(
                        hwnd,
                        HWND_NOTOPMOST,
                        0,
                        0,
                        0,
                        0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
                    );
                    return None;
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

        sample_taskbar_rgb(slot)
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
                        let sampled = unsafe { win_dock::maintain_topmost_over_taskbar(raw.0 as _) };
                        if let Some((r, g, b)) = sampled {
                            let hex = format!("#{:02x}{:02x}{:02x}", r, g, b);
                            let bridge = handle.state::<Arc<MiniBridge>>();
                            let mut changed = false;
                            if let Ok(mut guard) = bridge.taskbar_bg.lock() {
                                if *guard != hex {
                                    *guard = hex;
                                    changed = true;
                                }
                            }
                            if changed {
                                let _ = win.eval("window.__syncMini && window.__syncMini()");
                            }
                        }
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

    #[cfg(windows)]
    let init_rgb = unsafe { win_dock::sample_taskbar_rgb(slot) }.unwrap_or((28, 28, 28));
    #[cfg(not(windows))]
    let init_rgb = (28u8, 28u8, 28u8);

    {
        let bridge = app.state::<Arc<MiniBridge>>();
        if let Ok(mut bg) = bridge.taskbar_bg.lock() {
            *bg = format!("#{:02x}{:02x}{:02x}", init_rgb.0, init_rgb.1, init_rgb.2);
        };
    }

    if let Some(existing) = app.get_webview_window("taskbar-mini") {
        let currently_active = MINI_ACTIVE.load(Ordering::Relaxed);
        let target = show.unwrap_or(!currently_active);
        if target {
            MINI_ACTIVE.store(true, Ordering::Relaxed);
            #[cfg(windows)]
            {
                if let Ok(raw) = existing.hwnd() {
                    unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot, false) };
                }
                let _ = existing.set_size(PhysicalSize::new(slot.width as u32, slot.height as u32));
                let _ = existing.set_position(PhysicalPosition::new(slot.x, slot.y));
                let _ = existing.show();
                if let Ok(raw) = existing.hwnd() {
                    unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot, true) };
                }
            }
            #[cfg(not(windows))]
            {
                let _ = existing.show();
            }
            let _ = existing.eval("window.__syncMini && window.__syncMini()");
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

    // Создаём скрытым без тени (.shadow(false)), чтобы tao не добавлял 8px рамку WS_THICKFRAME и DWM-тень
    let win = WebviewWindowBuilder::new(
        &app,
        "taskbar-mini",
        WebviewUrl::App("mini.html".into()),
    )
    .title("SoundCloud+ Mini")
    .inner_size(412.0, 40.0)
    .decorations(false)
    .shadow(false)
    .transparent(false)
    .background_color(Color(init_rgb.0, init_rgb.1, init_rgb.2, 255))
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
            unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot, false) };
        }
        let _ = win.set_size(PhysicalSize::new(slot.width as u32, slot.height as u32));
        let _ = win.set_position(PhysicalPosition::new(slot.x, slot.y));
        let _ = win.show();
        if let Ok(raw) = win.hwnd() {
            unsafe { win_dock::apply_taskbar_style_and_pos(raw.0 as _, slot, true) };
        }
    }
    #[cfg(not(windows))]
    {
        let _ = win.show();
    }

    ensure_watcher(&app);
    Ok(true)
}
