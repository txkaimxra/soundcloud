mod config;
mod discord_rpc;
mod remote_connect;
mod single_instance;
mod soundcloud;
mod stream_proxy;
mod taskbar_widget;

use config::AppConfig;
use discord_rpc::{DiscordPresencePayload, DiscordRpcState};
use remote_connect::{ConnectInfo, RemoteConnectState};
use serde_json::Value;
use soundcloud::{AudioSourceCandidate, PingResult, ResolvedStream, SoundCloudState};
use std::sync::Arc;
use taskbar_widget::{MiniBridge, MiniCommand, MiniPlayerState};
use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    AppHandle, Manager, State, WebviewWindow,
};

#[tauri::command]
async fn get_config(state: State<'_, Arc<SoundCloudState>>) -> Result<AppConfig, String> {
    Ok(state.config.read().await.clone())
}

#[tauri::command]
async fn save_config(
    cfg: AppConfig,
    state: State<'_, Arc<SoundCloudState>>,
    connect_state: State<'_, Arc<RemoteConnectState>>,
) -> Result<AppConfig, String> {
    cfg.save()?;
    state.rebuild_client(&cfg).await?;
    connect_state
        .refresh_credentials(&cfg.oauth_token, &cfg.connect_code)
        .await;
    *state.config.write().await = cfg.clone();
    *state.current_user_id.write().await = None;
    Ok(cfg)
}

#[tauri::command]
async fn get_proxy_port(state: State<'_, Arc<SoundCloudState>>) -> Result<u16, String> {
    Ok(*state.proxy_port.read().await)
}

#[tauri::command]
async fn check_ping(state: State<'_, Arc<SoundCloudState>>) -> Result<PingResult, String> {
    Ok(state.check_ping().await)
}

#[tauri::command]
async fn sc_get_me(state: State<'_, Arc<SoundCloudState>>) -> Result<Value, String> {
    state.get_me().await
}

#[tauri::command]
async fn sc_get_likes(state: State<'_, Arc<SoundCloudState>>) -> Result<Vec<Value>, String> {
    state.get_likes().await
}

#[tauri::command]
async fn sc_get_playlists(state: State<'_, Arc<SoundCloudState>>) -> Result<Vec<Value>, String> {
    state.get_playlists().await
}

#[tauri::command]
async fn sc_get_playlist_tracks(
    playlist_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Vec<Value>, String> {
    state.get_playlist_tracks(playlist_id).await
}

#[tauri::command]
async fn sc_get_stream(state: State<'_, Arc<SoundCloudState>>) -> Result<Vec<Value>, String> {
    state.get_stream().await
}

#[tauri::command]
async fn sc_get_followings(state: State<'_, Arc<SoundCloudState>>) -> Result<Vec<Value>, String> {
    state.get_followings().await
}

#[tauri::command]
async fn sc_get_related(
    track_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Vec<Value>, String> {
    state.get_related(track_id).await
}

#[tauri::command]
async fn sc_search(
    query: String,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.search_all(&query).await
}

#[tauri::command]
async fn sc_get_artist_profile(
    user_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.get_artist_profile(user_id).await
}

#[tauri::command]
async fn sc_toggle_like(
    track_id: i64,
    like: bool,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<(), String> {
    state.toggle_like(track_id, like).await
}

#[tauri::command]
async fn sc_toggle_playlist_like(
    playlist_id: i64,
    like: bool,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<(), String> {
    state.toggle_playlist_like(playlist_id, like).await
}

#[tauri::command]
async fn sc_create_playlist(
    title: String,
    is_private: bool,
    track_ids: Vec<i64>,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.create_playlist(&title, is_private, track_ids).await
}

#[tauri::command]
async fn sc_add_track_to_playlist(
    playlist_id: i64,
    track_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.add_track_to_playlist(playlist_id, track_id).await
}

#[tauri::command]
async fn sc_remove_track_from_playlist(
    playlist_id: i64,
    track_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state
        .remove_track_from_playlist(playlist_id, track_id)
        .await
}

#[tauri::command]
async fn sc_rename_playlist(
    playlist_id: i64,
    title: String,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.rename_playlist(playlist_id, &title).await
}

#[tauri::command]
async fn sc_delete_playlist(
    playlist_id: i64,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<(), String> {
    state.delete_playlist(playlist_id).await
}

#[tauri::command]
async fn sc_resolve_stream(
    track: Value,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<ResolvedStream, String> {
    state.resolve_stream(track).await
}

#[tauri::command]
async fn sc_fetch_lyrics(
    track_id: Option<i64>,
    artist: String,
    title: String,
    duration_sec: Option<f64>,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.fetch_lyrics(track_id, &artist, &title, duration_sec).await
}

#[tauri::command]
async fn sc_search_lyrics_manual(
    track_id: Option<i64>,
    query: String,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Value, String> {
    state.search_lyrics_manual(track_id, &query).await
}

#[tauri::command]
fn get_cache_stats() -> Value {
    SoundCloudState::lyrics_cache_stats()
}

#[tauri::command]
fn clear_lyrics_cache() -> Result<(), String> {
    SoundCloudState::clear_lyrics_cache()
}

#[tauri::command]
async fn save_playback_session(
    session: Option<Value>,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<(), String> {
    let mut cfg = state.config.read().await.clone();
    cfg.last_session = session;
    cfg.save()?;
    *state.config.write().await = cfg;
    Ok(())
}

#[tauri::command]
async fn update_discord_rpc(
    payload: DiscordPresencePayload,
    rpc: State<'_, Arc<DiscordRpcState>>,
) -> Result<(), String> {
    let rpc_arc = rpc.inner().clone();
    let _ = tokio::task::spawn_blocking(move || {
        rpc_arc.update_blocking(payload);
    })
    .await;
    Ok(())
}

#[tauri::command]
async fn sc_find_audio_sources(
    track: Value,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<Vec<AudioSourceCandidate>, String> {
    state.find_audio_sources(track).await
}

#[tauri::command]
async fn toggle_taskbar_mini(app: AppHandle, show: Option<bool>) -> Result<bool, String> {
    taskbar_widget::toggle_taskbar_mini_async(app, show).await
}

#[tauri::command]
fn push_mini_state(
    mut mini_state: MiniPlayerState,
    app: AppHandle,
    bridge: State<'_, Arc<MiniBridge>>,
) -> Result<(), String> {
    if let Ok(bg) = bridge.taskbar_bg.lock() {
        mini_state.taskbar_bg = bg.clone();
    }
    if let Ok(mut guard) = bridge.state.lock() {
        *guard = mini_state;
    }
    if let Some(mini_win) = app.get_webview_window("taskbar-mini") {
        let _ = mini_win.eval("window.__syncMini && window.__syncMini()");
    }
    Ok(())
}

#[tauri::command]
fn get_mini_state(bridge: State<'_, Arc<MiniBridge>>) -> Result<MiniPlayerState, String> {
    let mut s = bridge.state.lock().map_err(|e| e.to_string())?.clone();
    if let Ok(bg) = bridge.taskbar_bg.lock() {
        s.taskbar_bg = bg.clone();
    }
    Ok(s)
}

#[tauri::command]
fn send_mini_cmd(
    cmd: MiniCommand,
    app: AppHandle,
    bridge: State<'_, Arc<MiniBridge>>,
) -> Result<(), String> {
    if let Ok(mut guard) = bridge.commands.lock() {
        guard.push(cmd);
    }
    if let Some(main_win) = app.get_webview_window("main") {
        let _ = main_win.eval("window.__drainMiniCmds && window.__drainMiniCmds()");
    }
    Ok(())
}

#[tauri::command]
fn poll_mini_cmds(bridge: State<'_, Arc<MiniBridge>>) -> Result<Vec<MiniCommand>, String> {
    let mut guard = bridge.commands.lock().map_err(|e| e.to_string())?;
    let drained = std::mem::take(&mut *guard);
    Ok(drained)
}

#[tauri::command]
fn focus_main_window(app: AppHandle) -> Result<(), String> {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
    Ok(())
}

// Нативные команды управления главным окном (работают 100% без зависимости от ACL плагинов)
#[tauri::command]
fn win_minimize(window: WebviewWindow) -> Result<(), String> {
    window.minimize().map_err(|e| e.to_string())
}

#[tauri::command]
fn win_toggle_maximize(window: WebviewWindow) -> Result<(), String> {
    if window.is_maximized().unwrap_or(false) {
        window.unmaximize().map_err(|e| e.to_string())
    } else {
        window.maximize().map_err(|e| e.to_string())
    }
}

#[tauri::command]
async fn win_close(
    app: AppHandle,
    state: State<'_, Arc<SoundCloudState>>,
) -> Result<(), String> {
    let close_to_tray = state.config.read().await.close_to_tray;
    if close_to_tray {
        if let Some(w) = app.get_webview_window("main") {
            let _ = w.hide();
        }
    } else {
        if let Some(mini) = app.get_webview_window("taskbar-mini") {
            let _ = mini.close();
        }
        app.exit(0);
    }
    Ok(())
}

#[tauri::command]
fn win_start_drag(window: WebviewWindow) -> Result<(), String> {
    window.start_dragging().map_err(|e| e.to_string())
}

// Команды SoundCloud+ Connect (управление ПК с телефона по Wi-Fi и через интернет)
#[tauri::command]
async fn connect_get_info(
    connect_state: State<'_, Arc<RemoteConnectState>>,
) -> Result<ConnectInfo, String> {
    Ok(connect_state.snapshot_info().await)
}

#[tauri::command]
async fn connect_regenerate_code(
    state: State<'_, Arc<SoundCloudState>>,
    connect_state: State<'_, Arc<RemoteConnectState>>,
) -> Result<ConnectInfo, String> {
    let new_code = AppConfig::regenerate_code();
    let mut cfg = state.config.read().await.clone();
    cfg.connect_code = new_code.clone();
    cfg.save()?;
    *state.config.write().await = cfg.clone();
    connect_state
        .refresh_credentials(&cfg.oauth_token, &new_code)
        .await;
    Ok(connect_state.snapshot_info().await)
}

#[tauri::command]
async fn connect_broadcast_state(
    state_json: String,
    connect_state: State<'_, Arc<RemoteConnectState>>,
) -> Result<(), String> {
    *connect_state.last_state_json.write().await = state_json.clone();
    let _ = connect_state.tx_broadcast.send(state_json);
    Ok(())
}

#[tauri::command]
fn connect_poll_cmds(
    connect_state: State<'_, Arc<RemoteConnectState>>,
) -> Result<Vec<Value>, String> {
    let mut q = connect_state
        .incoming_cmds
        .lock()
        .map_err(|e| e.to_string())?;
    Ok(std::mem::take(&mut *q))
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    single_instance::ensure_single_instance();
    let cfg = AppConfig::load();
    let connect_state = Arc::new(RemoteConnectState::new(&cfg.oauth_token, &cfg.connect_code));
    let sc_state = Arc::new(SoundCloudState::new(cfg));
    let mini_bridge = Arc::new(MiniBridge::default());
    let discord_rpc = Arc::new(DiscordRpcState::default());
    let sc_for_proxy = sc_state.clone();
    let connect_for_setup = connect_state.clone();

    tauri::Builder::default()
        .manage(sc_state)
        .manage(mini_bridge)
        .manage(connect_state)
        .manage(discord_rpc)
        .on_window_event(|window, event| {
            if window.label() == "main" {
                if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                    let close_to_tray = window
                        .app_handle()
                        .try_state::<Arc<SoundCloudState>>()
                        .and_then(|st| st.config.try_read().ok().map(|c| c.close_to_tray))
                        .unwrap_or(true);
                    if close_to_tray {
                        api.prevent_close();
                        let _ = window.hide();
                    } else if let Some(mini) = window.app_handle().get_webview_window("taskbar-mini") {
                        let _ = mini.close();
                    }
                }
            }
        })
        .setup(move |app| {
            let open_item = MenuItem::with_id(app, "tray_open", "Открыть SoundCloud+", true, None::<&str>)?;
            let quit_item = MenuItem::with_id(app, "tray_quit", "Выход", true, None::<&str>)?;
            let tray_menu = Menu::with_items(app, &[&open_item, &quit_item])?;
            let mut tray_builder = TrayIconBuilder::with_id("main-tray")
                .menu(&tray_menu)
                .tooltip("SoundCloud+")
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "tray_open" => {
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.unminimize();
                            let _ = w.show();
                            let _ = w.set_focus();
                        }
                    }
                    "tray_quit" => {
                        if let Some(mini) = app.get_webview_window("taskbar-mini") {
                            let _ = mini.close();
                        }
                        app.exit(0);
                    }
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.unminimize();
                            let _ = w.show();
                            let _ = w.set_focus();
                        }
                    }
                });
            if let Some(icon) = app.default_window_icon().cloned() {
                tray_builder = tray_builder.icon(icon);
            }
            tray_builder.build(app)?;
            if let Ok(mut guard) = connect_for_setup.app_handle.lock() {
                *guard = Some(app.handle().clone());
            }
            let st = sc_for_proxy.clone();
            let cst = connect_for_setup.clone();
            tauri::async_runtime::spawn(async move {
                let port = stream_proxy::start_stream_proxy(st.client.clone()).await;
                *st.proxy_port.write().await = port;
            });
            tauri::async_runtime::spawn(async move {
                remote_connect::start_connect_servers(cst).await;
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_config,
            save_config,
            get_proxy_port,
            check_ping,
            sc_get_me,
            sc_get_likes,
            sc_get_playlists,
            sc_get_playlist_tracks,
            sc_get_stream,
            sc_get_followings,
            sc_get_related,
            sc_search,
            sc_get_artist_profile,
            sc_toggle_like,
            sc_toggle_playlist_like,
            sc_create_playlist,
            sc_add_track_to_playlist,
            sc_remove_track_from_playlist,
            sc_rename_playlist,
            sc_delete_playlist,
            sc_resolve_stream,
            sc_fetch_lyrics,
            sc_search_lyrics_manual,
            get_cache_stats,
            clear_lyrics_cache,
            save_playback_session,
            update_discord_rpc,
            sc_find_audio_sources,
            toggle_taskbar_mini,
            push_mini_state,
            get_mini_state,
            send_mini_cmd,
            poll_mini_cmds,
            focus_main_window,
            win_minimize,
            win_toggle_maximize,
            win_close,
            win_start_drag,
            connect_get_info,
            connect_regenerate_code,
            connect_broadcast_state,
            connect_poll_cmds
        ])
        .run(tauri::generate_context!())
        .expect("error while running SoundCloud+ desktop");
}
