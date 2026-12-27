use crate::config::AppConfig;
use regex::Regex;
use reqwest::{header, Client, Proxy};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashSet;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

const API_BASE: &str = "https://api-v2.soundcloud.com";
const USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

pub struct SoundCloudState {
    pub config: RwLock<AppConfig>,
    pub client: Arc<RwLock<Client>>,
    pub client_id: RwLock<Option<String>>,
    pub current_user_id: RwLock<Option<i64>>,
    pub proxy_port: RwLock<u16>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ResolvedStream {
    pub url: String,
    pub is_hls: bool,
    pub quality_badge: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AudioSourceCandidate {
    pub id: String,
    pub kind: String, // "soundcloud" | "youtube"
    pub title: String,
    pub channel: String,
    pub duration_sec: u64,
    pub badge: String,
    pub video_id: Option<String>,
    pub track_json: Option<Value>,
    pub score: i32,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct PingResult {
    pub ok: bool,
    pub latency_ms: u64,
    pub message: String,
}

pub fn build_http_client(cfg: &AppConfig) -> Result<Client, String> {
    let mut builder = Client::builder()
        .timeout(Duration::from_secs(20))
        .connect_timeout(Duration::from_secs(12))
        .user_agent(USER_AGENT);

    if cfg.proxy_enabled && !cfg.proxy_host.trim().is_empty() && cfg.proxy_port > 0 {
        let scheme = if cfg.proxy_type.to_lowercase() == "http" {
            "http"
        } else {
            "socks5h"
        };
        let proxy_url = format!("{}://{}:{}", scheme, cfg.proxy_host.trim(), cfg.proxy_port);
        let mut proxy = Proxy::all(&proxy_url).map_err(|e| format!("Неверный прокси: {}", e))?;
        if !cfg.proxy_username.trim().is_empty() {
            proxy = proxy.basic_auth(cfg.proxy_username.trim(), &cfg.proxy_password);
        }
        builder = builder.proxy(proxy);
    }

    builder.build().map_err(|e| e.to_string())
}

impl SoundCloudState {
    pub fn new(cfg: AppConfig) -> Self {
        let client = build_http_client(&cfg).unwrap_or_else(|_| Client::new());
        Self {
            config: RwLock::new(cfg),
            client: Arc::new(RwLock::new(client)),
            client_id: RwLock::new(None),
            current_user_id: RwLock::new(None),
            proxy_port: RwLock::new(0),
        }
    }

    pub async fn rebuild_client(&self, cfg: &AppConfig) -> Result<(), String> {
        let new_client = build_http_client(cfg)?;
        let mut guard = self.client.write().await;
        *guard = new_client;
        Ok(())
    }

    pub async fn ensure_client_id(&self, force_refresh: bool) -> Result<String, String> {
        if !force_refresh {
            if let Some(cid) = self.client_id.read().await.clone() {
                return Ok(cid);
            }
        }

        let client = self.client.read().await.clone();
        let html = client
            .get("https://soundcloud.com")
            .send()
            .await
            .map_err(|e| format!("Не удалось открыть soundcloud.com: {}", e))?
            .text()
            .await
            .map_err(|e| e.to_string())?;

        let script_re = Regex::new(r#"https://a-v2\.sndcdn\.com/assets/[^"']+\.js"#).unwrap();
        let cid_re = Regex::new(r#"client_id\s*[:=]\s*["']([a-zA-Z0-9]{24,40})["']"#).unwrap();

        let mut scripts: Vec<String> = script_re
            .find_iter(&html)
            .map(|m| m.as_str().to_string())
            .collect();
        scripts.reverse();

        for script_url in scripts.into_iter().take(12) {
            if let Ok(resp) = client.get(&script_url).send().await {
                if let Ok(js) = resp.text().await {
                    if let Some(cap) = cid_re.captures(&js) {
                        if let Some(cid_match) = cap.get(1) {
                            let cid = cid_match.as_str().to_string();
                            *self.client_id.write().await = Some(cid.clone());
                            return Ok(cid);
                        }
                    }
                }
            }
        }

        Err("Не удалось извлечь client_id SoundCloud. Проверьте подключение или прокси.".to_string())
    }

    pub async fn api_get(
        &self,
        path: &str,
        extra_query: &[(&str, String)],
        requires_auth: bool,
    ) -> Result<Value, String> {
        let cid = self.ensure_client_id(false).await?;
        let token = self.config.read().await.oauth_token.trim().to_string();

        if requires_auth && token.is_empty() {
            return Err("Введите OAuth-токен в Настройках".to_string());
        }

        let client = self.client.read().await.clone();
        let full_url = if path.starts_with("http") {
            path.to_string()
        } else {
            format!("{}{}", API_BASE, path)
        };

        let mut params: Vec<(&str, String)> = vec![("client_id", cid)];
        params.extend(extra_query.iter().cloned());

        let mut req = client.get(&full_url).query(&params);
        if !token.is_empty() {
            req = req.header(header::AUTHORIZATION, format!("OAuth {}", token));
        }

        let resp = req
            .send()
            .await
            .map_err(|e| format!("Ошибка сети: {}", e))?;

        let status = resp.status();
        if status.as_u16() == 401 {
            // Однократное обновление client_id ТОЛЬКО при 401 (не на 403, чтобы не вешать параллельные запросы)
            let new_cid = self.ensure_client_id(true).await?;
            let mut retry_params: Vec<(&str, String)> = vec![("client_id", new_cid)];
            retry_params.extend(extra_query.iter().cloned());
            let mut retry_req = client.get(&full_url).query(&retry_params);
            if !token.is_empty() {
                retry_req = retry_req.header(header::AUTHORIZATION, format!("OAuth {}", token));
            }
            let retry_resp = retry_req.send().await.map_err(|e| e.to_string())?;
            if !retry_resp.status().is_success() {
                return Err(format!("HTTP {} от SoundCloud", retry_resp.status().as_u16()));
            }
            return retry_resp.json::<Value>().await.map_err(|e| e.to_string());
        }

        if !status.is_success() {
            return Err(format!("HTTP {} от SoundCloud", status.as_u16()));
        }

        resp.json::<Value>().await.map_err(|e| e.to_string())
    }

    pub async fn api_mutate(&self, method: reqwest::Method, path: &str) -> Result<(), String> {
        let cid = self.ensure_client_id(false).await?;
        let token = self.config.read().await.oauth_token.trim().to_string();
        if token.is_empty() {
            return Err("Необходим OAuth-токен".to_string());
        }
        let client = self.client.read().await.clone();
        let url = format!("{}{}", API_BASE, path);
        let resp = client
            .request(method, &url)
            .query(&[("client_id", cid)])
            .header(header::AUTHORIZATION, format!("OAuth {}", token))
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if !resp.status().is_success() {
            return Err(format!("HTTP {}", resp.status().as_u16()));
        }
        Ok(())
    }

    pub async fn api_json_mutate(
        &self,
        method: reqwest::Method,
        path: &str,
        body: &Value,
    ) -> Result<Value, String> {
        let cid = self.ensure_client_id(false).await?;
        let token = self.config.read().await.oauth_token.trim().to_string();
        if token.is_empty() {
            return Err("Необходим OAuth-токен".to_string());
        }
        let client = self.client.read().await.clone();
        let url = format!("{}{}", API_BASE, path);
        let resp = client
            .request(method, &url)
            .query(&[("client_id", cid)])
            .header(header::AUTHORIZATION, format!("OAuth {}", token))
            .json(body)
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if !resp.status().is_success() {
            return Err(format!("HTTP {}", resp.status().as_u16()));
        }
        resp.json::<Value>().await.map_err(|e| e.to_string())
    }

    pub async fn check_ping(&self, override_cfg: Option<AppConfig>) -> PingResult {
        let cfg = match override_cfg {
            Some(c) => c,
            None => self.config.read().await.clone(),
        };
        if cfg.proxy_enabled && (cfg.proxy_host.trim().is_empty() || cfg.proxy_port == 0) {
            return PingResult {
                ok: false,
                latency_ms: 0,
                message: "Укажите корректный сервер и порт прокси (1–65535).".to_string(),
            };
        }

        let mut builder = Client::builder()
            .timeout(Duration::from_secs(8))
            .connect_timeout(Duration::from_secs(6))
            .user_agent(USER_AGENT);

        if cfg.proxy_enabled {
            let scheme = if cfg.proxy_type.to_lowercase() == "http" {
                "http"
            } else {
                "socks5h"
            };
            let proxy_url = format!("{}://{}:{}", scheme, cfg.proxy_host.trim(), cfg.proxy_port);
            match Proxy::all(&proxy_url) {
                Ok(mut p) => {
                    if !cfg.proxy_username.trim().is_empty() {
                        p = p.basic_auth(cfg.proxy_username.trim(), &cfg.proxy_password);
                    }
                    builder = builder.proxy(p);
                }
                Err(e) => {
                    return PingResult {
                        ok: false,
                        latency_ms: 0,
                        message: format!("Неверный прокси: {}", e),
                    };
                }
            }
        }

        let test_client = match builder.build() {
            Ok(c) => c,
            Err(e) => {
                return PingResult {
                    ok: false,
                    latency_ms: 0,
                    message: format!("Ошибка клиента прокси: {}", e),
                };
            }
        };

        let start = Instant::now();
        match test_client.get("https://api-v2.soundcloud.com/").send().await {
            Ok(resp) => {
                let elapsed = start.elapsed().as_millis() as u64;
                let code = resp.status().as_u16();
                if (200..500).contains(&code) {
                    let via = if cfg.proxy_enabled {
                        format!("через {}", cfg.proxy_type.to_uppercase())
                    } else {
                        "напрямую".to_string()
                    };
                    PingResult {
                        ok: true,
                        latency_ms: elapsed,
                        message: format!("Доступен {} • пинг {} мс (HTTP {})", via, elapsed, code),
                    }
                } else {
                    PingResult {
                        ok: false,
                        latency_ms: elapsed,
                        message: format!("Сервер ответил HTTP {} ({} мс)", code, elapsed),
                    }
                }
            }
            Err(e) => PingResult {
                ok: false,
                latency_ms: 0,
                message: format!("Прокси / сеть недоступны: {}", e),
            },
        }
    }

    pub async fn get_me(&self) -> Result<Value, String> {
        let me = self.api_get("/me", &[], true).await?;
        if let Some(uid) = me.get("id").and_then(|v| v.as_i64()) {
            *self.current_user_id.write().await = Some(uid);
        }
        Ok(me)
    }

    pub async fn update_profile(
        &self,
        username: String,
        full_name: Option<String>,
        description: Option<String>,
        city: Option<String>,
        avatar_data_uri: Option<String>,
    ) -> Result<Value, String> {
        let uid = self.resolve_uid().await?;
        let prev_ava = self
            .get_me()
            .await
            .ok()
            .and_then(|v| v.get("avatar_url").and_then(|a| a.as_str()).map(|s| s.to_string()))
            .unwrap_or_default();

        let mut payload = serde_json::Map::new();
        payload.insert("username".to_string(), Value::String(username.trim().to_string()));
        if let Some(fnm) = full_name {
            let t = fnm.trim().to_string();
            payload.insert("first_name".to_string(), Value::String(t.clone()));
            payload.insert("full_name".to_string(), Value::String(t));
        }
        if let Some(desc) = description {
            payload.insert("description".to_string(), Value::String(desc.trim().to_string()));
        }
        if let Some(ct) = city {
            payload.insert("city".to_string(), Value::String(ct.trim().to_string()));
        }
        let body = Value::Object(payload);
        let mut updated = self
            .api_json_mutate(reqwest::Method::PUT, &format!("/users/{}", uid), &body)
            .await?;

        let mut avatar_updated = true;
        if let Some(ava) = avatar_data_uri {
            if !ava.trim().is_empty() {
                let ava_body = serde_json::json!({ "image_data": ava });
                let ok1 = self
                    .api_json_mutate(reqwest::Method::PUT, &format!("/users/{}/avatar", uid), &ava_body)
                    .await
                    .is_ok();
                if !ok1 {
                    let _ = self
                        .api_json_mutate(reqwest::Method::PUT, &format!("/users/{}", uid), &ava_body)
                        .await;
                }
                if let Ok(fresh) = self.get_me().await {
                    let new_ava = fresh
                        .get("avatar_url")
                        .and_then(|a| a.as_str())
                        .unwrap_or("")
                        .to_string();
                    avatar_updated = !new_ava.is_empty()
                        && !new_ava.to_lowercase().contains("default_avatar")
                        && (new_ava != prev_ava || ok1);
                    updated = fresh;
                } else {
                    avatar_updated = ok1;
                }
            }
        }
        if let Some(obj) = updated.as_object_mut() {
            obj.insert("_avatar_updated".to_string(), Value::Bool(avatar_updated));
        }
        Ok(updated)
    }

    pub async fn get_conversations(&self) -> Result<Vec<Value>, String> {
        let uid = self.resolve_uid().await?;
        let val = self
            .api_get(
                &format!("/users/{}/conversations", uid),
                &[
                    ("limit", "30".to_string()),
                    ("offset", "0".to_string()),
                    ("linked_partitioning", "1".to_string()),
                ],
                true,
            )
            .await?;
        Ok(val
            .get("collection")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default())
    }

    pub async fn get_conversation_messages(
        &self,
        peer_id: i64,
        conversation_id: Option<String>,
    ) -> Result<Vec<Value>, String> {
        let uid = self.resolve_uid().await?;
        let primary = format!("/users/{}/conversations/{}/messages", uid, peer_id);
        let q = [
            ("limit", "40".to_string()),
            ("offset", "0".to_string()),
            ("linked_partitioning", "1".to_string()),
        ];
        let val = match self.api_get(&primary, &q, true).await {
            Ok(v) => v,
            Err(err) => {
                if let Some(cid) = conversation_id {
                    let cid_t = cid.trim();
                    if !cid_t.is_empty() && cid_t != peer_id.to_string() {
                        self.api_get(
                            &format!("/users/{}/conversations/{}/messages", uid, cid_t),
                            &q,
                            true,
                        )
                        .await?
                    } else {
                        return Err(err);
                    }
                } else {
                    return Err(err);
                }
            }
        };
        let mut msgs = val
            .get("collection")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default();
        msgs.reverse();
        Ok(msgs)
    }

    pub async fn send_message(&self, peer_id: i64, content: String) -> Result<Value, String> {
        let uid = self.resolve_uid().await?;
        let trimmed = content.trim().to_string();
        if trimmed.is_empty() {
            return Err("Пустое сообщение".to_string());
        }
        let body = serde_json::json!({ "contents": trimmed });
        self.api_json_mutate(
            reqwest::Method::POST,
            &format!("/users/{}/conversations/{}", uid, peer_id),
            &body,
        )
        .await
    }

    pub async fn mark_conversation_read(&self, peer_id: i64) -> Result<(), String> {
        let uid = self.resolve_uid().await?;
        let _ = self
            .api_mutate(
                reqwest::Method::PUT,
                &format!("/users/{}/conversations/{}/read", uid, peer_id),
            )
            .await;
        Ok(())
    }

    pub async fn resolve_url(&self, raw_url: &str) -> Result<Value, String> {
        let mut target = raw_url.trim().to_string();
        if target.to_lowercase().contains("on.soundcloud.com") {
            let client = self.client.read().await.clone();
            if let Ok(resp) = client.get(&target).send().await {
                let final_u = resp.url().to_string();
                if final_u.to_lowercase().contains("soundcloud.com") {
                    target = final_u;
                }
            }
        }
        self.api_get("/resolve", &[("url", target)], false).await
    }

    async fn resolve_uid(&self) -> Result<i64, String> {
        if let Some(uid) = *self.current_user_id.read().await {
            return Ok(uid);
        }
        let me = self.get_me().await?;
        me.get("id")
            .and_then(|v| v.as_i64())
            .ok_or_else(|| "Не удалось определить ID профиля".to_string())
    }

    pub async fn get_likes(&self) -> Result<Vec<Value>, String> {
        let uid = self.resolve_uid().await?;
        let val = self
            .api_get(
                &format!("/users/{}/likes", uid),
                &[
                    ("limit", "100".to_string()),
                    ("linked_partitioning", "1".to_string()),
                ],
                true,
            )
            .await?;

        let mut tracks = Vec::new();
        if let Some(col) = val.get("collection").and_then(|v| v.as_array()) {
            for item in col {
                if let Some(tr) = item.get("track") {
                    if !tr.is_null() {
                        tracks.push(tr.clone());
                    }
                }
            }
        }
        Ok(tracks)
    }

    pub async fn get_playlists(&self) -> Result<Vec<Value>, String> {
        let uid = self.resolve_uid().await?;
        let mut seen = HashSet::new();
        let mut result = Vec::new();

        // 1. Пользовательские плейлисты
        if let Ok(val) = self
            .api_get(
                &format!("/users/{}/playlists_without_albums", uid),
                &[("limit", "50".to_string())],
                true,
            )
            .await
        {
            if let Some(col) = val.get("collection").and_then(|v| v.as_array()) {
                for pl in col {
                    if let Some(id) = pl.get("id").and_then(|v| v.as_i64()) {
                        if seen.insert(id) {
                            result.push(pl.clone());
                        }
                    }
                }
            }
        }

        // 2. Библиотека (/me/library/all) и лайкнутые альбомы/плейлисты (/users/{uid}/playlist_likes)
        for lib_path in [
            "/me/library/all".to_string(),
            format!("/users/{}/playlist_likes", uid),
            format!("/users/{}/likes", uid),
        ] {
            if let Ok(val) = self
                .api_get(&lib_path, &[("limit", "60".to_string())], true)
                .await
            {
                if let Some(col) = val.get("collection").and_then(|v| v.as_array()) {
                    for item in col {
                        if let Some(pl) = item.get("playlist") {
                            if let Some(id) = pl.get("id").and_then(|v| v.as_i64()) {
                                if seen.insert(id) {
                                    result.push(pl.clone());
                                }
                            }
                        }
                    }
                }
            }
        }

        Ok(result)
    }

    pub async fn toggle_playlist_like(&self, playlist_id: i64, like: bool) -> Result<(), String> {
        let uid = self.resolve_uid().await?;
        let method = if like {
            reqwest::Method::PUT
        } else {
            reqwest::Method::DELETE
        };
        self.api_mutate(method, &format!("/users/{}/playlist_likes/{}", uid, playlist_id))
            .await
    }

    pub async fn create_playlist(
        &self,
        title: &str,
        is_private: bool,
        track_ids: Vec<i64>,
    ) -> Result<Value, String> {
        let clean = title.trim();
        if clean.is_empty() {
            return Err("Введите название плейлиста".to_string());
        }
        let body = serde_json::json!({
            "playlist": {
                "title": clean,
                "sharing": if is_private { "private" } else { "public" },
                "tracks": track_ids,
            }
        });
        self.api_json_mutate(reqwest::Method::POST, "/playlists", &body)
            .await
    }

    pub async fn add_track_to_playlist(
        &self,
        playlist_id: i64,
        track_id: i64,
    ) -> Result<Value, String> {
        let pl = self
            .api_get(&format!("/playlists/{}", playlist_id), &[], true)
            .await?;
        let mut ids: Vec<i64> = pl
            .get("tracks")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|t| t.get("id").and_then(|x| x.as_i64()))
                    .collect()
            })
            .unwrap_or_default();
        if !ids.contains(&track_id) {
            ids.push(track_id);
        }
        let body = serde_json::json!({
            "playlist": {
                "tracks": ids,
            }
        });
        self.api_json_mutate(
            reqwest::Method::PUT,
            &format!("/playlists/{}", playlist_id),
            &body,
        )
        .await
    }

    pub async fn remove_track_from_playlist(
        &self,
        playlist_id: i64,
        track_id: i64,
    ) -> Result<Value, String> {
        let pl = self
            .api_get(&format!("/playlists/{}", playlist_id), &[], true)
            .await?;
        let ids: Vec<i64> = pl
            .get("tracks")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|t| t.get("id").and_then(|x| x.as_i64()))
                    .filter(|&id| id != track_id)
                    .collect()
            })
            .unwrap_or_default();
        let body = serde_json::json!({
            "playlist": {
                "tracks": ids,
            }
        });
        self.api_json_mutate(
            reqwest::Method::PUT,
            &format!("/playlists/{}", playlist_id),
            &body,
        )
        .await
    }

    pub async fn rename_playlist(&self, playlist_id: i64, title: &str) -> Result<Value, String> {
        let clean = title.trim();
        if clean.is_empty() {
            return Err("Введите название".to_string());
        }
        let body = serde_json::json!({
            "playlist": {
                "title": clean,
            }
        });
        self.api_json_mutate(
            reqwest::Method::PUT,
            &format!("/playlists/{}", playlist_id),
            &body,
        )
        .await
    }

    pub async fn delete_playlist(&self, playlist_id: i64) -> Result<(), String> {
        self.api_mutate(
            reqwest::Method::DELETE,
            &format!("/playlists/{}", playlist_id),
        )
        .await
    }

    pub async fn get_playlist_tracks(&self, playlist_id: i64) -> Result<Vec<Value>, String> {
        let pl = self
            .api_get(&format!("/playlists/{}", playlist_id), &[], false)
            .await?;

        let raw_tracks = pl
            .get("tracks")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        if raw_tracks.is_empty() {
            return Ok(vec![]);
        }

        let mut hydrated_map = std::collections::HashMap::<i64, Value>::new();
        let mut stub_ids = Vec::new();

        for tr in &raw_tracks {
            if let Some(id) = tr.get("id").and_then(|v| v.as_i64()) {
                if tr.get("title").is_some() && tr.get("media").is_some() {
                    hydrated_map.insert(id, tr.clone());
                } else {
                    stub_ids.push(id);
                }
            }
        }

        for chunk in stub_ids.chunks(45) {
            let ids_param = chunk
                .iter()
                .map(|id| id.to_string())
                .collect::<Vec<_>>()
                .join(",");
            if let Ok(batch) = self.api_get("/tracks", &[("ids", ids_param)], false).await {
                if let Some(arr) = batch.as_array() {
                    for tr in arr {
                        if let Some(id) = tr.get("id").and_then(|v| v.as_i64()) {
                            hydrated_map.insert(id, tr.clone());
                        }
                    }
                }
            }
        }

        let ordered = raw_tracks
            .iter()
            .filter_map(|tr| tr.get("id").and_then(|v| v.as_i64()))
            .filter_map(|id| hydrated_map.get(&id).cloned())
            .collect();

        Ok(ordered)
    }

    pub async fn get_stream(&self) -> Result<Vec<Value>, String> {
        let val = self
            .api_get(
                "/stream",
                &[
                    ("limit", "40".to_string()),
                    ("linked_partitioning", "1".to_string()),
                ],
                true,
            )
            .await?;
        Ok(val
            .get("collection")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default())
    }

    pub async fn get_followings(&self) -> Result<Vec<Value>, String> {
        let uid = self.resolve_uid().await?;
        let val = self
            .api_get(
                &format!("/users/{}/followings", uid),
                &[
                    ("limit", "60".to_string()),
                    ("linked_partitioning", "1".to_string()),
                ],
                true,
            )
            .await?;
        Ok(val
            .get("collection")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default())
    }

    pub async fn get_related(&self, track_id: i64) -> Result<Vec<Value>, String> {
        let val = self
            .api_get(
                &format!("/tracks/{}/related", track_id),
                &[("limit", "16".to_string())],
                false,
            )
            .await?;
        Ok(val
            .get("collection")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default())
    }

    pub async fn search_all(&self, query: &str) -> Result<Value, String> {
        let q = query.trim().to_string();
        if q.is_empty() {
            return Ok(serde_json::json!({ "tracks": [], "users": [], "playlists": [] }));
        }

        let q_tracks = [("q", q.clone()), ("limit", "25".to_string())];
        let q_users = [("q", q.clone()), ("limit", "10".to_string())];
        let q_playlists = [("q", q), ("limit", "12".to_string())];

        let (tracks_res, users_res, playlists_res) = tokio::join!(
            self.api_get("/search/tracks", &q_tracks, false),
            self.api_get("/search/users", &q_users, false),
            self.api_get("/search/playlists", &q_playlists, false),
        );

        let tracks = tracks_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));
        let users = users_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));
        let playlists = playlists_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));

        Ok(serde_json::json!({
            "tracks": tracks,
            "users": users,
            "playlists": playlists
        }))
    }

    pub async fn get_artist_profile(&self, user_id: i64) -> Result<Value, String> {
        let p_user = format!("/users/{}", user_id);
        let p_tracks = format!("/users/{}/tracks", user_id);
        let p_albums = format!("/users/{}/albums", user_id);
        let p_playlists = format!("/users/{}/playlists_without_albums", user_id);

        let q_tracks = [("limit", "60".to_string())];
        let q_albums = [("limit", "40".to_string())];
        let q_playlists = [("limit", "25".to_string())];

        let (user_res, tracks_res, albums_res, playlists_res) = tokio::join!(
            self.api_get(&p_user, &[], false),
            self.api_get(&p_tracks, &q_tracks, false),
            self.api_get(&p_albums, &q_albums, false),
            self.api_get(&p_playlists, &q_playlists, false),
        );

        let user = user_res.unwrap_or(Value::Null);
        let tracks = tracks_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));
        let albums = albums_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));
        let playlists = playlists_res
            .ok()
            .and_then(|v| v.get("collection").cloned())
            .unwrap_or_else(|| serde_json::json!([]));

        Ok(serde_json::json!({
            "user": user,
            "tracks": tracks,
            "albums": albums,
            "playlists": playlists
        }))
    }

    pub async fn toggle_like(&self, track_id: i64, like: bool) -> Result<(), String> {
        let uid = self.resolve_uid().await?;
        let path = format!("/users/{}/track_likes/{}", uid, track_id);
        let method = if like {
            reqwest::Method::PUT
        } else {
            reqwest::Method::DELETE
        };
        self.api_mutate(method, &path).await
    }

    pub async fn resolve_stream(&self, track: Value) -> Result<ResolvedStream, String> {
        let port = *self.proxy_port.read().await;
        let track_auth = track
            .get("track_authorization")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());

        let transcodings = track
            .get("media")
            .and_then(|m| m.get("transcodings"))
            .and_then(|t| t.as_array())
            .cloned()
            .unwrap_or_default();

        if let Some(resolved) = self.try_pick_open_transcoding(&transcodings, track_auth.as_deref(), port).await {
            return Ok(resolved);
        }

        // Фоллбэк: поиск открытой версии этого же трека на SoundCloud (если исходный SNIP / encrypted)
        let title = track.get("title").and_then(|v| v.as_str()).unwrap_or("");
        let artist = track
            .get("user")
            .and_then(|u| u.get("username"))
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let target_dur = track
            .get("full_duration")
            .or_else(|| track.get("duration"))
            .and_then(|v| v.as_i64())
            .unwrap_or(0);

        if !title.is_empty() {
            let query = format!("{} {}", artist, title).trim().to_string();
            if let Ok(search_val) = self
                .api_get(
                    "/search/tracks",
                    &[("q", query), ("limit", "10".to_string())],
                    false,
                )
                .await
            {
                if let Some(col) = search_val.get("collection").and_then(|v| v.as_array()) {
                    for cand in col {
                        let cand_dur = cand
                            .get("full_duration")
                            .or_else(|| cand.get("duration"))
                            .and_then(|v| v.as_i64())
                            .unwrap_or(0);
                        if target_dur > 0 && (cand_dur - target_dur).abs() > 7500 {
                            continue;
                        }
                        let cand_auth = cand
                            .get("track_authorization")
                            .and_then(|v| v.as_str());
                        if let Some(c_trans) = cand
                            .get("media")
                            .and_then(|m| m.get("transcodings"))
                            .and_then(|t| t.as_array())
                        {
                            if let Some(mut res) = self.try_pick_open_transcoding(c_trans, cand_auth, port).await {
                                res.quality_badge = format!("Mirror {}", res.quality_badge);
                                return Ok(res);
                            }
                        }
                    }
                }
            }
        }

        Err("Трек недоступен для воспроизведения (только DRM/превью)".to_string())
    }

    async fn try_pick_open_transcoding(
        &self,
        transcodings: &[Value],
        track_auth: Option<&str>,
        port: u16,
    ) -> Option<ResolvedStream> {
        let mut ranked: Vec<(i32, &Value, bool, String)> = Vec::new();

        for tc in transcodings {
            let proto = tc
                .get("format")
                .and_then(|f| f.get("protocol"))
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let preset = tc.get("preset").and_then(|v| v.as_str()).unwrap_or("");
            let snipped = tc.get("snipped").and_then(|v| v.as_bool()).unwrap_or(false);

            if proto.contains("encrypted") {
                continue;
            }
            if proto != "progressive" && proto != "hls" {
                continue;
            }

            let mut score = if snipped { -100 } else { 0 };
            let badge: String;

            if preset.contains("aac_256") || preset.contains("aac_160") {
                score += 90;
                badge = "AAC 256".to_string();
            } else if proto == "progressive" && preset.contains("mp3") {
                score += 80;
                badge = "MP3 128".to_string();
            } else if proto == "hls" && preset.contains("mp3") {
                score += 70;
                badge = "HLS MP3".to_string();
            } else if preset.contains("opus") {
                score += 50;
                badge = "Opus".to_string();
            } else {
                score += 40;
                badge = "HLS".to_string();
            }

            ranked.push((score, tc, proto == "hls", badge));
        }

        ranked.sort_by(|a, b| b.0.cmp(&a.0));

        for (score, tc, is_hls, badge) in ranked {
            if score < 0 {
                continue;
            }
            if let Some(stream_endpoint) = tc.get("url").and_then(|v| v.as_str()) {
                let mut query = Vec::new();
                if let Some(auth) = track_auth {
                    query.push(("track_authorization", auth.to_string()));
                }
                if let Ok(res_json) = self.api_get(stream_endpoint, &query, false).await {
                    if let Some(direct_url) = res_json.get("url").and_then(|v| v.as_str()) {
                        let proxied = format!(
                            "http://127.0.0.1:{}/proxy?url={}",
                            port,
                            urlencoding::encode(direct_url)
                        );
                        return Some(ResolvedStream {
                            url: proxied,
                            is_hls,
                            quality_badge: badge,
                        });
                    }
                }
            }
        }
        None
    }

    fn clean_lyrics_noise(input: &str) -> String {
        let mut s = input.to_string();
        for pat in [r"\([^)]*\)", r"\[[^\]]*\]", r"\{[^}]*\}"] {
            if let Ok(re) = Regex::new(pat) {
                s = re.replace_all(&s, " ").to_string();
            }
        }
        for pat in [
            r"(?i)\b(prod\.?\s*by\s+[^\-\|]+|prod\.?\s+[^\-\|]+)",
            r"(?i)\b(feat\.?|ft\.?|featuring)\s+[^\-\|]+",
            r"(?i)\b(official\s*(audio|video|music\s*video|lyric\s*video)?|audio|slowed|reverb|sped\s*up|nightcore|bass\s*boosted|lyrics|hq|hd|free\s*dl|out\s*now)\b",
            r"\+",
        ] {
            if let Ok(re) = Regex::new(pat) {
                s = re.replace_all(&s, " ").to_string();
            }
        }
        if let Ok(ws) = Regex::new(r"\s+") {
            s = ws.replace_all(&s, " ").to_string();
        }
        s.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '|' | '•' | ':'))
            .to_string()
    }

    fn clean_lyrics_query(raw_title: &str, raw_artist: &str) -> (String, String) {
        let clean_raw = Self::clean_lyrics_noise(raw_title);
        for sep in [" - ", " — ", " – ", " | "] {
            if let Some(pos) = clean_raw.find(sep) {
                let left = clean_raw[..pos].trim();
                let right = clean_raw[pos + sep.len()..].trim();
                if !left.is_empty() && !right.is_empty() {
                    return (
                        Self::clean_lyrics_noise(left),
                        Self::clean_lyrics_noise(right),
                    );
                }
            }
        }
        (Self::clean_lyrics_noise(raw_artist), clean_raw)
    }

    fn build_lrclib_result(rec: &Value, query: &str) -> Option<Value> {
        let synced = rec
            .get("syncedLyrics")
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty());
        let plain = rec
            .get("plainLyrics")
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty());

        if synced.is_some() {
            return Some(json!({
                "syncedLyrics": synced,
                "plainLyrics": plain,
                "source": "LRCLIB • Синхронизировано",
                "matchedQuery": query,
                "isSynced": true
            }));
        }
        if plain.is_some() {
            return Some(json!({
                "syncedLyrics": Value::Null,
                "plainLyrics": plain,
                "source": "LRCLIB • Текст песни",
                "matchedQuery": query,
                "isSynced": false
            }));
        }
        None
    }

    fn build_direct_lyrics_client() -> Client {
        Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(12))
            .connect_timeout(Duration::from_secs(8))
            .user_agent(USER_AGENT)
            .build()
            .unwrap_or_else(|_| Client::new())
    }

    #[cfg(windows)]
    async fn curl_get_text(
        url_with_query: &str,
        headers: &[(&str, &str)],
        proxy_url: Option<&str>,
    ) -> Option<String> {
        let mut cmd = tokio::process::Command::new("curl.exe");
        cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
        cmd.args(["-sS", "-L", "--fail", "--max-time", "12"]);
        if let Some(p) = proxy_url {
            cmd.args(["-x", p]);
        }
        for (k, v) in headers {
            cmd.args(["-H", &format!("{k}: {v}")]);
        }
        cmd.arg(url_with_query);
        let output = cmd.output().await.ok()?;
        if output.status.success() {
            let text = String::from_utf8_lossy(&output.stdout).into_owned();
            if !text.trim().is_empty() {
                return Some(text);
            }
        }
        None
    }

    async fn lyrics_get_text(
        &self,
        url: &str,
        query: &[(&str, &str)],
        headers: &[(&str, &str)],
    ) -> Option<String> {
        // Для Genius Cloudflare блокирует JA3/JA4 fingerprint rustls (HTTP 403),
        // поэтому на Windows используем системный curl.exe (SChannel TLS) с откатом на прокси.
        #[cfg(windows)]
        if url.contains("genius.com") {
            let full_url = if query.is_empty() {
                url.to_string()
            } else {
                url::Url::parse_with_params(url, query)
                    .map(|u| u.to_string())
                    .unwrap_or_else(|_| url.to_string())
            };
            if let Some(text) = Self::curl_get_text(&full_url, headers, None).await {
                return Some(text);
            }
            let cfg = self.config.read().await.clone();
            if cfg.proxy_enabled && !cfg.proxy_host.trim().is_empty() && cfg.proxy_port > 0 {
                let scheme = if cfg.proxy_type.to_lowercase() == "http" {
                    "http"
                } else {
                    "socks5h"
                };
                let auth = if !cfg.proxy_username.trim().is_empty() {
                    format!("{}:{}@", cfg.proxy_username.trim(), cfg.proxy_password)
                } else {
                    String::new()
                };
                let p_url = format!("{scheme}://{auth}{}:{}", cfg.proxy_host.trim(), cfg.proxy_port);
                if let Some(text) = Self::curl_get_text(&full_url, headers, Some(&p_url)).await {
                    return Some(text);
                }
            }
        }

        let direct = Self::build_direct_lyrics_client();
        let mut req1 = direct.get(url).query(query);
        for (k, v) in headers {
            req1 = req1.header(*k, *v);
        }
        if let Ok(resp) = req1.send().await {
            if resp.status().is_success() {
                if let Ok(text) = resp.text().await {
                    return Some(text);
                }
            }
        }

        let proxied = self.client.read().await.clone();
        let mut req2 = proxied.get(url).query(query);
        for (k, v) in headers {
            req2 = req2.header(*k, *v);
        }
        if let Ok(resp) = req2.send().await {
            if resp.status().is_success() {
                if let Ok(text) = resp.text().await {
                    return Some(text);
                }
            }
        }
        None
    }

    fn normalized_tokens(s: &str) -> Vec<String> {
        s.to_lowercase()
            .split(|c: char| !c.is_alphanumeric())
            .filter(|t| t.chars().count() >= 2)
            .map(|t| t.to_string())
            .collect()
    }

    fn text_matches(expected: &str, candidate: &str) -> bool {
        let exp = expected.trim().to_lowercase();
        let cand = candidate.trim().to_lowercase();
        if exp.is_empty() || cand.is_empty() {
            return false;
        }
        if cand.contains(&exp) || exp.contains(&cand) {
            return true;
        }
        let exp_tokens: HashSet<String> = Self::normalized_tokens(&exp).into_iter().collect();
        let cand_tokens: HashSet<String> = Self::normalized_tokens(&cand).into_iter().collect();
        !exp_tokens.is_disjoint(&cand_tokens)
    }

    async fn fetch_lrclib_direct(
        &self,
        artist: &str,
        title: &str,
        duration: f64,
    ) -> Option<Value> {
        let dur_str = format!("{}", duration.round() as i64);
        let mut params: Vec<(&str, &str)> = vec![("artist_name", artist), ("track_name", title)];
        if duration > 15.0 {
            params.push(("duration", &dur_str));
        }
        let text = self
            .lyrics_get_text(
                "https://lrclib.net/api/get",
                &params,
                &[("User-Agent", "SoundCloudPlus-Desktop/1.1")],
            )
            .await?;
        let rec = serde_json::from_str::<Value>(&text).ok()?;
        Self::build_lrclib_result(&rec, &format!("{artist} - {title}"))
    }

    async fn fetch_lrclib_search(
        &self,
        query: &str,
        expected_artist: &str,
        duration: f64,
        strict_tolerance: Option<f64>,
        require_exact_title: Option<&str>,
    ) -> Option<Value> {
        let text = self
            .lyrics_get_text(
                "https://lrclib.net/api/search",
                &[("q", query)],
                &[("User-Agent", "SoundCloudPlus-Desktop/1.1")],
            )
            .await?;
        let items = serde_json::from_str::<Vec<Value>>(&text).ok()?;
        if items.is_empty() {
            return None;
        }

        let mut candidates: Vec<Value> = items;
        if !expected_artist.is_empty() {
            candidates.retain(|rec| {
                let rec_artist = rec.get("artistName").and_then(|v| v.as_str()).unwrap_or("");
                Self::text_matches(expected_artist, rec_artist)
            });
            if candidates.is_empty() {
                return None;
            }
        }
        if let Some(req_title) = require_exact_title {
            let target_norm = Self::normalized_tokens(req_title).join(" ");
            candidates.retain(|rec| {
                let rec_title = rec.get("trackName").and_then(|v| v.as_str()).unwrap_or("");
                let rec_norm = Self::normalized_tokens(rec_title).join(" ");
                !target_norm.is_empty() && rec_norm == target_norm
            });
        }
        if let Some(tol) = strict_tolerance {
            if duration > 15.0 {
                candidates.retain(|rec| {
                    rec.get("duration")
                        .and_then(|v| v.as_f64())
                        .map(|d| (d - duration).abs() <= tol)
                        .unwrap_or(false)
                });
            }
        }

        if candidates.is_empty() {
            return None;
        }

        candidates.sort_by(|a, b| {
            let a_sync = a
                .get("syncedLyrics")
                .and_then(|v| v.as_str())
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false);
            let b_sync = b
                .get("syncedLyrics")
                .and_then(|v| v.as_str())
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false);
            if a_sync != b_sync {
                return b_sync.cmp(&a_sync);
            }
            if duration > 15.0 {
                let da = a
                    .get("duration")
                    .and_then(|v| v.as_f64())
                    .map(|d| (d - duration).abs())
                    .unwrap_or(9999.0);
                let db = b
                    .get("duration")
                    .and_then(|v| v.as_f64())
                    .map(|d| (d - duration).abs())
                    .unwrap_or(9999.0);
                return da.partial_cmp(&db).unwrap_or(std::cmp::Ordering::Equal);
            }
            std::cmp::Ordering::Equal
        });

        for rec in &candidates {
            if let Some(built) = Self::build_lrclib_result(rec, query) {
                return Some(built);
            }
        }
        None
    }

    fn strip_excluded_divs(input: &str) -> String {
        let mut s = input.to_string();
        let marker = r#"data-exclude-from-selection="true""#;
        while let Some(m_pos) = s.find(marker) {
            let Some(div_start) = s[..m_pos].rfind("<div").or_else(|| s[..m_pos].rfind("<DIV")) else {
                break;
            };
            let Some(gt_rel) = s[m_pos + marker.len()..].find('>') else {
                break;
            };
            let mut depth = 1i32;
            let mut cursor = m_pos + marker.len() + gt_rel + 1;
            let mut remove_end: Option<usize> = None;
            while cursor < s.len() && depth > 0 {
                let tail = &s[cursor..];
                let next_open = tail.find("<div").or_else(|| tail.find("<DIV"));
                let next_close = tail.find("</div>").or_else(|| tail.find("</DIV>"));
                let Some(close_rel) = next_close else {
                    break;
                };
                if let Some(open_rel) = next_open {
                    if open_rel < close_rel {
                        depth += 1;
                        cursor += open_rel + 4;
                        continue;
                    }
                }
                depth -= 1;
                if depth == 0 {
                    remove_end = Some(cursor + close_rel + 6);
                }
                cursor += close_rel + 6;
            }
            if let Some(end_idx) = remove_end {
                s.replace_range(div_start..end_idx, "");
            } else {
                break;
            }
        }
        s
    }

    fn clean_genius_html_block(raw: &str) -> String {
        let mut s = Self::strip_excluded_divs(raw);
        if let Ok(br_re) = Regex::new(r"(?i)<br\s*/?>") {
            s = br_re.replace_all(&s, "\n").to_string();
        }
        if let Ok(block_re) = Regex::new(r"(?i)</p>|</div>") {
            s = block_re.replace_all(&s, "\n").to_string();
        }
        if let Ok(tag_re) = Regex::new(r"<[^>]+>") {
            s = tag_re.replace_all(&s, "").to_string();
        }
        for (k, v) in [
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#x27;", "'"),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&nbsp;", " "),
        ] {
            s = s.replace(k, v);
        }
        s
    }

    fn extract_genius_lyrics_from_html(html: &str) -> Option<String> {
        let marker = r#"data-lyrics-container="true""#;
        let mut chunks: Vec<String> = Vec::new();
        let mut search_from = 0usize;

        while let Some(rel) = html[search_from..].find(marker) {
            let marker_end = search_from + rel + marker.len();
            let Some(gt_rel) = html[marker_end..].find('>') else {
                break;
            };
            let content_start = marker_end + gt_rel + 1;
            let mut depth = 1i32;
            let mut cursor = content_start;
            let mut block_end: Option<usize> = None;

            while cursor < html.len() && depth > 0 {
                let tail = &html[cursor..];
                let next_open = tail.find("<div").or_else(|| tail.find("<DIV"));
                let next_close = tail.find("</div>").or_else(|| tail.find("</DIV>"));
                let Some(close_rel) = next_close else {
                    break;
                };
                if let Some(open_rel) = next_open {
                    if open_rel < close_rel {
                        depth += 1;
                        cursor += open_rel + 4;
                        continue;
                    }
                }
                depth -= 1;
                if depth == 0 {
                    block_end = Some(cursor + close_rel);
                }
                cursor += close_rel + 6;
            }

            if let Some(end_idx) = block_end {
                let raw_block = &html[content_start..end_idx];
                let cleaned = Self::clean_genius_html_block(raw_block).trim().to_string();
                if !cleaned.is_empty() {
                    chunks.push(cleaned);
                }
                search_from = end_idx;
            } else {
                break;
            }
        }

        if chunks.is_empty() {
            return None;
        }
        let mut joined = chunks.join("\n\n");
        if let Ok(nl_re) = Regex::new(r"\n{3,}") {
            joined = nl_re.replace_all(&joined, "\n\n").to_string();
        }
        let joined = joined.trim().to_string();
        if joined.is_empty() {
            None
        } else {
            Some(joined)
        }
    }

    async fn fetch_genius_lyrics(
        &self,
        query: &str,
        expected_artist: &str,
        expected_title: &str,
    ) -> Option<Value> {
        let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
        let body = self
            .lyrics_get_text(
                "https://genius.com/api/search/multi",
                &[("per_page", "5"), ("q", query)],
                &[
                    ("User-Agent", ua),
                    ("Accept", "application/json"),
                    ("Accept-Language", "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7"),
                ],
            )
            .await?;
        let json = serde_json::from_str::<Value>(&body).ok()?;
        let sections = json.get("response")?.get("sections")?.as_array()?;
        let mut scored: Vec<(i32, String)> = Vec::new();
        for sec in sections {
            if let Some(hits) = sec.get("hits").and_then(|v| v.as_array()) {
                for hit in hits {
                    if hit.get("type").and_then(|v| v.as_str()) != Some("song") {
                        continue;
                    }
                    let Some(res) = hit.get("result") else {
                        continue;
                    };
                    let Some(u) = res.get("url").and_then(|v| v.as_str()) else {
                        continue;
                    };
                    let full_title = res.get("full_title").and_then(|v| v.as_str()).unwrap_or("");
                    let song_title = res.get("title").and_then(|v| v.as_str()).unwrap_or("");
                    let artist_names = res.get("artist_names").and_then(|v| v.as_str()).unwrap_or("");
                    let lower_artist = artist_names.to_lowercase();
                    if lower_artist.contains("genius russia") || lower_artist == "genius" {
                        continue;
                    }
                    let mut score = 0;
                    let artist_ok = !expected_artist.is_empty()
                        && (Self::text_matches(expected_artist, artist_names)
                            || Self::text_matches(expected_artist, full_title));
                    let title_ok = !expected_title.is_empty()
                        && (Self::text_matches(expected_title, song_title)
                            || Self::text_matches(expected_title, full_title));
                    if artist_ok {
                        score += 50;
                    }
                    if title_ok {
                        score += 40;
                    }
                    // Если известен артист, требуем совпадение артиста (чтобы не ловить чужие треки с тем же названием)
                    if !expected_artist.is_empty() && !artist_ok {
                        continue;
                    }
                    if !expected_title.is_empty() && !title_ok {
                        continue;
                    }
                    scored.push((score, u.to_string()));
                }
            }
        }
        scored.sort_by(|a, b| b.0.cmp(&a.0));
        let url = scored.first()?.1.clone();
        let html = self
            .lyrics_get_text(
                &url,
                &[],
                &[
                    ("User-Agent", ua),
                    ("Accept-Language", "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7"),
                ],
            )
            .await?;
        let plain = Self::extract_genius_lyrics_from_html(&html)?;
        Some(json!({
            "syncedLyrics": Value::Null,
            "plainLyrics": plain,
            "source": "Genius • Текст песни",
            "matchedQuery": query,
            "isSynced": false
        }))
    }

    async fn perform_lyrics_search(
        &self,
        artist: &str,
        title: &str,
        full_query: &str,
        duration: f64,
    ) -> Value {
        let mut plain_fallback: Option<Value> = None;

        // Шаг 1: LRCLIB (/api/get + /api/search с обязательным совпадением артиста)
        if !artist.is_empty() && !title.is_empty() {
            if let Some(direct) = self.fetch_lrclib_direct(artist, title, duration).await {
                if direct.get("isSynced").and_then(|v| v.as_bool()).unwrap_or(false) {
                    return direct;
                }
                plain_fallback = Some(direct);
            }
        }

        if !full_query.is_empty() {
            if let Some(searched) = self
                .fetch_lrclib_search(full_query, artist, duration, None, None)
                .await
            {
                if searched.get("isSynced").and_then(|v| v.as_bool()).unwrap_or(false) {
                    return searched;
                }
                if plain_fallback.is_none() {
                    plain_fallback = Some(searched);
                }
            }
        }

        // Шаг 2: Genius (артист + название) — приоритетнее слепого поиска по одному названию
        if !full_query.is_empty() {
            if let Some(genius) = self.fetch_genius_lyrics(full_query, artist, title).await {
                return genius;
            }
        }

        if let Some(plain) = plain_fallback {
            return plain;
        }

        // Шаг 3: Поиск только по названию допускается ТОЛЬКО если артист неизвестен (например, ручной поиск по фразе)
        if artist.is_empty() && !title.is_empty() && title.to_lowercase() != full_query.to_lowercase() {
            if let Some(genius) = self.fetch_genius_lyrics(title, "", title).await {
                return genius;
            }
        }

        Value::Null
    }

    fn lyrics_cache_file(track_id: i64) -> std::path::PathBuf {
        AppConfig::lyrics_cache_dir().join(format!("lyrics_v3_{track_id}.json"))
    }

    fn load_cached_lyrics(track_id: i64) -> Option<Value> {
        let path = Self::lyrics_cache_file(track_id);
        let raw = std::fs::read_to_string(path).ok()?;
        let val = serde_json::from_str::<Value>(&raw).ok()?;
        if val.is_null() {
            None
        } else {
            Some(val)
        }
    }

    fn save_cached_lyrics(track_id: i64, val: &Value) {
        if val.is_null() {
            return;
        }
        if let Ok(raw) = serde_json::to_string(val) {
            let _ = std::fs::write(Self::lyrics_cache_file(track_id), raw);
        }
    }

    pub fn lyrics_cache_stats() -> Value {
        let dir = AppConfig::lyrics_cache_dir();
        let mut count: u64 = 0;
        let mut bytes: u64 = 0;
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                if let Ok(meta) = entry.metadata() {
                    if meta.is_file() {
                        count += 1;
                        bytes += meta.len();
                    }
                }
            }
        }
        json!({ "count": count, "bytes": bytes })
    }

    pub fn clear_lyrics_cache() -> Result<(), String> {
        let dir = AppConfig::lyrics_cache_dir();
        if let Ok(entries) = std::fs::read_dir(&dir) {
            for entry in entries.flatten() {
                let _ = std::fs::remove_file(entry.path());
            }
        }
        Ok(())
    }

    pub async fn fetch_lyrics(
        &self,
        track_id: Option<i64>,
        artist: &str,
        title: &str,
        duration_sec: Option<f64>,
    ) -> Result<Value, String> {
        if let Some(tid) = track_id {
            if let Some(cached) = Self::load_cached_lyrics(tid) {
                return Ok(cached);
            }
        }
        let (clean_artist, clean_title) = Self::clean_lyrics_query(title, artist);
        let full_query = [clean_artist.as_str(), clean_title.as_str()]
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        let effective_q = if full_query.is_empty() {
            title.trim().to_string()
        } else {
            full_query
        };
        let res = self
            .perform_lyrics_search(
                &clean_artist,
                &clean_title,
                &effective_q,
                duration_sec.unwrap_or(0.0),
            )
            .await;
        if let Some(tid) = track_id {
            Self::save_cached_lyrics(tid, &res);
        }
        Ok(res)
    }

    pub async fn search_lyrics_manual(
        &self,
        track_id: Option<i64>,
        query: &str,
    ) -> Result<Value, String> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Value::Null);
        }
        let (clean_artist, clean_title) = Self::clean_lyrics_query(trimmed, "");
        let effective_title = if clean_title.is_empty() {
            trimmed.to_string()
        } else {
            clean_title
        };
        let res = self
            .perform_lyrics_search(&clean_artist, &effective_title, trimmed, 0.0)
            .await;
        if let Some(tid) = track_id {
            Self::save_cached_lyrics(tid, &res);
        }
        Ok(res)
    }

    // MARK: - Поиск топ-5 источников звука (SoundCloud + YouTube Official без ремиксов/битов)

    pub async fn find_audio_sources(&self, track: Value) -> Result<Vec<AudioSourceCandidate>, String> {
        let raw_title = track.get("title").and_then(|v| v.as_str()).unwrap_or("");
        let raw_artist = track
            .get("user")
            .and_then(|u| u.get("username"))
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let target_dur_sec = (track
            .get("full_duration")
            .or_else(|| track.get("duration"))
            .and_then(|v| v.as_i64())
            .unwrap_or(0)
            / 1000)
            .max(0) as u64;

        let clean_re = Regex::new(r"(?i)(\([^)]*\)|\[[^\]]*\]|feat\.?[^-–—]*|ft\.?[^-–—]*|prod\.?[^-–—]*|official\s*(audio|video)|explicit)").unwrap();
        let clean_title = clean_re.replace_all(raw_title, " ").split_whitespace().collect::<Vec<_>>().join(" ");
        let clean_artist = clean_re.replace_all(raw_artist, " ").split_whitespace().collect::<Vec<_>>().join(" ");

        let base_query = if clean_title.to_lowercase().contains(&clean_artist.to_lowercase()) && !clean_artist.is_empty() {
            clean_title.clone()
        } else {
            format!("{} - {}", clean_artist, clean_title).trim_matches(|c| c == '-' || c == ' ').to_string()
        };

        let mut candidates: Vec<AudioSourceCandidate> = Vec::new();
        let mut seen_ids = HashSet::<String>::new();

        // 1. Открытые копии на SoundCloud
        let sc_query = format!("{} {}", clean_artist, clean_title).trim().to_string();
        if !sc_query.is_empty() {
            let q_sc = [("q", sc_query), ("limit", "10".to_string())];
            if let Ok(sc_val) = self.api_get("/search/tracks", &q_sc, false).await {
                if let Some(col) = sc_val.get("collection").and_then(|v| v.as_array()) {
                    for cand in col {
                        let cid = cand.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
                        let has_open = cand
                            .get("media")
                            .and_then(|m| m.get("transcodings"))
                            .and_then(|t| t.as_array())
                            .map(|arr| {
                                arr.iter().any(|tc| {
                                    let proto = tc.get("format").and_then(|f| f.get("protocol")).and_then(|v| v.as_str()).unwrap_or("");
                                    let snipped = tc.get("snipped").and_then(|v| v.as_bool()).unwrap_or(false);
                                    !snipped && !proto.contains("encrypted") && (proto == "hls" || proto == "progressive")
                                })
                            })
                            .unwrap_or(false);
                        if !has_open {
                            continue;
                        }
                        let dur = (cand
                            .get("full_duration")
                            .or_else(|| cand.get("duration"))
                            .and_then(|v| v.as_i64())
                            .unwrap_or(0)
                            / 1000)
                            .max(0) as u64;
                        if target_dur_sec > 0 && dur.abs_diff(target_dur_sec) > 6 {
                            continue;
                        }
                        let key = format!("sc_{}", cid);
                        if !seen_ids.insert(key.clone()) {
                            continue;
                        }
                        let c_title = cand.get("title").and_then(|v| v.as_str()).unwrap_or("Трек").to_string();
                        let c_author = cand.get("user").and_then(|u| u.get("username")).and_then(|v| v.as_str()).unwrap_or("SoundCloud").to_string();
                        let diff_bonus = if target_dur_sec > 0 && dur.abs_diff(target_dur_sec) <= 2 { 25 } else { 10 };
                        candidates.push(AudioSourceCandidate {
                            id: key,
                            kind: "soundcloud".to_string(),
                            title: c_title,
                            channel: c_author,
                            duration_sec: dur,
                            badge: "SoundCloud".to_string(),
                            video_id: None,
                            track_json: Some(cand.clone()),
                            score: 65 + diff_bonus,
                        });
                    }
                }
            }
        }

        // 2. Каскадный поиск YouTube Official (Topic -> Official Audio -> базовый)
        let stop_words = [
            "remix", "rmx", "flip", "edit", "bootleg", "mashup", "slowed", "reverb",
            "sped up", "speed up", "nightcore", "8d", "bass boosted", "instrumental",
            "type beat", "beat", "karaoke", "cover", "live", "concert", "reaction",
            "snippet", "teaser", "loop", "extended", "reprod", "tiktok",
        ];
        let orig_lower = format!("{} {}", raw_title, raw_artist).to_lowercase();

        let yt_queries = [
            format!("{} Topic", base_query),
            format!("{} Official Audio", base_query),
            base_query.clone(),
        ];

        for (q_idx, q) in yt_queries.iter().enumerate() {
            if let Ok(yt_hits) = self.search_youtube_videos(q).await {
                for (vid, title, channel, dur_sec) in yt_hits {
                    let key = format!("yt_{}", vid);
                    if !seen_ids.insert(key.clone()) {
                        continue;
                    }
                    let combined_lower = format!("{} {}", title, channel).to_lowercase();
                    if stop_words.iter().any(|w| combined_lower.contains(w) && !orig_lower.contains(w)) {
                        continue;
                    }
                    if target_dur_sec > 0 && dur_sec > 0 && dur_sec.abs_diff(target_dur_sec) > 8 {
                        continue;
                    }

                    let mut score: i32 = 40 - (q_idx as i32 * 5);
                    let ch_lower = channel.to_lowercase();
                    let t_lower = title.to_lowercase();

                    if ch_lower.ends_with("- topic") || (!clean_artist.is_empty() && ch_lower.contains(&clean_artist.to_lowercase())) {
                        score += 50;
                    }
                    if t_lower.contains("official audio") || t_lower.contains("audio") {
                        score += 30;
                    }
                    if t_lower.contains("official video") || t_lower.contains("music video") || t_lower.contains("клип") {
                        score -= 40;
                    }
                    if target_dur_sec > 0 && dur_sec > 0 {
                        let diff = dur_sec.abs_diff(target_dur_sec);
                        if diff <= 2 {
                            score += 25;
                        } else if diff <= 4 {
                            score += 12;
                        } else {
                            score -= 15;
                        }
                    }

                    candidates.push(AudioSourceCandidate {
                        id: key,
                        kind: "youtube".to_string(),
                        title,
                        channel,
                        duration_sec: dur_sec,
                        badge: "YT Official".to_string(),
                        video_id: Some(vid),
                        track_json: None,
                        score,
                    });
                }
            }
            if candidates.iter().filter(|c| c.kind == "youtube" && c.score >= 85).count() >= 3 {
                break;
            }
        }

        candidates.sort_by(|a, b| b.score.cmp(&a.score));
        candidates.truncate(5);
        Ok(candidates)
    }

    async fn search_youtube_videos(&self, query: &str) -> Result<Vec<(String, String, String, u64)>, String> {
        let client = self.client.read().await.clone();
        let resp = client
            .get("https://www.youtube.com/results")
            .query(&[("search_query", query)])
            .header(header::COOKIE, "CONSENT=YES+cb; SOCS=CAI")
            .header(header::ACCEPT_LANGUAGE, "en-US,en;q=0.9")
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let html = resp.text().await.map_err(|e| e.to_string())?;
        let marker = "var ytInitialData = ";
        let start = match html.find(marker) {
            Some(i) => i + marker.len(),
            None => return Ok(vec![]),
        };
        let slice = &html[start..];
        let end = match slice.find(";</script>") {
            Some(i) => i,
            None => return Ok(vec![]),
        };
        let json: Value = serde_json::from_str(&slice[..end]).unwrap_or(Value::Null);

        let mut results = Vec::new();
        collect_yt_renderers(&json, &mut results);
        Ok(results)
    }
}

fn collect_yt_renderers(val: &Value, out: &mut Vec<(String, String, String, u64)>) {
    if out.len() >= 14 {
        return;
    }
    match val {
        Value::Object(map) => {
            if let Some(vr) = map.get("videoRenderer") {
                if let Some(vid) = vr.get("videoId").and_then(|v| v.as_str()) {
                    let title = vr
                        .get("title")
                        .and_then(|t| t.get("runs"))
                        .and_then(|r| r.as_array())
                        .and_then(|a| a.first())
                        .and_then(|x| x.get("text"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let channel = vr
                        .get("ownerText")
                        .and_then(|t| t.get("runs"))
                        .and_then(|r| r.as_array())
                        .and_then(|a| a.first())
                        .and_then(|x| x.get("text"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let dur_text = vr
                        .get("lengthText")
                        .and_then(|t| t.get("simpleText"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("");
                    let dur_sec = parse_mmss(dur_text);
                    if !title.is_empty() && dur_sec > 0 {
                        out.push((vid.to_string(), title, channel, dur_sec));
                    }
                }
            }
            for v in map.values() {
                collect_yt_renderers(v, out);
            }
        }
        Value::Array(arr) => {
            for v in arr {
                collect_yt_renderers(v, out);
            }
        }
        _ => {}
    }
}

fn parse_mmss(s: &str) -> u64 {
    let parts: Vec<u64> = s.split(':').filter_map(|p| p.trim().parse::<u64>().ok()).collect();
    match parts.len() {
        2 => parts[0] * 60 + parts[1],
        3 => parts[0] * 3600 + parts[1] * 60 + parts[2],
        _ => 0,
    }
}
