#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Тестовый скрипт проверки SoundCloud API v2 (только стандартная библиотека Python).

Проверяет:
1. Автоматический парсинг актуального client_id из JS-бандлов soundcloud.com.
2. Получение профиля (/me), лайков (/users/{id}/likes, /users/{id}/track_likes)
   и плейлистов (/users/{id}/playlists_without_albums, /me/library/all)
   при переданном oauth_token (--token или переменная окружения SC_OAUTH_TOKEN).
3. Резолв прямой ссылки на аудиопоток из media.transcodings (с передачей track_authorization,
   обработкой HTTP 404 / DRM-треков и поддержкой progressive .mp3 и HLS .m3u8 / Go+).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

WEB_BASE_URL = "https://soundcloud.com"
API_V2_BASE_URL = "https://api-v2.soundcloud.com"
USER_AGENT = (
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
)
DESKTOP_USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
)


class SoundCloudTester:
    def __init__(self, oauth_token: Optional[str] = None, proxy_url: Optional[str] = None, timeout: int = 15) -> None:
        self.oauth_token = self._normalize_token(oauth_token)
        self.timeout = timeout
        self.client_id: Optional[str] = None

        handlers: List[urllib.request.BaseHandler] = []
        if proxy_url:
            handlers.append(urllib.request.ProxyHandler({"http": proxy_url, "https": proxy_url}))
        ssl_ctx = ssl.create_default_context()
        handlers.append(urllib.request.HTTPSHandler(context=ssl_ctx))
        self.opener = urllib.request.build_opener(*handlers)

    @staticmethod
    def _normalize_token(token: Optional[str]) -> Optional[str]:
        if not token:
            return None
        cleaned = token.strip()
        for prefix in ("OAuth ", "oauth ", "Bearer ", "bearer "):
            if cleaned.startswith(prefix):
                cleaned = cleaned[len(prefix):].strip()
        return cleaned or None

    def _request_raw(
        self,
        url: str,
        headers: Optional[Dict[str, str]] = None,
        use_auth: bool = False,
    ) -> Tuple[int, bytes]:
        req_headers = {
            "User-Agent": DESKTOP_USER_AGENT,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7",
            "Origin": WEB_BASE_URL,
            "Referer": f"{WEB_BASE_URL}/",
        }
        if headers:
            req_headers.update(headers)
        if use_auth and self.oauth_token:
            req_headers["Authorization"] = f"OAuth {self.oauth_token}"

        request = urllib.request.Request(url, headers=req_headers, method="GET")
        with self.opener.open(request, timeout=self.timeout) as response:
            status = getattr(response, "status", 200)
            body = response.read()
            return status, body

    def _request_json(
        self,
        path_or_url: str,
        params: Optional[Dict[str, Any]] = None,
        use_auth: bool = False,
    ) -> Any:
        url = path_or_url if path_or_url.startswith("http") else f"{API_V2_BASE_URL}{path_or_url}"
        query_params = dict(params or {})
        if self.client_id and "client_id" not in query_params and "client_id=" not in url:
            query_params["client_id"] = self.client_id

        if query_params:
            sep = "&" if "?" in url else "?"
            url = f"{url}{sep}{urllib.parse.urlencode(query_params)}"

        _, raw = self._request_raw(url, use_auth=use_auth)
        return json.loads(raw.decode("utf-8"))

    def extract_client_id(self) -> str:
        """Парсит актуальный client_id из веб-бандлов soundcloud.com."""
        started = time.perf_counter()
        _, html_bytes = self._request_raw(
            WEB_BASE_URL,
            headers={"Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"},
        )
        html = html_bytes.decode("utf-8", errors="ignore")

        script_urls = re.findall(r'https://a-v2\.sndcdn\.com/assets/[^\s"\'<>]+\.js', html)
        if not script_urls:
            raise RuntimeError("Не удалось найти ссылки на JS-бандлы на главной странице soundcloud.com")

        # В бандлах SoundCloud client_id обычно находится в последних чанках приложения
        patterns = [
            re.compile(r'client_id\s*:\s*"([a-zA-Z0-9]{32})"'),
            re.compile(r'client_id=([a-zA-Z0-9]{32})'),
            re.compile(r'"client_id"\s*:\s*"([a-zA-Z0-9]{32})"'),
        ]

        candidates: List[str] = []
        for script_url in reversed(script_urls):
            try:
                _, js_bytes = self._request_raw(script_url, headers={"Accept": "*/*"})
                js_text = js_bytes.decode("utf-8", errors="ignore")
                for pattern in patterns:
                    matches = pattern.findall(js_text)
                    for match in matches:
                        if match not in candidates:
                            candidates.append(match)
                if candidates:
                    break
            except Exception:
                continue

        if not candidates:
            raise RuntimeError("Не удалось извлечь client_id из JS-бандлов SoundCloud")

        self.client_id = candidates[0]
        elapsed_ms = int((time.perf_counter() - started) * 1000)
        print(f"[OK] Извлечён client_id: {self.client_id} (проверено бандлов: {len(script_urls)}, {elapsed_ms} мс)")
        return self.client_id

    def fetch_me(self) -> Dict[str, Any]:
        data = self._request_json("/me", use_auth=True)
        username = data.get("username", "Неизвестно")
        user_id = data.get("id")
        subs = data.get("consumer_subscriptions") or []
        is_go_plus = any(
            (sub.get("product") or {}).get("id") in ("go", "go-plus", "high_tier")
            for sub in subs
            if isinstance(sub, dict)
        )
        tier = "SoundCloud Go+" if is_go_plus else "Free"
        print(f"[OK] Профиль /me: {username} (id={user_id}, подписка={tier})")
        return data

    def fetch_likes(self, user_id: int, limit: int = 15) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
        """
        В SoundCloud API v2 устаревший путь /me/likes отдаёт 404 Not Found.
        Актуальные эндпоинты: /users/{id}/likes и /users/{id}/track_likes.
        """
        endpoints = [
            f"/users/{user_id}/likes",
            f"/users/{user_id}/track_likes",
        ]

        last_error: Optional[Exception] = None
        for endpoint in endpoints:
            try:
                payload = self._request_json(
                    endpoint,
                    params={"limit": limit, "linked_partitioning": 1},
                    use_auth=True,
                )
                collection = payload.get("collection") or []
                tracks: List[Dict[str, Any]] = []
                liked_playlists: List[Dict[str, Any]] = []
                for item in collection:
                    if isinstance(item, dict):
                        track = item.get("track") or (item if item.get("kind") == "track" else None)
                        if isinstance(track, dict) and track.get("id"):
                            tracks.append(track)
                        pl = item.get("playlist")
                        if isinstance(pl, dict) and pl.get("id"):
                            liked_playlists.append(pl)
                print(
                    f"[OK] Лайки ({endpoint}): получено {len(tracks)} треков, "
                    f"{len(liked_playlists)} плейлистов (всего элементов={len(collection)})"
                )
                return tracks, liked_playlists
            except urllib.error.HTTPError as exc:
                last_error = exc
                if exc.code == 404:
                    continue
                raise
            except Exception as exc:
                last_error = exc

        raise RuntimeError(f"Ошибка получения лайков: {last_error}")

    def fetch_playlists(
        self,
        user_id: int,
        extra_liked_playlists: Optional[List[Dict[str, Any]]] = None,
        limit: int = 20,
    ) -> List[Dict[str, Any]]:
        """
        В SoundCloud API v2 путь /me/playlists отдаёт HTTP 404 Not Found.
        Используем /users/{id}/playlists_without_albums (с фолбэком на /users/{id}/playlists)
        и дополняем сохранёнными плейлистами из /me/library/all.
        """
        collected: List[Dict[str, Any]] = []
        seen_ids = set()

        primary_endpoints = [
            f"/users/{user_id}/playlists_without_albums",
            f"/users/{user_id}/playlists",
        ]

        used_endpoint = None
        for endpoint in primary_endpoints:
            try:
                payload = self._request_json(
                    endpoint,
                    params={"limit": limit, "linked_partitioning": 1},
                    use_auth=True,
                )
                items = payload if isinstance(payload, list) else (payload.get("collection") or [])
                for pl in items:
                    if isinstance(pl, dict) and pl.get("id") and pl["id"] not in seen_ids:
                        seen_ids.add(pl["id"])
                        collected.append(pl)
                used_endpoint = endpoint
                break
            except urllib.error.HTTPError as exc:
                if exc.code == 404:
                    continue
                raise

        # Дополнительно проверяем библиотеку /me/library/all (лайкнутые/сохранённые плейлисты)
        try:
            lib_payload = self._request_json(
                "/me/library/all",
                params={"limit": limit},
                use_auth=True,
            )
            for entry in (lib_payload.get("collection") or []):
                if isinstance(entry, dict):
                    pl = entry.get("playlist")
                    if isinstance(pl, dict) and pl.get("id") and pl["id"] not in seen_ids:
                        seen_ids.add(pl["id"])
                        collected.append(pl)
        except urllib.error.HTTPError as exc:
            if exc.code not in (404, 401, 403):
                print(f"[WARN] /me/library/all вернул HTTP {exc.code}: {exc.reason}")
        except Exception:
            pass

        for pl in (extra_liked_playlists or []):
            if isinstance(pl, dict) and pl.get("id") and pl["id"] not in seen_ids:
                seen_ids.add(pl["id"])
                collected.append(pl)

        label = used_endpoint or "/me/library/all"
        print(f"[OK] Плейлисты ({label}): получено {len(collected)} плейлистов")
        for pl in collected[:5]:
            print(f"     • {pl.get('title', 'Без названия')} (id={pl.get('id')}, треков: {pl.get('track_count', 0)})")
        return collected

    def search_sample_tracks(self, query: str = "electronic", limit: int = 5) -> List[Dict[str, Any]]:
        payload = self._request_json(
            "/search/tracks",
            params={"q": query, "limit": limit},
            use_auth=bool(self.oauth_token),
        )
        tracks = [t for t in (payload.get("collection") or []) if isinstance(t, dict)]
        print(f"[OK] Поиск треков (/search/tracks?q={query}): найдено {len(tracks)} треков")
        return tracks

    @staticmethod
    def _is_encrypted_transcoding(t: Dict[str, Any]) -> bool:
        proto = ((t.get("format") or {}).get("protocol") or "").lower()
        url = (t.get("url") or "").lower()
        return "encrypted" in proto or "encrypted" in url

    @classmethod
    def select_transcodings(cls, track: Dict[str, Any]) -> Dict[str, Optional[Dict[str, Any]]]:
        """
        Анализирует media.transcodings (исключая DRM encrypted-hls при наличии открытых потоков) и выбирает:
        - best: лучший открытый поток (HQ AAC 256kbps Go+ -> progressive MP3 -> HLS AAC 160k -> HLS)
        - progressive: прямой поток progressive .mp3 (если доступен у трека)
        - hls: открытый потоковый плейлист .m3u8 (HLS, включая Go+)
        """
        media = track.get("media") or {}
        raw_all = [t for t in (media.get("transcodings") or []) if isinstance(t, dict)]
        clear_full = [t for t in raw_all if not t.get("snipped") and not cls._is_encrypted_transcoding(t)]
        transcodings = clear_full or [t for t in raw_all if not cls._is_encrypted_transcoding(t)]

        progressive = next(
            (
                t for t in transcodings
                if (t.get("format") or {}).get("protocol") == "progressive"
            ),
            None,
        )
        hls_hq = next(
            (
                t for t in transcodings
                if (t.get("format") or {}).get("protocol") == "hls" and t.get("quality") == "hq"
            ),
            None,
        )
        hls_160 = next(
            (
                t for t in transcodings
                if (t.get("format") or {}).get("protocol") == "hls" and "160" in (t.get("preset") or "")
            ),
            None,
        )
        hls_any = hls_hq or hls_160 or next(
            (
                t for t in transcodings
                if (t.get("format") or {}).get("protocol") == "hls"
            ),
            None,
        )

        best = hls_hq or progressive or hls_160 or hls_any or (transcodings[0] if transcodings else None)
        return {
            "best": best,
            "progressive": progressive,
            "hls": hls_any,
        }

    def resolve_stream_url(self, transcoding: Dict[str, Any], track_authorization: Optional[str] = None) -> str:
        transcoding_url = transcoding.get("url")
        if not transcoding_url:
            raise ValueError("У transcoding отсутствует поле url")
        params: Dict[str, Any] = {}
        if track_authorization:
            params["track_authorization"] = track_authorization
        payload = self._request_json(transcoding_url, params=params, use_auth=bool(self.oauth_token))
        direct_url = payload.get("url")
        if not direct_url:
            raise RuntimeError(f"SoundCloud не вернул прямую ссылку на поток: {payload}")
        return direct_url

    def verify_track_streams(self, tracks: List[Dict[str, Any]]) -> None:
        if not tracks:
            print("[WARN] Нет треков для проверки резолва аудиопотока.")
            return

        tested_progressive = False
        tested_hls = False

        for track in tracks:
            title = track.get("title", "Без названия")
            artist = (track.get("user") or {}).get("username", "Неизвестен")
            policy = (track.get("policy") or "ALLOW").upper()
            track_auth = track.get("track_authorization")
            artwork = (track.get("artwork_url") or "").replace("-large", "-t500x500")
            all_t = ((track.get("media") or {}).get("transcodings") or [])
            if not all_t:
                print(f"\n[SKIP] Трек «{artist} — {title}» (id={track.get('id')}, policy={policy}): нет доступных transcodings")
                continue

            choices = self.select_transcodings(track)
            print(f"\n--- Проверка потоков трека: «{artist} — {title}» (id={track.get('id')}, policy={policy}) ---")
            if artwork:
                print(f"    Обложка 500x500: {artwork}")
            print(f"    Доступно вариантов transcodings: {len(all_t)}")
            for t in all_t:
                fmt = t.get("format") or {}
                print(
                    f"      • preset={t.get('preset')} | protocol={fmt.get('protocol')} "
                    f"| mime={fmt.get('mime_type')} | quality={t.get('quality')} | snipped={t.get('snipped', False)}"
                )

            if not choices["progressive"] and not choices["hls"]:
                print("    [SKIP DRM] У трека только защищённые encrypted-hls (DRM) потоки, пропускаем.")
                continue

            if choices["progressive"] and not tested_progressive:
                try:
                    direct_mp3 = self.resolve_stream_url(choices["progressive"], track_authorization=track_auth)
                    parsed = urllib.parse.urlparse(direct_mp3)
                    print(f"[OK] Progressive (.mp3) резолв успешен: {parsed.scheme}://{parsed.netloc}{parsed.path[:64]}...")
                    tested_progressive = True
                except urllib.error.HTTPError as exc:
                    if exc.code == 404:
                        print(f"[SKIP 404] Progressive поток трека id={track.get('id')} вернул HTTP 404 Not Found (недоступен).")
                    else:
                        print(f"[WARN] Ошибка HTTP {exc.code} при резолве progressive потока: {exc.reason}")

            if choices["hls"] and not tested_hls:
                try:
                    direct_hls = self.resolve_stream_url(choices["hls"], track_authorization=track_auth)
                    parsed = urllib.parse.urlparse(direct_hls)
                    quality = choices["hls"].get("quality", "sq")
                    preset = choices["hls"].get("preset", "hls")
                    print(
                        f"[OK] HLS (.m3u8, preset={preset}, quality={quality}) резолв успешен: "
                        f"{parsed.scheme}://{parsed.netloc}{parsed.path[:64]}..."
                    )
                    tested_hls = True
                except urllib.error.HTTPError as exc:
                    if exc.code == 404:
                        print(f"[SKIP 404] HLS поток трека id={track.get('id')} вернул HTTP 404 Not Found (недоступен).")
                    else:
                        print(f"[WARN] Ошибка HTTP {exc.code} при резолве HLS потока: {exc.reason}")

            if tested_progressive and tested_hls:
                break

        if not tested_progressive:
            print("\n[INFO] Среди проверенных треков не встретился progressive .mp3 (SoundCloud отдаёт HLS AAC для большинства треков).")
        if not tested_hls:
            print("\n[WARN] Не удалось резолвить ни один открытый HLS .m3u8 поток.")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Проверка SoundCloud API v2: client_id, /me, /me/likes, /me/playlists и аудиопотоков."
    )
    parser.add_argument(
        "--token",
        default=os.environ.get("SC_OAUTH_TOKEN"),
        help="OAuth-токен SoundCloud (или переменная окружения SC_OAUTH_TOKEN)",
    )
    parser.add_argument(
        "--proxy",
        default=os.environ.get("SC_PROXY"),
        help="Опциональный HTTP/HTTPS прокси, например http://127.0.0.1:1080",
    )
    parser.add_argument(
        "--query",
        default="ncs",
        help="Поисковый запрос для проверки резолва треков (по умолчанию: ncs)",
    )
    args = parser.parse_args()

    print("=== Тестирование SoundCloud API v2 ===")
    tester = SoundCloudTester(oauth_token=args.token, proxy_url=args.proxy)

    try:
        tester.extract_client_id()
    except urllib.error.URLError as exc:
        print(f"[ОШИБКА СЕТИ] Не удалось подключиться к soundcloud.com: {exc}")
        print("Совет: если SoundCloud заблокирован в вашей сети, укажите --proxy http://host:port")
        return 2
    except Exception as exc:
        print(f"[ОШИБКА] {exc}")
        return 1

    candidate_tracks: List[Dict[str, Any]] = []

    if tester.oauth_token:
        try:
            me = tester.fetch_me()
            user_id = me.get("id")
            if not user_id:
                raise RuntimeError("Профиль /me не содержит id пользователя")
            likes, liked_playlists = tester.fetch_likes(user_id=int(user_id))
            tester.fetch_playlists(user_id=int(user_id), extra_liked_playlists=liked_playlists)
            candidate_tracks.extend(likes)
        except urllib.error.HTTPError as exc:
            if exc.code in (401, 403):
                print(f"[ОШИБКА АВТОРИЗАЦИИ] HTTP {exc.code} при запросе с oauth_token ({exc.url}): {exc.reason}")
            elif exc.code == 404:
                print(f"[ОШИБКА 404] Эндпоинт не найден ({exc.url}): {exc.reason}")
            else:
                print(f"[ОШИБКА HTTP {exc.code}] ({exc.url}): {exc.reason}")
            return 3
        except Exception as exc:
            print(f"[ОШИБКА ПРОФИЛЯ] {exc}")
            return 3
    else:
        print("[INFO] oauth_token не передан (--token / SC_OAUTH_TOKEN). Эндпоинты профиля пропущены.")

    try:
        searched = tester.search_sample_tracks(query=args.query, limit=8)
        candidate_tracks.extend(searched)
        tester.verify_track_streams(candidate_tracks)
    except Exception as exc:
        print(f"[ОШИБКА ПОТОКОВ] {exc}")
        return 4

    print("\n=== Проверка успешно завершена ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
