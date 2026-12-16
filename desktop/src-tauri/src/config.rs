use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

fn generate_pair_code() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(482915);
    let pid = std::process::id() as u128;
    let mixed = ((nanos ^ (pid * 2654435761)) % 900_000) + 100_000;
    mixed.to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct AppConfig {
    pub oauth_token: String,
    pub proxy_enabled: bool,
    pub proxy_type: String, // "socks5" | "http"
    pub proxy_host: String,
    pub proxy_port: u16,
    pub proxy_username: String,
    pub proxy_password: String,
    pub theme: String, // "dark" | "amoled" | "light"
    pub accent_color: String,
    pub eq_enabled: bool,
    pub eq_gains: [f32; 6],
    pub preamp_db: f32,
    pub speed: f32,
    pub pitch_shift: bool,
    pub volume: f32,
    pub connect_code: String,
    pub saved_albums: Vec<serde_json::Value>,
    pub removed_album_ids: Vec<i64>,
    pub close_to_tray: bool,
    pub discord_rpc_enabled: bool,
    pub restore_taskbar_mini: bool,
    pub last_session: Option<serde_json::Value>,
}

impl Default for AppConfig {
    fn default() -> Self {
        Self {
            oauth_token: String::new(),
            proxy_enabled: false,
            proxy_type: "socks5".to_string(),
            proxy_host: "127.0.0.1".to_string(),
            proxy_port: 10808,
            proxy_username: String::new(),
            proxy_password: String::new(),
            theme: "dark".to_string(),
            accent_color: "#FA243C".to_string(),
            eq_enabled: false,
            eq_gains: [0.0; 6],
            preamp_db: 0.0,
            speed: 1.0,
            pitch_shift: true,
            volume: 0.85,
            connect_code: generate_pair_code(),
            saved_albums: Vec::new(),
            removed_album_ids: Vec::new(),
            close_to_tray: true,
            discord_rpc_enabled: true,
            restore_taskbar_mini: false,
            last_session: None,
        }
    }
}

impl AppConfig {
    pub fn regenerate_code() -> String {
        generate_pair_code()
    }

    pub fn lyrics_cache_dir() -> PathBuf {
        let base = dirs::config_dir().unwrap_or_else(|| PathBuf::from("."));
        let dir = base.join("SoundCloudPlus").join("lyrics_cache");
        let _ = fs::create_dir_all(&dir);
        dir
    }

    pub fn config_path() -> PathBuf {
        let base = dirs::config_dir().unwrap_or_else(|| PathBuf::from("."));
        let dir = base.join("SoundCloudPlus");
        let _ = fs::create_dir_all(&dir);
        dir.join("config.json")
    }

    pub fn load() -> Self {
        let path = Self::config_path();
        if let Ok(raw) = fs::read_to_string(&path) {
            if let Ok(mut cfg) = serde_json::from_str::<AppConfig>(&raw) {
                if cfg.connect_code.chars().filter(|c| c.is_ascii_digit()).count() != 6 {
                    cfg.connect_code = generate_pair_code();
                    let _ = cfg.save();
                }
                return cfg;
            }
        }
        let fresh = Self::default();
        let _ = fresh.save();
        fresh
    }

    pub fn save(&self) -> Result<(), String> {
        let path = Self::config_path();
        let data = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        fs::write(&path, data).map_err(|e| e.to_string())
    }
}
