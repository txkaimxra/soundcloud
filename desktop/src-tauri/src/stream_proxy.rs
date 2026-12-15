use axum::{
    body::Body,
    extract::{Query, State},
    http::{header, HeaderMap, HeaderValue, StatusCode},
    response::Response,
    routing::get,
    Router,
};
use serde::Deserialize;
use std::sync::Arc;
use tokio::net::TcpListener;
use tokio::sync::RwLock;
use url::Url;

#[derive(Clone)]
pub struct ProxyServerState {
    pub client: Arc<RwLock<reqwest::Client>>,
    pub port: u16,
}

#[derive(Deserialize)]
struct ProxyQuery {
    url: String,
}

pub async fn start_stream_proxy(client: Arc<RwLock<reqwest::Client>>) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0")
        .await
        .expect("Failed to bind local stream proxy");
    let port = listener.local_addr().unwrap().port();

    let state = ProxyServerState { client, port };
    let app = Router::new()
        .route("/proxy", get(handle_proxy))
        .with_state(state);

    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    port
}

async fn handle_proxy(
    State(state): State<ProxyServerState>,
    Query(query): Query<ProxyQuery>,
    req_headers: HeaderMap,
) -> Response {
    let target_url = query.url;
    let client = state.client.read().await.clone();

    let mut req = client.get(&target_url).header(
        header::USER_AGENT,
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    );

    if let Some(range) = req_headers.get(header::RANGE) {
        if let Ok(r) = range.to_str() {
            req = req.header(header::RANGE, r);
        }
    }

    let upstream = match req.send().await {
        Ok(res) => res,
        Err(err) => {
            return Response::builder()
                .status(StatusCode::BAD_GATEWAY)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(Body::from(format!("Proxy error: {}", err)))
                .unwrap();
        }
    };

    let status = StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::OK);
    let content_type = upstream
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("application/octet-stream")
        .to_string();

    let is_m3u8 = target_url.contains(".m3u8")
        || content_type.contains("mpegurl")
        || content_type.contains("x-mpegURL");

    if is_m3u8 {
        let text = match upstream.text().await {
            Ok(t) => t,
            Err(e) => {
                return Response::builder()
                    .status(StatusCode::BAD_GATEWAY)
                    .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                    .body(Body::from(format!("M3U8 read error: {}", e)))
                    .unwrap();
            }
        };

        let base = Url::parse(&target_url).ok();
        let rewritten = rewrite_m3u8(&text, base.as_ref(), state.port);

        return Response::builder()
            .status(status)
            .header(header::CONTENT_TYPE, "application/vnd.apple.mpegurl")
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
            .header(header::CACHE_CONTROL, "no-cache")
            .body(Body::from(rewritten))
            .unwrap();
    }

    let is_image = content_type.starts_with("image/")
        || target_url.ends_with(".jpg")
        || target_url.ends_with(".png");

    let mut builder = Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, content_type)
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
        .header(
            header::CACHE_CONTROL,
            if is_image {
                "public, max-age=86400, immutable"
            } else {
                "no-cache"
            },
        )
        .header(header::ACCESS_CONTROL_EXPOSE_HEADERS, "Content-Length, Content-Range, Accept-Ranges");

    for h in [header::CONTENT_LENGTH, header::CONTENT_RANGE, header::ACCEPT_RANGES] {
        if let Some(val) = upstream.headers().get(&h) {
            if let Ok(hv) = HeaderValue::from_bytes(val.as_bytes()) {
                builder = builder.header(h, hv);
            }
        }
    }

    let stream = upstream.bytes_stream();
    builder.body(Body::from_stream(stream)).unwrap()
}

fn rewrite_m3u8(content: &str, base: Option<&Url>, port: u16) -> String {
    let mut out = String::with_capacity(content.len() * 2);
    for line in content.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            out.push('\n');
            continue;
        }
        if trimmed.starts_with('#') {
            // Переписываем URI="..." внутри #EXT-X-KEY / #EXT-X-MAP
            if let Some(idx) = trimmed.find("URI=\"") {
                let before = &trimmed[..idx + 5];
                let rest = &trimmed[idx + 5..];
                if let Some(end_idx) = rest.find('"') {
                    let uri = &rest[..end_idx];
                    let after = &rest[end_idx..];
                    let abs = resolve_url(uri, base);
                    let proxied = format!(
                        "http://127.0.0.1:{}/proxy?url={}",
                        port,
                        urlencoding::encode(&abs)
                    );
                    out.push_str(before);
                    out.push_str(&proxied);
                    out.push_str(after);
                    out.push('\n');
                    continue;
                }
            }
            out.push_str(trimmed);
            out.push('\n');
        } else {
            let abs = resolve_url(trimmed, base);
            let proxied = format!(
                "http://127.0.0.1:{}/proxy?url={}",
                port,
                urlencoding::encode(&abs)
            );
            out.push_str(&proxied);
            out.push('\n');
        }
    }
    out
}

fn resolve_url(raw: &str, base: Option<&Url>) -> String {
    if raw.starts_with("http://") || raw.starts_with("https://") {
        return raw.to_string();
    }
    if let Some(b) = base {
        if let Ok(joined) = b.join(raw) {
            return joined.to_string();
        }
    }
    raw.to_string()
}
