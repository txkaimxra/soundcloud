use crate::config::AppConfig;
use regex::Regex;
use reqwest::{header, Client, Proxy};
use serde::{Deserialize, Serialize};
use serde_json::Value;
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
        if status.as_u16() == 401 || status.as_u16() == 403 {
            // Однократное обновление client_id при 401/403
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

    pub async fn check_ping(&self) -> PingResult {
        let start = Instant::now();
        match self.ensure_client_id(false).await {
            Ok(cid) => {
                let elapsed = start.elapsed().as_millis() as u64;
                PingResult {
                    ok: true,
                    latency_ms: elapsed,
                    message: format!("Подключено ({} мс, client_id: {}…)", elapsed, &cid[..cid.len().min(8)]),
                }
            }
            Err(e) => PingResult {
                ok: false,
                latency_ms: 0,
                message: e,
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

        // 2. Библиотека (/me/library/all)
        if let Ok(val) = self
            .api_get("/me/library/all", &[("limit", "50".to_string())], true)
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

        Ok(result)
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

    pub async fn fetch_lyrics(&self, artist: &str, title: &str) -> Result<Value, String> {
        let clean_re = Regex::new(r"(?i)(\([^)]*\)|\[[^\]]*\]|feat\.?.*|ft\.?.*|prod\.?.*|official\s*(audio|video)|slowed|reverb|sped\s*up)").unwrap();
        let clean_title = clean_re.replace_all(title, "").trim().to_string();
        let clean_artist = clean_re.replace_all(artist, "").trim().to_string();
        let q = if clean_title.contains(" - ") || clean_title.contains(" — ") {
            clean_title.clone()
        } else {
            format!("{} {}", clean_artist, clean_title).trim().to_string()
        };

        let client = self.client.read().await.clone();
        let resp = client
            .get("https://lrclib.net/api/search")
            .query(&[("q", q)])
            .send()
            .await
            .map_err(|e| e.to_string())?;

        if !resp.status().is_success() {
            return Ok(Value::Null);
        }

        let items = resp.json::<Vec<Value>>().await.unwrap_or_default();
        // Приоритет — записи с syncedLyrics
        if let Some(synced) = items
            .iter()
            .find(|it| it.get("syncedLyrics").and_then(|v| v.as_str()).map(|s| !s.trim().is_empty()).unwrap_or(false))
        {
            return Ok(synced.clone());
        }
        if let Some(plain) = items
            .iter()
            .find(|it| it.get("plainLyrics").and_then(|v| v.as_str()).map(|s| !s.trim().is_empty()).unwrap_or(false))
        {
            return Ok(plain.clone());
        }
        Ok(Value::Null)
    }
}
