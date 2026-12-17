use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        State as AxumState,
    },
    response::IntoResponse,
    routing::get,
    Json, Router,
};
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::net::UdpSocket as StdUdpSocket;
use std::sync::atomic::{AtomicU16, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Manager};
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::{broadcast, RwLock};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConnectInfo {
    pub device_name: String,
    pub connect_code: String,
    pub ws_port: u16,
    pub lan_ips: Vec<String>,
    pub acct_room: Option<String>,
    pub pin_room: String,
    pub rooms: Vec<String>,
    pub lan_clients: usize,
}

pub struct RemoteConnectState {
    pub device_name: String,
    pub ws_port: AtomicU16,
    pub lan_clients: AtomicUsize,
    pub lan_ips: RwLock<Vec<String>>,
    pub connect_code: RwLock<String>,
    pub user_id: RwLock<Option<i64>>,
    pub oauth_token: RwLock<String>,
    pub acct_room: RwLock<Option<String>>,
    pub pin_room: RwLock<String>,
    pub last_state_json: RwLock<String>,
    pub incoming_cmds: Mutex<Vec<Value>>,
    pub tx_broadcast: broadcast::Sender<String>,
    pub app_handle: Mutex<Option<AppHandle>>,
}

pub fn sha256_prefix(input: &str, len: usize) -> String {
    let mut hasher = Sha256::new();
    hasher.update(input.as_bytes());
    let digest = hasher.finalize();
    let hex: String = digest.iter().map(|b| format!("{:02x}", b)).collect();
    hex.chars().take(len).collect()
}

pub fn extract_sc_user_id(oauth_token: &str) -> Option<String> {
    let mut trimmed = oauth_token.trim().to_string();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(rest) = trimmed.strip_prefix("OAuth ").or_else(|| trimmed.strip_prefix("oauth ")) {
        trimmed = rest.trim().to_string();
    }
    let normalized = trimmed.replace("%2D", "-").replace("%2d", "-");
    // Формат токена SoundCloud: 2-<app_id>-<user_id>-<session_secret>
    let parts: Vec<&str> = normalized.split('-').collect();
    if parts.len() >= 3 && !parts[2].is_empty() && parts[2].chars().all(|c| c.is_ascii_digit()) {
        return Some(parts[2].to_string());
    }
    None
}

pub fn compute_acct_room_with_uid(oauth_token: &str, user_id: Option<i64>) -> Option<String> {
    if let Some(uid) = user_id {
        if uid > 0 {
            return Some(format!(
                "acct_{}",
                sha256_prefix(&format!("cloudx-uid-v2:{}", uid), 24)
            ));
        }
    }
    let trimmed = oauth_token.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(uid) = extract_sc_user_id(trimmed) {
        return Some(format!(
            "acct_{}",
            sha256_prefix(&format!("cloudx-uid-v2:{}", uid), 24)
        ));
    }
    Some(format!(
        "acct_{}",
        sha256_prefix(&format!("scplus-connect-v1:{}", trimmed), 24)
    ))
}

pub fn compute_pin_room(code: &str) -> String {
    let digits: String = code.chars().filter(|c| c.is_ascii_digit()).collect();
    format!(
        "pin_{}",
        sha256_prefix(&format!("scplus-pin-v1:{}", digits), 24)
    )
}

pub fn detect_lan_ips() -> Vec<String> {
    let mut ips = Vec::new();
    for target in ["192.168.0.1:80", "192.168.1.1:80", "10.0.0.1:80", "8.8.8.8:80", "1.1.1.1:80"] {
        if let Ok(sock) = StdUdpSocket::bind("0.0.0.0:0") {
            if sock.connect(target).is_ok() {
                if let Ok(local) = sock.local_addr() {
                    let ip_str = local.ip().to_string();
                    if !ip_str.starts_with("127.") && ip_str != "0.0.0.0" && !ips.contains(&ip_str) {
                        ips.push(ip_str);
                    }
                }
            }
        }
    }
    // Приоритет домашней Wi-Fi подсети 192.168.* и 10.* выше виртуальных адаптеров 172.*
    ips.sort_by_key(|ip| {
        if ip.starts_with("192.168.") {
            0
        } else if ip.starts_with("10.") {
            1
        } else {
            2
        }
    });
    ips
}

impl RemoteConnectState {
    pub fn new(oauth_token: &str, connect_code: &str) -> Self {
        let host = std::env::var("COMPUTERNAME")
            .ok()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "ПК Windows".to_string());
        let (tx, _) = broadcast::channel(64);
        Self {
            device_name: host,
            ws_port: AtomicU16::new(43821),
            lan_clients: AtomicUsize::new(0),
            lan_ips: RwLock::new(detect_lan_ips()),
            connect_code: RwLock::new(connect_code.to_string()),
            user_id: RwLock::new(None),
            oauth_token: RwLock::new(oauth_token.to_string()),
            acct_room: RwLock::new(compute_acct_room_with_uid(oauth_token, None)),
            pin_room: RwLock::new(compute_pin_room(connect_code)),
            last_state_json: RwLock::new(String::new()),
            incoming_cmds: Mutex::new(Vec::new()),
            tx_broadcast: tx,
            app_handle: Mutex::new(None),
        }
    }

    pub async fn refresh_credentials(&self, oauth_token: &str, connect_code: &str) {
        *self.lan_ips.write().await = detect_lan_ips();
        *self.connect_code.write().await = connect_code.to_string();
        *self.oauth_token.write().await = oauth_token.to_string();
        let uid = *self.user_id.read().await;
        *self.acct_room.write().await = compute_acct_room_with_uid(oauth_token, uid);
        *self.pin_room.write().await = compute_pin_room(connect_code);
    }

    pub async fn set_user_id(&self, uid: Option<i64>) {
        *self.user_id.write().await = uid;
        let tok = self.oauth_token.read().await.clone();
        *self.acct_room.write().await = compute_acct_room_with_uid(&tok, uid);
    }

    pub async fn snapshot_info(&self) -> ConnectInfo {
        let acct = self.acct_room.read().await.clone();
        let pin = self.pin_room.read().await.clone();
        let mut rooms = Vec::new();
        if let Some(ref a) = acct {
            rooms.push(a.clone());
        }
        if !rooms.contains(&pin) {
            rooms.push(pin.clone());
        }
        let ips = {
            let cur = self.lan_ips.read().await.clone();
            if cur.is_empty() {
                detect_lan_ips()
            } else {
                cur
            }
        };
        ConnectInfo {
            device_name: self.device_name.clone(),
            connect_code: self.connect_code.read().await.clone(),
            ws_port: self.ws_port.load(Ordering::Relaxed),
            lan_ips: ips,
            acct_room: acct,
            pin_room: pin,
            rooms,
            lan_clients: self.lan_clients.load(Ordering::Relaxed),
        }
    }

    pub fn push_incoming_cmd(&self, cmd: Value) {
        if let Ok(mut q) = self.incoming_cmds.lock() {
            q.push(cmd);
        }
        if let Ok(guard) = self.app_handle.lock() {
            if let Some(ref app) = *guard {
                if let Some(main_win) = app.get_webview_window("main") {
                    let _ = main_win.eval("window.__drainConnectCmds && window.__drainConnectCmds()");
                }
            }
        }
    }
}

async fn http_info_handler(AxumState(st): AxumState<Arc<RemoteConnectState>>) -> impl IntoResponse {
    let info = st.snapshot_info().await;
    Json(json!({
        "app": "SoundCloud+",
        "device_name": info.device_name,
        "port": info.ws_port,
        "lan_ips": info.lan_ips,
        "rooms": info.rooms,
    }))
}

async fn ws_upgrade_handler(
    ws: WebSocketUpgrade,
    AxumState(st): AxumState<Arc<RemoteConnectState>>,
) -> impl IntoResponse {
    ws.on_upgrade(move |socket| handle_lan_ws_client(socket, st))
}

async fn handle_lan_ws_client(socket: WebSocket, st: Arc<RemoteConnectState>) {
    st.lan_clients.fetch_add(1, Ordering::Relaxed);
    let (mut sender, mut receiver) = socket.split();

    // Отправляем актуальное состояние плеера сразу при подключении телефона
    let initial = st.last_state_json.read().await.clone();
    if !initial.is_empty() {
        let _ = sender.send(Message::Text(initial)).await;
    }

    let mut rx_bcast = st.tx_broadcast.subscribe();
    let send_task = tokio::spawn(async move {
        while let Ok(msg) = rx_bcast.recv().await {
            if sender.send(Message::Text(msg)).await.is_err() {
                break;
            }
        }
    });

    let st_recv = st.clone();
    while let Some(Ok(msg)) = receiver.next().await {
        let raw_opt = match msg {
            Message::Text(t) => Some(t),
            Message::Binary(b) => String::from_utf8(b).ok(),
            Message::Close(_) => break,
            _ => None,
        };
        if let Some(raw) = raw_opt {
            if let Ok(val) = serde_json::from_str::<Value>(&raw) {
                let is_ping = val.get("action").and_then(|a| a.as_str()) == Some("ping");
                st_recv.push_incoming_cmd(val);
                if is_ping {
                    let cur = st_recv.last_state_json.read().await.clone();
                    if !cur.is_empty() {
                        let _ = st_recv.tx_broadcast.send(cur);
                    }
                }
            }
        }
    }

    send_task.abort();
    st.lan_clients.fetch_sub(1, Ordering::Relaxed);
}

pub async fn start_connect_servers(st: Arc<RemoteConnectState>) {
    // 1. Запускаем локальный LAN WebSocket сервер (порты 43821..=43828)
    let mut bound_listener: Option<TcpListener> = None;
    for port in 43821..=43828 {
        if let Ok(l) = TcpListener::bind(("0.0.0.0", port)).await {
            st.ws_port.store(port, Ordering::Relaxed);
            bound_listener = Some(l);
            break;
        }
    }

    if let Some(listener) = bound_listener {
        let st_http = st.clone();
        let app = Router::new()
            .route("/info", get(http_info_handler))
            .route("/ws", get(ws_upgrade_handler))
            .with_state(st_http);

        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
    }

    // 2. Запускаем UDP-ответчик автообнаружения в домашней Wi-Fi сети (порт 43820)
    if let Ok(udp) = UdpSocket::bind("0.0.0.0:43820").await {
        let _ = udp.set_broadcast(true);
        let st_udp = st.clone();
        tokio::spawn(async move {
            let mut buf = [0u8; 1024];
            while let Ok((n, peer)) = udp.recv_from(&mut buf).await {
                if let Ok(txt) = std::str::from_utf8(&buf[..n]) {
                    if txt.starts_with("SCPLUS_DISCOVER") {
                        let info = st_udp.snapshot_info().await;
                        let payload = json!({
                            "app": "SoundCloud+",
                            "device_name": info.device_name,
                            "port": info.ws_port,
                            "lan_ips": info.lan_ips,
                            "rooms": info.rooms,
                        });
                        let reply = format!("SCPLUS_HERE|{}", payload);
                        let _ = udp.send_to(reply.as_bytes(), peer).await;
                    }
                }
            }
        });
    }
}
