use serde::Deserialize;
use serde_json::json;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

// Публичный Discord App ID для отображения статуса "Слушает SoundCloud+"
const DISCORD_CLIENT_ID: &str = "1165359989122027591";

#[derive(Debug, Clone, Deserialize)]
pub struct DiscordPresencePayload {
    pub enabled: bool,
    pub playing: bool,
    pub title: String,
    pub artist: String,
    pub artwork_url: String,
    pub elapsed_sec: f64,
    pub duration_sec: f64,
}

pub struct DiscordRpcState {
    pipe: Mutex<Option<File>>,
}

impl Default for DiscordRpcState {
    fn default() -> Self {
        Self {
            pipe: Mutex::new(None),
        }
    }
}

fn write_frame(pipe: &mut File, opcode: u32, payload: &str) -> std::io::Result<()> {
    let bytes = payload.as_bytes();
    let mut buf = Vec::with_capacity(8 + bytes.len());
    buf.extend_from_slice(&opcode.to_le_bytes());
    buf.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
    buf.extend_from_slice(bytes);
    pipe.write_all(&buf)?;
    pipe.flush()?;
    Ok(())
}

fn read_frame_nonfatal(pipe: &mut File) {
    let mut header = [0u8; 8];
    if pipe.read_exact(&mut header).is_ok() {
        let len = u32::from_le_bytes([header[4], header[5], header[6], header[7]]) as usize;
        if len > 0 && len < 65_536 {
            let mut discard = vec![0u8; len];
            let _ = pipe.read_exact(&mut discard);
        }
    }
}

#[cfg(windows)]
fn connect_discord_pipe() -> Option<File> {
    for idx in 0..10 {
        let path = format!(r"\\.\pipe\discord-ipc-{idx}");
        if let Ok(mut file) = OpenOptions::new().read(true).write(true).open(&path) {
            let hs = json!({
                "v": 1,
                "client_id": DISCORD_CLIENT_ID
            })
            .to_string();
            if write_frame(&mut file, 0, &hs).is_ok() {
                read_frame_nonfatal(&mut file);
                return Some(file);
            }
        }
    }
    None
}

#[cfg(not(windows))]
fn connect_discord_pipe() -> Option<File> {
    None
}

impl DiscordRpcState {
    pub fn update_blocking(&self, p: DiscordPresencePayload) {
        let Ok(mut guard) = self.pipe.lock() else {
            return;
        };

        if !p.enabled || !p.playing || p.title.trim().is_empty() {
            if let Some(ref mut pipe) = *guard {
                let clear = json!({
                    "cmd": "SET_ACTIVITY",
                    "args": {
                        "pid": std::process::id(),
                        "activity": serde_json::Value::Null
                    },
                    "nonce": "sc_clear"
                })
                .to_string();
                if write_frame(pipe, 1, &clear).is_err() {
                    *guard = None;
                }
            }
            return;
        }

        if guard.is_none() {
            *guard = connect_discord_pipe();
        }

        let Some(ref mut pipe) = *guard else {
            return;
        };

        let now_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let start_ms = now_ms - (p.elapsed_sec.max(0.0) * 1000.0) as i64;
        let end_ms = if p.duration_sec > 1.0 {
            Some(start_ms + (p.duration_sec * 1000.0) as i64)
        } else {
            None
        };

        let mut details = p.title.trim().to_string();
        if details.chars().count() < 2 {
            details.push(' ');
        }
        let mut state_str = p.artist.trim().to_string();
        if state_str.chars().count() < 2 {
            state_str = "SoundCloud+".to_string();
        }

        let mut activity = json!({
            "type": 2,
            "details": details,
            "state": state_str,
            "assets": {
                "large_text": "SoundCloud+"
            }
        });

        if let Some(end) = end_ms {
            activity["timestamps"] = json!({
                "start": start_ms,
                "end": end
            });
        } else {
            activity["timestamps"] = json!({
                "start": start_ms
            });
        }

        if p.artwork_url.starts_with("https://") {
            activity["assets"]["large_image"] = json!(p.artwork_url);
        }

        let nonce = format!("sc_{now_ms}");
        let cmd = json!({
            "cmd": "SET_ACTIVITY",
            "args": {
                "pid": std::process::id(),
                "activity": activity
            },
            "nonce": nonce
        })
        .to_string();

        if write_frame(pipe, 1, &cmd).is_err() {
            *guard = connect_discord_pipe();
            if let Some(ref mut p2) = *guard {
                let _ = write_frame(p2, 1, &cmd);
            }
        }
    }
}
