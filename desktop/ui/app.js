const { invoke } = window.__TAURI__.core;

let playSeq = 0;

const EQ_FREQS = [60, 150, 400, 1000, 4000, 12000];
const EQ_LABELS = ["60 Гц", "150 Гц", "400 Гц", "1 кГц", "4 кГц", "12 кГц"];
const EQ_PRESETS = {
  flat: [0, 0, 0, 0, 0, 0],
  bass: [7, 5, 1, 0, 1, 1],
  phonk: [8, 5, -1, 1, 3, 5],
  vocal: [-1, 0, 2, 4, 3, 1],
  club: [5, 3, 0, 2, 4, 3],
  treble: [0, 0, 1, 2, 5, 7],
};

const state = {
  config: null,
  proxyPort: 0,
  me: null,
  likes: [],
  likedIds: new Set(),
  playlists: [],
  savedAlbums: [],
  followings: [],
  stream: [],
  related: [],
  artistCache: new Map(),

  // Navigation stack
  history: [],
  historyIndex: -1,
  currentView: { type: "home" },
  streamFilter: "all",

  // Playback
  queue: [],
  currentIndex: -1,
  currentTrack: null,
  isPlaying: false,
  shuffle: false,
  repeat: "off", // off | all | one
  qualityBadge: "",
  lyrics: null, // { synced: [{time, text}], plain: string, source?: string }
  lyricsManualOpen: false,
  lyricsManualQuery: "",
  lyricsSearching: false,
  activeLyricIdx: -1,
  rightPanel: null, // null | 'lyrics' | 'queue'
  playbackMode: "audio", // "audio" | "youtube"
  taskbarMiniOpen: false,
};

// Official YouTube IFrame Player controller (fallback for DRM/blocked tracks)
let ytPlayer = null;
let ytApiLoading = false;
let ytReadyResolvers = [];
let ytTicker = null;

function ensureYouTubePlayer() {
  if (ytPlayer && typeof ytPlayer.loadVideoById === "function") {
    return Promise.resolve(ytPlayer);
  }
  return new Promise((resolve) => {
    ytReadyResolvers.push(resolve);
    if (!ytApiLoading) {
      ytApiLoading = true;
      window.onYouTubeIframeAPIReady = () => {
        ytPlayer = new window.YT.Player("yt-player-frame", {
          width: "220",
          height: "220",
          playerVars: {
            playsinline: 1,
            controls: 0,
            disablekb: 1,
            fs: 0,
            rel: 0,
            origin: window.location.origin,
          },
          events: {
            onReady: () => {
              ytReadyResolvers.forEach((fn) => fn(ytPlayer));
              ytReadyResolvers = [];
            },
            onStateChange: (ev) => {
              if (state.playbackMode !== "youtube") return;
              if (ev.data === window.YT.PlayerState.PLAYING) {
                state.isPlaying = true;
                updatePlayIcon();
                broadcastMiniState();
              } else if (ev.data === window.YT.PlayerState.PAUSED) {
                state.isPlaying = false;
                updatePlayIcon();
                broadcastMiniState();
              } else if (ev.data === window.YT.PlayerState.ENDED) {
                playNext();
              }
            },
          },
        });
      };
      const tag = document.createElement("script");
      tag.src = "https://www.youtube.com/iframe_api";
      document.head.appendChild(tag);
    }
  });
}

function stopYouTubeIfActive() {
  if (ytTicker) {
    clearInterval(ytTicker);
    ytTicker = null;
  }
  if (ytPlayer && typeof ytPlayer.stopVideo === "function") {
    try { ytPlayer.stopVideo(); } catch {}
  }
}

function setScrubberVisual(frac, curSec, durSec) {
  const clamped = Math.max(0, Math.min(1, frac || 0));
  const scale = `scaleX(${clamped})`;
  document.getElementById("scrubber-fill").style.transform = scale;
  const npFill = document.getElementById("np-scrubber-fill");
  if (npFill) npFill.style.transform = scale;

  const elStr = formatSec(curSec);
  const remStr = formatSec(Math.max(0, durSec - curSec), true);
  document.getElementById("time-elapsed").textContent = elStr;
  document.getElementById("time-remaining").textContent = remStr;
  const npEl = document.getElementById("np-time-elapsed");
  const npRem = document.getElementById("np-time-remaining");
  if (npEl) npEl.textContent = elStr;
  if (npRem) npRem.textContent = remStr;
}

function startYouTubeTicker() {
    if (ytTicker) clearInterval(ytTicker);
  ytTicker = setInterval(() => {
    if (state.playbackMode !== "youtube" || isScrubbing || !ytPlayer) return;
    const cur = typeof ytPlayer.getCurrentTime === "function" ? ytPlayer.getCurrentTime() : 0;
    const dur = (typeof ytPlayer.getDuration === "function" ? ytPlayer.getDuration() : 0) || trackDurSec(state.currentTrack);
    const frac = dur > 0 ? Math.min(1, cur / dur) : 0;
    setScrubberVisual(frac, cur, dur);
    syncActiveLyric(cur);
    if (state.isPlaying && state.currentTrack) {
      recordListeningProgress(state.currentTrack, cur);
    }
    broadcastMiniState(frac);
    maybeTickConnectBroadcast();
  }, 250);
}

function broadcastMiniState(overrideProgress = null) {
  const tr = state.currentTrack;
  let progress = overrideProgress;
  if (progress === null) {
    if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.getCurrentTime === "function") {
      const dur = ytPlayer.getDuration() || trackDurSec(tr);
      progress = dur > 0 ? ytPlayer.getCurrentTime() / dur : 0;
    } else {
      const dur = Number.isFinite(audio.duration) && audio.duration > 0 ? audio.duration : trackDurSec(tr);
      progress = dur > 0 ? (audio.currentTime || 0) / dur : 0;
    }
  }
  invoke("push_mini_state", {
    miniState: {
      title: tr?.title || "Не исполняется",
      artist: tr?.user?.username || "Cloud X",
      cover: tr ? artworkUrl(tr.artwork_url, tr.user) : "",
      is_playing: !!state.isPlaying,
      liked: tr ? state.likedIds.has(tr.id) : false,
      progress: Math.max(0, Math.min(1, progress || 0)),
      volume: Math.max(0, Math.min(1, state.config?.volume ?? audio.volume ?? 0.85)),
      accent: state.config?.accent_color || "#FA243C",
    },
  }).catch(() => {});
}

// Audio Engine (Web Audio API: 6-band EQ + Preamp +12dB, zero compression/normalization)
const audio = new Audio();
audio.crossOrigin = "anonymous";
let hls = null;
let audioCtx = null;
let eqFilters = [];
let preampNode = null;
let audioGraphReady = false;

function ensureAudioGraph() {
  if (audioGraphReady) {
    if (audioCtx && audioCtx.state === "suspended") audioCtx.resume();
    return;
  }
  const Ctx = window.AudioContext || window.webkitAudioContext;
  audioCtx = new Ctx();
  const src = audioCtx.createMediaElementSource(audio);

  preampNode = audioCtx.createGain();
  let node = src;
  node.connect(preampNode);
  node = preampNode;

  eqFilters = EQ_FREQS.map((freq, idx) => {
    const f = audioCtx.createBiquadFilter();
    f.type = idx === 0 ? "lowshelf" : idx === EQ_FREQS.length - 1 ? "highshelf" : "peaking";
    f.frequency.value = freq;
    f.Q.value = 1.1;
    f.gain.value = 0;
    node.connect(f);
    node = f;
    return f;
  });

  node.connect(audioCtx.destination);
  audioGraphReady = true;
  applyAudioSettings();
}

function applyAudioSettings() {
  if (!state.config) return;
  audio.volume = Math.max(0, Math.min(1, state.config.volume ?? 0.85));
  audio.playbackRate = state.config.speed || 1.0;
  audio.preservesPitch = !state.config.pitch_shift;
  if (audio.webkitPreservesPitch !== undefined) {
    audio.webkitPreservesPitch = !state.config.pitch_shift;
  }

  if (audioGraphReady && preampNode) {
    const db = state.config.eq_enabled ? (state.config.preamp_db || 0) : 0;
    preampNode.gain.value = Math.pow(10, db / 20);
    eqFilters.forEach((f, i) => {
      f.gain.value = state.config.eq_enabled ? (state.config.eq_gains?.[i] || 0) : 0;
    });
  }

  const speedBtn = document.getElementById("btn-speed");
  const spd = Number(state.config.speed || 1).toFixed(2).replace(/\.?0+$/, "");
  speedBtn.textContent = (spd.includes(".") ? spd : `${spd}.0`) + "x";
  speedBtn.classList.toggle("active", Math.abs((state.config.speed || 1) - 1) > 0.01);
  document.getElementById("btn-eq").classList.toggle("active", !!state.config.eq_enabled);

  if (state.playbackMode === "youtube" && ytPlayer) {
    try {
      ytPlayer.setVolume(Math.round((state.config.volume ?? 0.85) * 100));
      if (typeof ytPlayer.setPlaybackRate === "function") {
        ytPlayer.setPlaybackRate(state.config.speed || 1.0);
      }
    } catch {}
  }
}

// Helpers
function esc(str) {
  return String(str ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function artworkUrl(raw, fallbackUser) {
  let src = raw || fallbackUser?.avatar_url || "";
  if (!src) return "";
  src = src
    .replace("-large", "-t500x500")
    .replace("-t300x300", "-t500x500")
    .replace("-badge", "-t500x500");
  if (state.config?.proxy_enabled && state.proxyPort) {
    return `http://127.0.0.1:${state.proxyPort}/proxy?url=${encodeURIComponent(src)}`;
  }
  return src;
}

function imgTag(url, cls = "") {
  if (!url) return `<div class="${cls} img-fallback">♪</div>`;
  return `<img class="${cls}" src="${esc(url)}" alt="" loading="lazy" decoding="async" onerror="this.style.opacity='0'" />`;
}

function formatSec(sec, minus = false) {
  if (!Number.isFinite(sec) || sec < 0) return minus ? "-0:00" : "0:00";
  const s = Math.floor(sec);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  const p = minus ? "-" : "";
  if (h > 0) return `${p}${h}:${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
  return `${p}${m}:${String(r).padStart(2, "0")}`;
}

function trackDurSec(tr) {
  const ms = Math.max(tr?.full_duration || 0, tr?.duration || 0);
  return ms / 1000;
}

function parseDate(obj) {
  const raw = obj?.release_date || obj?.display_date || obj?.created_at;
  if (!raw) return null;
  const d = new Date(raw);
  return Number.isNaN(d.getTime()) ? null : d;
}

function formatRuDate(d, short = false) {
  if (!d) return "";
  return d.toLocaleDateString("ru-RU", short
    ? { day: "numeric", month: "short", year: "numeric" }
    : { day: "numeric", month: "long", year: "numeric" });
}

function ruTracks(n) {
  const m100 = Math.abs(n) % 100;
  const m10 = m100 % 10;
  if (m100 >= 11 && m100 <= 19) return `${n} треков`;
  if (m10 === 1) return `${n} трек`;
  if (m10 >= 2 && m10 <= 4) return `${n} трека`;
  return `${n} треков`;
}

let toastTimer = null;
function showToast(msg) {
  const el = document.getElementById("toast");
  el.textContent = msg;
  el.classList.remove("hidden");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.add("hidden"), 2200);
}

function applyTheme() {
  if (!state.config) return;
  document.documentElement.setAttribute("data-theme", state.config.theme || "dark");
  document.documentElement.style.setProperty("--accent", state.config.accent_color || "#FA243C");
}

// Navigation
function navigate(view, push = true) {
  if (push) {
    state.history = state.history.slice(0, state.historyIndex + 1);
    state.history.push(view);
    state.historyIndex = state.history.length - 1;
  }
  state.currentView = view;
  updateNavButtons();
  updateSidebarActive();
  renderCurrentView();
}

function updateNavButtons() {
  document.getElementById("btn-back").disabled = state.historyIndex <= 0;
  document.getElementById("btn-forward").disabled = state.historyIndex >= state.history.length - 1;
}

function isAlbumObject(pl) {
  if (!pl) return false;
  if (pl.is_album === true) return true;
  const st = String(pl.set_type || "").toLowerCase();
  return st === "album" || st === "ep" || st === "single";
}

function updateSidebarActive() {
  document.querySelectorAll(".side-item").forEach((el) => {
    const r = el.dataset.route;
    const pid = el.dataset.playlistId;
    const aid = el.dataset.albumId;
    let active = false;
    if (r && state.currentView.type === r) active = true;
    if (pid && state.currentView.type === "playlist" && String(state.currentView.playlist?.id) === pid) active = true;
    if (aid && state.currentView.type === "release" && String(state.currentView.album?.id) === aid) active = true;
    el.classList.toggle("active", active);
  });
}

// Bootstrap Data
async function bootstrapData() {
  renderSidebarPlaylists();
  if (!state.config?.oauth_token?.trim()) {
    renderCurrentView();
    return;
  }
  try {
    const me = await invoke("sc_get_me");
    state.me = me;
    updateAccountPill();
    switchListeningStatsAccount(me?.id || null);
    startCloudXChat(me?.id || null);
    if (me?.id) {
      invoke("connect_set_user_id", { userId: Number(me.id) })
        .then((info) => {
          if (info) {
            const prevRoom = connectRuntime.info?.acct_room;
            connectRuntime.info = info;
            updateConnectModalUI();
            if (prevRoom !== info.acct_room || !connectRuntime.cloudConnected) {
              connectCloudRelay();
            }
            broadcastConnectState(true);
            publishLocalStatsToCloud();
          }
        })
        .catch(() => {});
    }

    const [likes, playlists, followings, stream] = await Promise.allSettled([
      invoke("sc_get_likes"),
      invoke("sc_get_playlists"),
      invoke("sc_get_followings"),
      invoke("sc_get_stream"),
    ]);

    if (likes.status === "fulfilled") {
      state.likes = likes.value || [];
      state.likedIds = new Set(state.likes.map((t) => t.id));
    }
    if (playlists.status === "fulfilled") {
      splitPlaylistsAndSavedAlbums(playlists.value || []);
    } else {
      splitPlaylistsAndSavedAlbums([]);
    }
    if (followings.status === "fulfilled") state.followings = followings.value || [];
    if (stream.status === "fulfilled") state.stream = stream.value || [];

    if (state.likes.length > 0) {
      invoke("sc_get_related", { trackId: state.likes[0].id })
        .then((rel) => {
          state.related = rel || [];
          if (state.currentView.type === "home") renderCurrentView();
        })
        .catch(() => {});
    }

    renderSidebarPlaylists();
    renderCurrentView();
  } catch (err) {
    showToast(String(err));
    renderCurrentView();
  }
}

function updateAccountPill() {
  const nameEl = document.getElementById("sidebar-username");
  const subEl = document.getElementById("sidebar-sub");
  const avEl = document.getElementById("sidebar-avatar");
  if (!state.me) {
    nameEl.textContent = "Войти в аккаунт";
    subEl.textContent = "Настройки и прокси";
    avEl.textContent = "SC";
    return;
  }
  nameEl.textContent = state.me.username || "Профиль";
  const isGo = (state.me.consumer_subscriptions || []).some((s) =>
    String(s?.product?.id || "").toLowerCase().includes("go")
  );
  subEl.textContent = isGo ? "SoundCloud Go+" : "SoundCloud Free";
  const av = artworkUrl(state.me.avatar_url);
  if (av) {
    avEl.innerHTML = `<img src="${esc(av)}" alt="" />`;
  } else {
    avEl.textContent = (state.me.username || "SC").slice(0, 2).toUpperCase();
  }
}

function splitPlaylistsAndSavedAlbums(apiCollections) {
  const removed = new Set(state.config?.removed_album_ids || []);
  const localAlbums = (state.config?.saved_albums || []).filter((a) => a && !removed.has(a.id));
  const seenAlb = new Set(localAlbums.map((a) => a.id));
  const albums = [...localAlbums];
  const pls = [];
  const seenPl = new Set();

  for (const item of apiCollections) {
    if (!item || !item.id) continue;
    const isOwn = state.me?.id && item.user?.id === state.me.id;
    if (!isOwn && isAlbumObject(item)) {
      if (!removed.has(item.id) && !seenAlb.has(item.id)) {
        seenAlb.add(item.id);
        albums.push(item);
      }
    } else if (isAlbumObject(item)) {
      if (!removed.has(item.id) && !seenAlb.has(item.id)) {
        seenAlb.add(item.id);
        albums.push(item);
      }
    } else if (!seenPl.has(item.id)) {
      seenPl.add(item.id);
      pls.push(item);
    }
  }

  state.savedAlbums = albums;
  state.playlists = pls;
}

function isReleaseSavedOnPC(album, single) {
  if (album) {
    return state.savedAlbums.some((a) => a.id === album.id);
  }
  if (single) {
    return state.savedAlbums.some((a) => a.id === -single.id);
  }
  return false;
}

async function saveReleaseToPCLibrary(album, single, tracks = []) {
  let entry;
  if (album) {
    entry = { ...album, is_album: true, tracks: album.tracks?.length ? album.tracks : tracks };
  } else if (single) {
    entry = {
      id: -single.id,
      title: single.title || "Сингл",
      artwork_url: single.artwork_url,
      track_count: Math.max(1, tracks.length),
      duration: single.full_duration || single.duration || 0,
      is_album: true,
      set_type: "single",
      genre: single.genre || null,
      release_date: single.release_date || single.created_at || null,
      user: single.user || null,
      tracks: tracks.length ? tracks : [single],
    };
  } else {
    return;
  }

  state.savedAlbums = [entry, ...state.savedAlbums.filter((a) => a.id !== entry.id)];
  state.config.removed_album_ids = (state.config.removed_album_ids || []).filter((id) => id !== entry.id);
  state.config.saved_albums = [entry, ...(state.config.saved_albums || []).filter((a) => a.id !== entry.id)];
  await invoke("save_config", { cfg: state.config }).catch(() => {});
  if (entry.id > 0 && state.config?.oauth_token) {
    await invoke("sc_toggle_playlist_like", { playlistId: entry.id, like: true }).catch(() => {});
  }
  renderSidebarPlaylists();
}

async function removeReleaseFromPCLibrary(album, single) {
  const targetId = album ? album.id : single ? -single.id : null;
  if (targetId === null) return;

  state.savedAlbums = state.savedAlbums.filter((a) => a.id !== targetId);
  state.config.saved_albums = (state.config.saved_albums || []).filter((a) => a.id !== targetId);
  const rem = new Set(state.config.removed_album_ids || []);
  rem.add(targetId);
  state.config.removed_album_ids = [...rem];
  await invoke("save_config", { cfg: state.config }).catch(() => {});
  if (targetId > 0 && state.config?.oauth_token) {
    await invoke("sc_toggle_playlist_like", { playlistId: targetId, like: false }).catch(() => {});
  }
  renderSidebarPlaylists();
}

function renderSidebarPlaylists() {
  // 1. Избранные альбомы в боковом списке
  const albWrap = document.getElementById("sidebar-albums-wrap");
  const albBox = document.getElementById("sidebar-albums");
  if (albWrap && albBox) {
    albWrap.classList.toggle("hidden", state.savedAlbums.length === 0);
    albBox.innerHTML = state.savedAlbums
      .map((al) => {
        const img = artworkUrl(al.artwork_url || al.tracks?.[0]?.artwork_url, al.user);
        return `<button class="side-item" data-album-id="${al.id}" title="${esc(al.title)} — ${esc(al.user?.username || "")}">
          ${imgTag(img, "side-pl-cover")}
          <span>${esc(al.title || "Альбом")}</span>
        </button>`;
      })
      .join("");
    albBox.querySelectorAll(".side-item").forEach((btn) => {
      btn.addEventListener("click", () => {
        const al = state.savedAlbums.find((a) => String(a.id) === btn.dataset.albumId);
        if (al) navigate({ type: "release", album: al });
      });
    });
  }

  // 2. Плейлисты в боковом списке
  const container = document.getElementById("sidebar-playlists");
  container.innerHTML = state.playlists
    .map((pl) => {
      const img = artworkUrl(pl.artwork_url || pl.tracks?.[0]?.artwork_url, pl.user);
      return `<button class="side-item" data-playlist-id="${pl.id}">
        ${imgTag(img, "side-pl-cover")}
        <span>${esc(pl.title || "Плейлист")}</span>
      </button>`;
    })
    .join("");

  container.querySelectorAll(".side-item").forEach((btn) => {
    btn.addEventListener("click", () => {
      const pl = state.playlists.find((p) => String(p.id) === btn.dataset.playlistId);
      if (pl) {
        if (isAlbumObject(pl)) navigate({ type: "release", album: pl });
        else navigate({ type: "playlist", playlist: pl });
      }
    });
  });
  updateSidebarActive();
}

// Playback Engine
function stopCurrentAudioImmediately() {
  stopYouTubeIfActive();
  try {
    audio.pause();
  } catch {}
  if (hls) {
    try {
      hls.detachMedia();
      hls.destroy();
    } catch {}
    hls = null;
  }
  try {
    audio.removeAttribute("src");
    audio.load();
  } catch {}
  state.isPlaying = false;
  updatePlayIcon();
}

let preResolvedNext = null; // { trackId, resolved }
let preResolvingId = null;
let restoredPendingPosition = null;
let lastSessionSaveAt = 0;
let lastDiscordPushKey = "";

function syncDiscordPresence(force = false) {
  const enabled = state.config?.discord_rpc_enabled !== false;
  const tr = state.currentTrack;
  const playing = !!state.isPlaying && !!tr;
  const dur = tr ? (state.playbackMode === "youtube" && ytPlayer?.getDuration ? ytPlayer.getDuration() : (Number.isFinite(audio.duration) && audio.duration > 0 ? audio.duration : trackDurSec(tr))) : 0;
  const elapsed = tr ? (state.playbackMode === "youtube" && ytPlayer?.getCurrentTime ? ytPlayer.getCurrentTime() : (audio.currentTime || 0)) : 0;
  const key = `${enabled}|${playing}|${tr?.id || 0}|${Math.floor(elapsed / 8)}`;
  if (!force && key === lastDiscordPushKey) return;
  lastDiscordPushKey = key;
  invoke("update_discord_rpc", {
    payload: {
      enabled,
      playing,
      title: tr?.title || "",
      artist: tr?.user?.username || "",
      artwork_url: tr ? artworkUrl(tr.artwork_url, tr.user) : "",
      elapsed_sec: elapsed,
      duration_sec: dur,
    },
  }).catch(() => {});
}

function saveSessionSnapshot(force = false) {
  const now = Date.now();
  if (!force && now - lastSessionSaveAt < 10000) return;
  lastSessionSaveAt = now;
  const tr = state.currentTrack;
  if (!tr) return;
  const pos = state.playbackMode === "youtube" && ytPlayer?.getCurrentTime
    ? ytPlayer.getCurrentTime()
    : (restoredPendingPosition !== null ? restoredPendingPosition : (audio.currentTime || 0));
  const startSlice = Math.max(0, state.currentIndex - 5);
  const slicedQueue = state.queue.slice(startSlice, startSlice + 55);
  const relIdx = Math.max(0, slicedQueue.findIndex((x) => x.id === tr.id));
  invoke("save_playback_session", {
    session: {
      track: tr,
      queue: slicedQueue,
      currentIndex: relIdx,
      positionSec: Math.max(0, Number(pos) || 0),
    },
  }).catch(() => {});
}

function maybePreResolveNextTrack(cur, dur) {
  if (!dur || dur < 20 || dur - cur > 14 || state.repeat === "one") return;
  if (!state.queue.length || state.shuffle) return;
  let nextIdx = state.currentIndex + 1;
  if (nextIdx >= state.queue.length) {
    if (state.repeat === "all") nextIdx = 0;
    else return;
  }
  const nextTrack = state.queue[nextIdx];
  if (!nextTrack || preResolvedNext?.trackId === nextTrack.id || preResolvingId === nextTrack.id) return;
  preResolvingId = nextTrack.id;
  invoke("sc_resolve_stream", { track: nextTrack })
    .then((res) => {
      if (res && res.url) preResolvedNext = { trackId: nextTrack.id, resolved: res };
    })
    .catch(() => {})
    .finally(() => {
      if (preResolvingId === nextTrack.id) preResolvingId = null;
    });
}

async function playTrack(track, queue = null, opts = {}) {
  if (!track) return;
  restoredPendingPosition = null;
  const seq = ++playSeq;

  // Мгновенно глушим предыдущий трек, чтобы он НИКОГДА не продолжал играть под новой обложкой!
  stopCurrentAudioImmediately();

  if (queue && queue.length) {
    state.queue = [...queue];
    state.currentIndex = state.queue.findIndex((t) => t.id === track.id);
    if (state.currentIndex < 0) {
      state.queue.unshift(track);
      state.currentIndex = 0;
    }
  } else if (!state.queue.some((t) => t.id === track.id)) {
    state.queue = [track];
    state.currentIndex = 0;
  } else {
    state.currentIndex = state.queue.findIndex((t) => t.id === track.id);
  }

  const startPos = Number(opts.startPosition) > 0.4 ? Number(opts.startPosition) : 0;
  const durGuess = trackDurSec(track);
  state.currentTrack = track;
  state.lyrics = null;
  state.lyricsManualOpen = false;
  state.lyricsManualQuery = "";
  state.lyricsSearching = false;
  state.activeLyricIdx = -1;
  setScrubberVisual(durGuess > 0 ? startPos / durGuess : 0, startPos, durGuess);
  updatePlayerUI();
  highlightPlayingRow();
  renderNowPlayingLyrics();
  if (state.rightPanel === "lyrics" || state.rightPanel === "queue") renderRightPanel();
  broadcastMiniState(durGuess > 0 ? startPos / durGuess : 0);
  broadcastConnectState(true);

  loadLyricsForTrack(track, seq);

  let resolved = null;
  try {
    ensureAudioGraph();
    if (preResolvedNext && preResolvedNext.trackId === track.id && preResolvedNext.resolved?.url) {
      resolved = preResolvedNext.resolved;
      preResolvedNext = null;
    } else {
      resolved = await invoke("sc_resolve_stream", { track });
    }
  } catch (_err) {
    resolved = null;
  }
  saveSessionSnapshot(true);

  if (seq !== playSeq) return;

  if (resolved && resolved.url) {
    await playResolvedSoundCloud(resolved, track, seq, opts);
    return;
  }

  // Авто-фоллбэк через YouTube Official, если трек на SoundCloud забанен / DRM / SNIP
  try {
    const sources = await invoke("sc_find_audio_sources", { track });
    if (seq !== playSeq) return;
    const ytCand = (sources || []).find((s) => s.kind === "youtube" && s.video_id);
    if (ytCand) {
      showToast("Воспроизведение через YT Official");
      await playYouTubeCandidate(ytCand, track, seq, opts);
      return;
    }
    const scCand = (sources || []).find((s) => s.kind === "soundcloud" && s.track_json);
    if (scCand) {
      const res2 = await invoke("sc_resolve_stream", { track: scCand.track_json });
      if (seq !== playSeq) return;
      await playResolvedSoundCloud(res2, track, seq, opts);
      return;
    }
    showToast("Трек недоступен (DRM / нет альтернатив)");
  } catch (e2) {
    if (seq === playSeq) showToast(String(e2));
  }
}

async function playResolvedSoundCloud(res, track, seq = playSeq, opts = {}) {
  if (seq !== playSeq) return;
  stopYouTubeIfActive();
  state.playbackMode = "audio";
  state.qualityBadge = res.quality_badge || "";
  const badgeEl = document.getElementById("quality-badge");
  badgeEl.textContent = state.qualityBadge;
  badgeEl.classList.toggle("hidden", !state.qualityBadge);

  const startPos = Number(opts.startPosition) > 0.4 ? Number(opts.startPosition) : 0;
  const shouldPlay = opts.autoPlay !== false;

  if (hls) {
    try {
      hls.detachMedia();
      hls.destroy();
    } catch {}
    hls = null;
  }

  if (res.is_hls && window.Hls && window.Hls.isSupported()) {
    const localHls = new window.Hls({
      enableWorker: true,
      startPosition: startPos > 0 ? startPos : -1,
    });
    hls = localHls;
    localHls.loadSource(res.url);
    localHls.attachMedia(audio);
    localHls.on(window.Hls.Events.MANIFEST_PARSED, () => {
      if (seq !== playSeq) return;
      applyAudioSettings();
      if (startPos > 0) {
        try { audio.currentTime = startPos; } catch {}
      }
      if (shouldPlay) audio.play().catch(() => {});
      broadcastConnectState(true);
    });
  } else {
    audio.src = res.url;
    applyAudioSettings();
    if (startPos > 0) {
      const onMeta = () => {
        audio.removeEventListener("loadedmetadata", onMeta);
        if (seq === playSeq) {
          try { audio.currentTime = startPos; } catch {}
        }
      };
      audio.addEventListener("loadedmetadata", onMeta);
    }
    if (shouldPlay) audio.play().catch(() => {});
    broadcastConnectState(true);
  }

  updateMediaSession(track);

  // Watchdog буферизации (10с): если поток завис и не стартовал — плавный fallback на YT Official (как на iOS 2.0.6)
  if (shouldPlay) {
    setTimeout(async () => {
      if (seq !== playSeq || state.playbackMode !== "audio" || state.currentTrack?.id !== track.id) return;
      if (audio.readyState >= 2 || audio.currentTime > 0.25 || audio.paused) return;
      try {
        showToast("Поток завис — переключаю на резерв…");
        const sources = await invoke("sc_find_audio_sources", { track });
        if (seq !== playSeq || state.currentTrack?.id !== track.id) return;
        const ytCand = (sources || []).find((s) => s.kind === "youtube" && s.video_id);
        if (ytCand) {
          await playYouTubeCandidate(ytCand, track, seq, opts);
        }
      } catch {}
    }, 10000);
  }
}

async function playYouTubeCandidate(cand, track, seq = playSeq, opts = {}) {
  if (seq !== playSeq) return;
  try { audio.pause(); } catch {}
  if (hls) {
    try { hls.detachMedia(); hls.destroy(); } catch {}
    hls = null;
  }
  state.playbackMode = "youtube";
  state.qualityBadge = "YT Official";
  const badgeEl = document.getElementById("quality-badge");
  badgeEl.textContent = "YT Official";
  badgeEl.classList.remove("hidden");

  const startPos = Number(opts.startPosition) > 0.4 ? Number(opts.startPosition) : 0;
  const shouldPlay = opts.autoPlay !== false;

  const player = await ensureYouTubePlayer();
  if (seq !== playSeq || state.currentTrack?.id !== track.id) return;
  player.setVolume(Math.round((state.config?.volume ?? 0.85) * 100));
  if (startPos > 0) {
    player.loadVideoById({ videoId: cand.video_id, startSeconds: startPos });
  } else {
    player.loadVideoById(cand.video_id);
  }
  if (!shouldPlay) {
    setTimeout(() => {
      if (seq === playSeq && state.playbackMode === "youtube") {
        try { player.pauseVideo(); } catch {}
      }
    }, 350);
  }
  if (typeof player.setPlaybackRate === "function") {
    try { player.setPlaybackRate(state.config?.speed || 1.0); } catch {}
  }
  state.isPlaying = shouldPlay;
  updatePlayIcon();
  startYouTubeTicker();
  updateMediaSession(track);
  broadcastMiniState(0);
  broadcastConnectState(true);
}

async function openAudioSourcePicker(track) {
  if (!track) return;
  const modal = document.getElementById("modal-sources");
  const body = document.getElementById("sources-body");
  body.innerHTML = `<div class="empty-state" style="padding:28px 10px"><p>Ищем лучшие источники для «${esc(track.title)}»…</p></div>`;
  modal.classList.add("open");

  try {
    const sources = await invoke("sc_find_audio_sources", { track });
    if (!sources || !sources.length) {
      body.innerHTML = `<div class="empty-state" style="padding:24px 10px"><p>Альтернативные источники не найдены.</p></div>`;
      return;
    }
    body.innerHTML = sources
      .map((s, idx) => `
        <button class="source-card" data-src-idx="${idx}">
          <span class="source-badge ${s.kind === "youtube" ? "yt" : "sc"}">${esc(s.badge)}</span>
          <div class="source-info">
            <div class="source-title">${esc(s.title)}</div>
            <div class="source-channel">${esc(s.channel)}</div>
          </div>
          <span class="time-mono">${formatSec(s.duration_sec)}</span>
        </button>`)
      .join("");

    body.querySelectorAll(".source-card").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const picked = sources[Number(btn.dataset.srcIdx)];
        modal.classList.remove("open");
        const seq = ++playSeq;
        stopCurrentAudioImmediately();
        state.currentTrack = track;
        updatePlayerUI();
        if (picked.kind === "youtube" && picked.video_id) {
          showToast(`Источник: ${picked.channel}`);
          await playYouTubeCandidate(picked, track, seq);
        } else if (picked.kind === "soundcloud" && picked.track_json) {
          try {
            const res = await invoke("sc_resolve_stream", { track: picked.track_json });
            showToast(`Источник: SoundCloud (${picked.channel})`);
            await playResolvedSoundCloud(res, track, seq);
          } catch (e) {
            showToast(String(e));
          }
        }
      });
    });
  } catch (err) {
    body.innerHTML = `<div class="empty-state"><p>${esc(err)}</p></div>`;
  }
}

function togglePlayPause() {
  if (!state.currentTrack) return;
  if (restoredPendingPosition !== null) {
    const pos = restoredPendingPosition;
    restoredPendingPosition = null;
    playTrack(state.currentTrack, state.queue, { startPosition: pos, autoPlay: true });
    return;
  }
  if (state.playbackMode === "youtube" && ytPlayer) {
    if (state.isPlaying) ytPlayer.pauseVideo();
    else ytPlayer.playVideo();
    return;
  }
  ensureAudioGraph();
  if (audio.paused) audio.play().catch(() => {});
  else audio.pause();
}

function playNext() {
  if (!state.queue.length) return;
  if (state.repeat === "one" && state.currentTrack) {
    audio.currentTime = 0;
    audio.play().catch(() => {});
    return;
  }
  let nextIdx;
  if (state.shuffle && state.queue.length > 1) {
    do {
      nextIdx = Math.floor(Math.random() * state.queue.length);
    } while (nextIdx === state.currentIndex);
  } else {
    nextIdx = state.currentIndex + 1;
    if (nextIdx >= state.queue.length) {
      if (state.repeat === "all") nextIdx = 0;
      else return;
    }
  }
  state.currentIndex = nextIdx;
  playTrack(state.queue[nextIdx], state.queue);
}

function playPrev() {
  if (!state.queue.length) return;
  if (audio.currentTime > 3) {
    audio.currentTime = 0;
    return;
  }
  let prevIdx = state.currentIndex - 1;
  if (prevIdx < 0) prevIdx = state.queue.length - 1;
  state.currentIndex = prevIdx;
  playTrack(state.queue[prevIdx], state.queue);
}

function updatePlayerUI() {
  const tr = state.currentTrack;
  const coverEl = document.getElementById("player-cover");
  const phEl = document.getElementById("player-cover-placeholder");
  const titleEl = document.getElementById("player-title");
  const artistEl = document.getElementById("player-artist");
  const likeBtn = document.getElementById("btn-like");

  if (!tr) {
    coverEl.classList.remove("loaded");
    phEl.classList.remove("hidden");
    titleEl.textContent = "Не исполняется";
    artistEl.textContent = "Cloud X";
    likeBtn.disabled = true;
    return;
  }

  const art = artworkUrl(tr.artwork_url, tr.user);
  if (art) {
    coverEl.src = art;
    coverEl.classList.add("loaded");
    phEl.classList.add("hidden");
  }
  titleEl.textContent = tr.title || "Без названия";
  artistEl.textContent = tr.user?.username || "Артист";
  likeBtn.disabled = false;
  const liked = state.likedIds.has(tr.id);
  likeBtn.classList.toggle("active", liked);
  likeBtn.querySelector("path").setAttribute("fill", liked ? "currentColor" : "none");

  // Sync fullscreen Now Playing
  document.getElementById("np-cover").src = art;
  document.getElementById("np-bg").style.backgroundImage = art ? `url("${art}")` : "none";
  document.getElementById("np-title").textContent = tr.title || "Без названия";
  document.getElementById("np-artist").textContent = tr.user?.username || "Артист";
}

function updatePlayIcon() {
  const playing = state.playbackMode === "youtube" ? state.isPlaying : !audio.paused;
  state.isPlaying = playing;
  document.getElementById("icon-play").classList.toggle("hidden", playing);
  document.getElementById("icon-pause").classList.toggle("hidden", !playing);
  document.getElementById("np-icon-play")?.classList.toggle("hidden", playing);
  document.getElementById("np-icon-pause")?.classList.toggle("hidden", !playing);
  document.getElementById("np-cover-wrap").classList.toggle("paused", !playing);
  broadcastMiniState();
  broadcastConnectState(true);
}

function highlightPlayingRow() {
  document.querySelectorAll(".track-row").forEach((row) => {
    row.classList.toggle("playing", Number(row.dataset.trackId) === state.currentTrack?.id);
  });
}

function updateMediaSession(track) {
  if (!("mediaSession" in navigator)) return;
  const art = artworkUrl(track.artwork_url, track.user);
  navigator.mediaSession.metadata = new MediaMetadata({
    title: track.title || "Без названия",
    artist: track.user?.username || "SoundCloud",
    artwork: art ? [{ src: art, sizes: "500x500", type: "image/jpeg" }] : [],
  });
  navigator.mediaSession.setActionHandler("play", () => audio.play().catch(() => {}));
  navigator.mediaSession.setActionHandler("pause", () => audio.pause());
  navigator.mediaSession.setActionHandler("previoustrack", playPrev);
  navigator.mediaSession.setActionHandler("nexttrack", playNext);
}

// Lyrics (LRCLIB karaoke)
function parseLrc(raw) {
  const lines = [];
  const re = /\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\](.*)/;
  for (const row of raw.split("\n")) {
    const m = row.match(re);
    if (!m) continue;
    const min = parseInt(m[1], 10);
    const sec = parseInt(m[2], 10);
    const ms = m[3] ? parseInt(m[3].padEnd(3, "0"), 10) : 0;
    const text = m[4].trim();
    if (text) lines.push({ time: min * 60 + sec + ms / 1000, text });
  }
  return lines.sort((a, b) => a.time - b.time);
}

async function loadLyricsForTrack(track, seq = playSeq) {
  try {
    const durSec = Math.round(((track.full_duration || track.duration || 0) / 1000) || 0);
    const res = await invoke("sc_fetch_lyrics", {
      trackId: Number(track.id) || null,
      artist: track.user?.username || "",
      title: track.title || "",
      durationSec: durSec > 0 ? durSec : null,
    });
    if (seq !== playSeq || state.currentTrack?.id !== track.id) return;
    if (res && res.syncedLyrics) {
      state.lyrics = { synced: parseLrc(res.syncedLyrics), plain: res.plainLyrics || "", source: res.source || "LRCLIB • Синхронизировано" };
    } else if (res && res.plainLyrics) {
      state.lyrics = { synced: [], plain: res.plainLyrics, source: res.source || "Genius • Текст песни" };
    } else {
      state.lyrics = { synced: [], plain: "", source: "" };
    }
    if (state.rightPanel === "lyrics") renderRightPanel();
    renderNowPlayingLyrics();
  } catch {
    if (seq === playSeq) state.lyrics = { synced: [], plain: "", source: "" };
  }
}

async function runManualLyricsSearch(query) {
  const q = (query || "").trim();
  if (!q || !state.currentTrack) return;
  const trackId = state.currentTrack.id;
  const seq = playSeq;
  state.lyricsManualQuery = q;
  state.lyricsSearching = true;
  if (state.rightPanel === "lyrics") renderRightPanel();
  renderNowPlayingLyrics();
  try {
    const res = await invoke("sc_search_lyrics_manual", {
      trackId: Number(trackId) || null,
      query: q,
    });
    if (seq !== playSeq || state.currentTrack?.id !== trackId) return;
    state.lyricsSearching = false;
    if (res && res.syncedLyrics) {
      state.lyrics = { synced: parseLrc(res.syncedLyrics), plain: res.plainLyrics || "", source: res.source || "LRCLIB • Синхронизировано" };
      state.lyricsManualOpen = false;
    } else if (res && res.plainLyrics) {
      state.lyrics = { synced: [], plain: res.plainLyrics, source: res.source || "Genius • Текст песни" };
      state.lyricsManualOpen = false;
    } else {
      state.lyrics = { synced: [], plain: "", source: "" };
      state.lyricsManualOpen = true;
      showToast("Текст по этому запросу не найден");
    }
  } catch {
    if (seq !== playSeq) return;
    state.lyricsSearching = false;
    showToast("Ошибка поиска текста");
  }
  if (state.rightPanel === "lyrics") renderRightPanel();
  renderNowPlayingLyrics();
}

function defaultManualLyricsQuery() {
  if (state.lyricsManualQuery) return state.lyricsManualQuery;
  const t = state.currentTrack;
  if (!t) return "";
  const title = (t.title || "").trim();
  const artist = (t.user?.username || "").trim();
  if (title.includes(" - ") || title.includes(" — ")) return title;
  return artist ? `${artist} - ${title}` : title;
}

function renderManualSearchBox() {
  const val = esc(defaultManualLyricsQuery());
  return `
    <div class="lyrics-manual-box">
      <input type="text" class="text-input lyrics-manual-input" placeholder="Исполнитель - Название" value="${val}" ${state.lyricsSearching ? "disabled" : ""} />
      <button class="btn-primary lyrics-manual-go" ${state.lyricsSearching ? "disabled" : ""}>${state.lyricsSearching ? "…" : "Найти"}</button>
    </div>
  `;
}

function syncActiveLyric(currentTime) {
  if (!state.lyrics?.synced?.length) return;
  let idx = -1;
  for (let i = 0; i < state.lyrics.synced.length; i++) {
    if (currentTime >= state.lyrics.synced[i].time - 0.15) idx = i;
    else break;
  }
  if (idx === state.activeLyricIdx) return;
  state.activeLyricIdx = idx;

  document.querySelectorAll(".lyric-line[data-idx]").forEach((el) => {
    const isAct = Number(el.dataset.idx) === idx;
    el.classList.toggle("active", isAct);
    if (isAct) el.scrollIntoView({ behavior: "smooth", block: "center" });
  });
}

function renderLyricsMarkup() {
  if (!state.currentTrack) return `<div class="empty-state"><p>Включите трек, чтобы увидеть текст.</p></div>`;
  if (!state.lyrics || state.lyricsSearching) return `<div class="empty-state"><p>Ищем текст песни…</p></div>`;

  const hasLyrics = state.lyrics.synced.length > 0 || !!state.lyrics.plain;
  const toolbar = `
    <div class="lyrics-toolbar">
      <span class="lyrics-source-badge">${esc(state.lyrics.source || "Текст песни")}</span>
      <button class="lyrics-manual-toggle">${state.lyricsManualOpen ? "Скрыть поиск" : "Найти вручную"}</button>
    </div>
    ${state.lyricsManualOpen ? renderManualSearchBox() : ""}
  `;

  if (state.lyrics.synced.length) {
    return (
      toolbar +
      state.lyrics.synced
        .map((l, i) => {
          const delay = Math.min(i * 22, 340);
          return `<div class="lyric-line ${i === state.activeLyricIdx ? "active" : ""}" style="--stagger:${delay}ms" data-idx="${i}" data-time="${l.time}">${esc(l.text)}</div>`;
        })
        .join("")
    );
  }
  if (state.lyrics.plain) {
    return (
      toolbar +
      state.lyrics.plain
        .split("\n")
        .map((line, i) => {
          const delay = Math.min(i * 18, 320);
          return `<div class="lyric-line plain-line" style="--stagger:${delay}ms">${esc(line || " ")}</div>`;
        })
        .join("")
    );
  }
  if (!hasLyrics) {
    return `
      <div class="empty-state lyrics-not-found">
        <p>Текст для этого трека не найден.</p>
        ${state.lyricsManualOpen
          ? renderManualSearchBox()
          : `<button class="btn-secondary lyrics-manual-toggle" style="margin-top:12px">Найти вручную</button>`}
      </div>
    `;
  }
  return "";
}

function bindLyricsInteractions(container) {
  if (!container) return;
  container.querySelectorAll(".lyric-line[data-time]").forEach((row) => {
    row.addEventListener("click", () => {
      const t = Number(row.dataset.time);
      if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
        ytPlayer.seekTo(t, true);
      } else {
        audio.currentTime = t;
      }
    });
  });
  container.querySelectorAll(".lyrics-manual-toggle").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.lyricsManualOpen = !state.lyricsManualOpen;
      if (state.rightPanel === "lyrics") renderRightPanel();
      renderNowPlayingLyrics();
      if (state.lyricsManualOpen) {
        setTimeout(() => {
          const inp = container.querySelector(".lyrics-manual-input");
          if (inp) {
            inp.focus();
            inp.select();
          }
        }, 20);
      }
    });
  });
  const inp = container.querySelector(".lyrics-manual-input");
  const goBtn = container.querySelector(".lyrics-manual-go");
  if (inp) {
    inp.addEventListener("input", () => {
      state.lyricsManualQuery = inp.value;
    });
    inp.addEventListener("keydown", (e) => {
      if (e.key === "Enter") {
        e.preventDefault();
        runManualLyricsSearch(inp.value);
      }
    });
  }
  if (goBtn && inp) {
    goBtn.addEventListener("click", () => runManualLyricsSearch(inp.value));
  }
}

function renderNowPlayingLyrics() {
  const el = document.getElementById("np-lyrics");
  el.innerHTML = renderLyricsMarkup();
  bindLyricsInteractions(el);
}

function renderRightPanel() {
  const panel = document.getElementById("right-panel");
  const body = document.getElementById("right-panel-body");
  if (!state.rightPanel) {
    panel.classList.remove("open");
    document.getElementById("btn-lyrics").classList.remove("active");
    document.getElementById("btn-queue").classList.remove("active");
    return;
  }
  panel.classList.add("open");
  document.getElementById("btn-lyrics").classList.toggle("active", state.rightPanel === "lyrics");
  document.getElementById("btn-queue").classList.toggle("active", state.rightPanel === "queue");
  document.getElementById("rp-tab-lyrics").classList.toggle("active", state.rightPanel === "lyrics");
  document.getElementById("rp-tab-queue").classList.toggle("active", state.rightPanel === "queue");

  if (state.rightPanel === "lyrics") {
    body.innerHTML = renderLyricsMarkup();
    bindLyricsInteractions(body);
  } else {
    const upcoming = state.queue.slice(state.currentIndex + 1);
    if (!upcoming.length) {
      body.innerHTML = `<div class="empty-state"><p>Очередь пуста.</p></div>`;
      return;
    }
    body.innerHTML = `<div class="track-list">${upcoming
      .map((tr, off) => {
        const realIdx = state.currentIndex + 1 + off;
        return `<div class="track-row queue-row" draggable="true" data-qidx="${realIdx}">
          <img class="track-thumb" loading="lazy" decoding="async" src="${esc(artworkUrl(tr.artwork_url, tr.user))}" alt="" />
          <div class="track-row-main">
            <div class="track-row-title">${esc(tr.title)}</div>
            <div class="track-row-artist">${esc(tr.user?.username)}</div>
          </div>
          <button class="queue-rm-btn" data-qrm="${realIdx}" title="Убрать из очереди">✕</button>
        </div>`;
      })
      .join("")}</div>`;

    let dragFromIdx = null;
    body.querySelectorAll(".queue-row[data-qidx]").forEach((row) => {
      row.addEventListener("click", (e) => {
        const rm = e.target.closest("[data-qrm]");
        if (rm) {
          e.stopPropagation();
          const idx = Number(rm.dataset.qrm);
          if (idx > state.currentIndex && idx < state.queue.length) {
            state.queue.splice(idx, 1);
            renderRightPanel();
          }
          return;
        }
        const i = Number(row.dataset.qidx);
        state.currentIndex = i;
        playTrack(state.queue[i], state.queue);
      });
      row.addEventListener("dragstart", (e) => {
        dragFromIdx = Number(row.dataset.qidx);
        row.classList.add("dragging");
        e.dataTransfer.effectAllowed = "move";
      });
      row.addEventListener("dragend", () => {
        row.classList.remove("dragging");
        body.querySelectorAll(".drag-over").forEach((el) => el.classList.remove("drag-over"));
      });
      row.addEventListener("dragover", (e) => {
        e.preventDefault();
        row.classList.add("drag-over");
      });
      row.addEventListener("dragleave", () => row.classList.remove("drag-over"));
      row.addEventListener("drop", (e) => {
        e.preventDefault();
        row.classList.remove("drag-over");
        const toIdx = Number(row.dataset.qidx);
        if (dragFromIdx === null || dragFromIdx === toIdx) return;
        const [moved] = state.queue.splice(dragFromIdx, 1);
        const insertAt = dragFromIdx < toIdx ? toIdx - 1 : toIdx;
        state.queue.splice(insertAt, 0, moved);
        dragFromIdx = null;
        renderRightPanel();
      });
    });
  }
}

// Views Rendering
function renderTrackRows(tracks, numbered = false, opts = {}) {
  const removablePlId = opts.removablePlaylistId || null;
  return `<div class="track-list">${tracks
    .map((tr, i) => {
      const isPlayingThis = state.currentTrack?.id === tr.id;
      const playing = isPlayingThis ? "playing" : "";
      const art = artworkUrl(tr.artwork_url, tr.user);
      const numCell = isPlayingThis
        ? `<div class="track-num"><div class="eq-bars"><span></span><span></span><span></span></div></div>`
        : `<div class="track-num">${i + 1}</div>`;
      return `<div class="track-row ${playing}" data-track-id="${tr.id}" data-idx="${i}">
        ${numbered ? numCell : `<img class="track-thumb" loading="lazy" decoding="async" src="${esc(art)}" alt="" />`}
        <div class="track-row-main">
          <div class="track-row-title">${esc(tr.title || "Без названия")}</div>
          ${numbered ? "" : `<span class="track-row-artist" data-artist-id="${tr.user?.id || ""}">${esc(tr.user?.username || "Артист")}</span>`}
        </div>
        <div class="track-row-actions">
          <button class="track-more-btn" data-add-pl="${i}" title="Добавить в плейлист">
            <svg viewBox="0 0 16 16" width="13.5" height="13.5"><path d="M8 3.2v9.6M3.2 8h9.6" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
          </button>
          ${removablePlId ? `
          <button class="track-more-btn" data-rm-pl="${i}" title="Убрать из плейлиста">
            <svg viewBox="0 0 16 16" width="13" height="13"><path d="M3.5 8h9" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
          </button>` : ""}
          <button class="track-more-btn" data-src-track="${i}" title="Выбрать источник звука (5 вариантов)">
            <svg viewBox="0 0 16 16" width="14" height="14"><circle cx="3.2" cy="8" r="1.3" fill="currentColor"/><circle cx="8" cy="8" r="1.3" fill="currentColor"/><circle cx="12.8" cy="8" r="1.3" fill="currentColor"/></svg>
          </button>
          <div class="track-row-dur">${formatSec(trackDurSec(tr))}</div>
        </div>
      </div>`;
    })
    .join("")}</div>`;
}

let ctxMenuTrack = null;

function openTrackContextMenu(e, track) {
  e.preventDefault();
  ctxMenuTrack = track;
  const menu = document.getElementById("track-ctx-menu");
  if (!menu) return;
  menu.classList.remove("hidden");
  const mw = menu.offsetWidth || 215;
  const mh = menu.offsetHeight || 220;
  const x = Math.min(e.clientX, window.innerWidth - mw - 10);
  const y = Math.min(e.clientY, window.innerHeight - mh - 10);
  menu.style.left = `${Math.max(8, x)}px`;
  menu.style.top = `${Math.max(8, y)}px`;
}

function closeTrackContextMenu() {
  document.getElementById("track-ctx-menu")?.classList.add("hidden");
  ctxMenuTrack = null;
}

function bindTrackRows(container, tracks, opts = {}) {
  container.querySelectorAll(".track-row[data-idx]").forEach((row) => {
    row.addEventListener("contextmenu", (e) => {
      const tr = tracks[Number(row.dataset.idx)];
      if (tr) openTrackContextMenu(e, tr);
    });
    row.addEventListener("click", async (e) => {
      const addPlBtn = e.target.closest("[data-add-pl]");
      if (addPlBtn) {
        e.stopPropagation();
        const tr = tracks[Number(addPlBtn.dataset.addPl)];
        if (tr) openAddToPlaylistModal(tr);
        return;
      }
      const rmPlBtn = e.target.closest("[data-rm-pl]");
      if (rmPlBtn && opts.onRemoveTrack) {
        e.stopPropagation();
        const tr = tracks[Number(rmPlBtn.dataset.rmPl)];
        if (tr) opts.onRemoveTrack(tr);
        return;
      }
      const moreBtn = e.target.closest("[data-src-track]");
      if (moreBtn) {
        e.stopPropagation();
        const tr = tracks[Number(moreBtn.dataset.srcTrack)];
        if (tr) openAudioSourcePicker(tr);
        return;
      }
      if (e.target.classList.contains("track-row-artist")) {
        const tr = tracks[Number(row.dataset.idx)];
        if (tr?.user) {
          e.stopPropagation();
          navigate({ type: "artist", artist: tr.user });
          return;
        }
      }
      const tr = tracks[Number(row.dataset.idx)];
      if (tr) playTrack(tr, tracks);
    });
  });
}

async function renderCurrentView() {
  const main = document.getElementById("main-content");
  main.classList.remove("view-stage");
  void main.offsetWidth;
  main.classList.add("view-stage");
  const v = state.currentView;

  if (!state.config?.oauth_token?.trim() && ["home", "stream", "likes", "albums", "artists"].includes(v.type)) {
    main.innerHTML = `<div class="empty-state" style="margin-top:60px">
      <h3>Добро пожаловать в Cloud X 2.0</h3>
      <p>Войдите через SoundCloud (или сначала настройте прокси, если SoundCloud ограничен в вашей сети), чтобы загрузить любимые треки, плейлисты и ленту.</p>
      <div style="display:flex;gap:10px;justify-content:center;margin-top:16px">
        <button id="btn-empty-web-login" class="btn-primary">Войти через SoundCloud</button>
        <button id="btn-empty-settings" class="btn-secondary">Настройки прокси</button>
      </div>
    </div>`;
    document.getElementById("btn-empty-web-login").addEventListener("click", () => {
      invoke("open_soundcloud_login").catch((e) => showToast(String(e)));
    });
    document.getElementById("btn-empty-settings").addEventListener("click", openSettingsModal);
    return;
  }

  if (v.type === "stats") {
    renderStatsPage(main);
    return;
  }

  if (v.type === "chat") {
    renderChatPage(main);
    return;
  }

  if (v.type === "home") {
    main.innerHTML = `
      <h1 class="page-title">Главная</h1>
      <div class="quick-hero">
        <div class="quick-hero-icon">
          <svg viewBox="0 0 24 24" width="30" height="30"><path d="M12 20.5l-1.4-1.3C5.4 14.6 2 11.5 2 7.8 2 4.8 4.4 2.5 7.4 2.5c1.7 0 3.3.8 4.6 2.1 1.3-1.3 2.9-2.1 4.6-2.1 3 0 5.4 2.3 5.4 5.3 0 3.7-3.4 6.8-8.6 11.4L12 20.5z" fill="currentColor"/></svg>
        </div>
        <div class="quick-hero-info">
          <h3>Любимые треки</h3>
          <p>${ruTracks(state.likes.length)} в вашей медиатеке</p>
        </div>
        <button id="home-play-likes" class="btn-primary">Слушать</button>
        <button id="home-shuffle-likes" class="btn-secondary">Перемешать</button>
      </div>
      ${state.savedAlbums.length ? `
        <div class="section-header"><h2>Избранные альбомы</h2></div>
        <div class="card-grid" id="home-albums">
          ${state.savedAlbums.slice(0, 8).map((al) => `
            <div class="media-card" data-home-al="${al.id}">
              <div class="card-cover-wrap">${imgTag(artworkUrl(al.artwork_url || al.tracks?.[0]?.artwork_url, al.user))}</div>
              <div class="card-title">${esc(al.title)}</div>
              <div class="card-sub">${esc(al.user?.username || "")}</div>
            </div>`).join("")}
        </div>` : ""}
      ${state.playlists.length ? `
        <div class="section-header"><h2>Недавние плейлисты</h2></div>
        <div class="card-grid" id="home-playlists">
          ${state.playlists.slice(0, 8).map((pl) => `
            <div class="media-card" data-pl-id="${pl.id}">
              <div class="card-cover-wrap">${imgTag(artworkUrl(pl.artwork_url || pl.tracks?.[0]?.artwork_url, pl.user))}</div>
              <div class="card-title">${esc(pl.title)}</div>
              <div class="card-sub">${esc(pl.user?.username || "")}</div>
            </div>`).join("")}
        </div>` : ""}
      ${state.related.length ? `
        <div class="section-header"><h2>Похожие треки</h2></div>
        <div id="home-related">${renderTrackRows(state.related)}</div>` : ""}
    `;

    document.getElementById("home-play-likes")?.addEventListener("click", () => {
      if (state.likes.length) playTrack(state.likes[0], state.likes);
    });
    document.getElementById("home-shuffle-likes")?.addEventListener("click", () => {
      if (state.likes.length) {
        const shuffled = [...state.likes].sort(() => Math.random() - 0.5);
        playTrack(shuffled[0], shuffled);
      }
    });
    main.querySelectorAll("[data-home-al]").forEach((c) => {
      c.addEventListener("click", () => {
        const al = state.savedAlbums.find((a) => String(a.id) === c.dataset.homeAl);
        if (al) navigate({ type: "release", album: al });
      });
    });
    main.querySelectorAll("[data-pl-id]").forEach((c) => {
      c.addEventListener("click", () => {
        const pl = state.playlists.find((p) => String(p.id) === c.dataset.plId);
        if (pl) navigate(pl.is_album ? { type: "release", album: pl } : { type: "playlist", playlist: pl });
      });
    });
    if (state.related.length) bindTrackRows(document.getElementById("home-related"), state.related);
    return;
  }

  if (v.type === "stream") {
    const items = state.stream.filter((it) => {
      if (!it.track) return false;
      const isRepost = String(it.type || "").toLowerCase().includes("repost");
      if (state.streamFilter === "releases") return !isRepost;
      if (state.streamFilter === "reposts") return isRepost;
      return true;
    });
    const tracks = items.map((it) => it.track);
    main.innerHTML = `
      <h1 class="page-title">Поток</h1>
      <div class="filter-pills">
        <button class="pill-btn ${state.streamFilter === "all" ? "active" : ""}" data-sf="all">Всё</button>
        <button class="pill-btn ${state.streamFilter === "releases" ? "active" : ""}" data-sf="releases">Релизы</button>
        <button class="pill-btn ${state.streamFilter === "reposts" ? "active" : ""}" data-sf="reposts">Репосты</button>
      </div>
      <div id="stream-tracks">${tracks.length ? renderTrackRows(tracks) : `<div class="empty-state"><p>В ленте пока нет треков.</p></div>`}</div>
    `;
    main.querySelectorAll("[data-sf]").forEach((b) => {
      b.addEventListener("click", () => {
        state.streamFilter = b.dataset.sf;
        renderCurrentView();
      });
    });
    if (tracks.length) bindTrackRows(document.getElementById("stream-tracks"), tracks);
    return;
  }

  if (v.type === "likes") {
    main.innerHTML = `
      <div class="section-header" style="margin-top:0">
        <h1 class="page-title" style="margin:0">Любимые треки</h1>
        <div style="display:flex;gap:8px">
          <button id="likes-play" class="btn-primary">Слушать</button>
          <button id="likes-shuffle" class="btn-secondary">Перемешать</button>
        </div>
      </div>
      ${state.likes.length ? `
      <div class="list-filter-bar">
        <svg viewBox="0 0 16 16" width="13.5" height="13.5"><circle cx="7" cy="7" r="4.8" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M10.7 10.7L14 14" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
        <input id="likes-filter-input" type="text" placeholder="Фильтр в любимых…" autocomplete="off" />
      </div>` : ""}
      <div id="likes-list">${state.likes.length ? renderTrackRows(state.likes) : `<div class="empty-state"><p>Список любимых треков пуст.</p></div>`}</div>
    `;
    const renderFilteredLikes = (q) => {
      const term = (q || "").trim().toLowerCase();
      const filtered = term
        ? state.likes.filter((t) => (t.title || "").toLowerCase().includes(term) || (t.user?.username || "").toLowerCase().includes(term))
        : state.likes;
      const box = document.getElementById("likes-list");
      box.innerHTML = filtered.length ? renderTrackRows(filtered) : `<div class="empty-state"><p>Ничего не найдено.</p></div>`;
      if (filtered.length) bindTrackRows(box, filtered);
    };
    document.getElementById("likes-filter-input")?.addEventListener("input", (e) => renderFilteredLikes(e.target.value));
    document.getElementById("likes-play")?.addEventListener("click", () => {
      if (state.likes.length) playTrack(state.likes[0], state.likes);
    });
    document.getElementById("likes-shuffle")?.addEventListener("click", () => {
      if (state.likes.length) {
        const sh = [...state.likes].sort(() => Math.random() - 0.5);
        playTrack(sh[0], sh);
      }
    });
    if (state.likes.length) bindTrackRows(document.getElementById("likes-list"), state.likes);
    return;
  }

  if (v.type === "albums") {
    main.innerHTML = `
      <h1 class="page-title">Избранные альбомы</h1>
      ${state.savedAlbums.length ? `
        <div class="card-grid" id="saved-albums-grid">
          ${state.savedAlbums.map((al) => `
            <div class="media-card" data-sal="${al.id}">
              <div class="card-cover-wrap">${imgTag(artworkUrl(al.artwork_url || al.tracks?.[0]?.artwork_url, al.user))}</div>
              <div class="card-title">${esc(al.title)}</div>
              <div class="card-sub">${esc(al.user?.username || "")}</div>
            </div>`).join("")}
        </div>` : `<div class="empty-state"><p>Избранных альбомов пока нет. Откройте любой альбом или сингл и нажмите «★ В медиатеку».</p></div>`}
    `;
    main.querySelectorAll("[data-sal]").forEach((c) => {
      c.addEventListener("click", () => {
        const al = state.savedAlbums.find((a) => String(a.id) === c.dataset.sal);
        if (al) navigate({ type: "release", album: al });
      });
    });
    return;
  }

  if (v.type === "artists") {
    main.innerHTML = `
      <h1 class="page-title">Артисты</h1>
      <div class="card-grid" id="artists-grid">
        ${state.followings.map((u) => `
          <div class="media-card" data-uid="${u.id}">
            <div class="card-cover-wrap round"><img src="${esc(artworkUrl(u.avatar_url))}" alt="" /></div>
            <div class="card-title" style="text-align:center">${esc(u.username)}</div>
            <div class="card-sub" style="text-align:center">${ruTracks(u.track_count || 0)}</div>
          </div>`).join("")}
      </div>
    `;
    main.querySelectorAll("[data-uid]").forEach((c) => {
      c.addEventListener("click", () => {
        const u = state.followings.find((x) => String(x.id) === c.dataset.uid);
        if (u) navigate({ type: "artist", artist: u });
      });
    });
    return;
  }

  if (v.type === "playlist") {
    const pl = v.playlist;
    const isOwn = state.me?.id && pl.user?.id === state.me.id;
    const isLikedPl = state.playlists.some((p) => p.id === pl.id);
    main.innerHTML = `
      <div class="release-hero">
        <img class="release-cover" src="${esc(artworkUrl(pl.artwork_url || pl.tracks?.[0]?.artwork_url, pl.user))}" alt="" />
        <div>
          <div class="release-title" id="pl-head-title">${esc(pl.title)}</div>
          <button class="release-artist-btn" id="pl-author">${esc(pl.user?.username || "SoundCloud")}</button>
          <div class="release-meta" id="pl-head-count">${ruTracks(pl.track_count || pl.tracks?.length || 0)}</div>
          <div class="release-actions">
            <button id="pl-play" class="btn-primary">Воспроизвести</button>
            <button id="pl-shuffle" class="btn-secondary">Перемешать</button>
            ${isOwn ? `
              <button id="pl-rename" class="btn-secondary">Переименовать</button>
              <button id="pl-delete" class="btn-secondary">Удалить плейлист</button>
            ` : `
              <button id="pl-like-toggle" class="btn-secondary ${isLikedPl ? "btn-fav-active" : ""}">${isLikedPl ? "★ В медиатеке" : "☆ В медиатеку"}</button>
            `}
          </div>
        </div>
      </div>
      <div class="list-filter-bar" id="pl-filter-wrap" style="display:none">
        <svg viewBox="0 0 16 16" width="13.5" height="13.5"><circle cx="7" cy="7" r="4.8" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M10.7 10.7L14 14" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
        <input id="pl-filter-input" type="text" placeholder="Фильтр в плейлисте…" autocomplete="off" />
      </div>
      <div id="pl-tracks"><div class="empty-state"><p>Загружаем треки…</p></div></div>
    `;
    document.getElementById("pl-author")?.addEventListener("click", () => {
      if (pl.user) navigate({ type: "artist", artist: pl.user });
    });
    document.getElementById("pl-rename")?.addEventListener("click", () => openRenamePlaylistModal(pl));
    document.getElementById("pl-delete")?.addEventListener("click", async () => {
      try {
        await invoke("sc_delete_playlist", { playlistId: pl.id });
        state.playlists = state.playlists.filter((p) => p.id !== pl.id);
        renderSidebarPlaylists();
        showToast("Плейлист удалён");
        navigate({ type: "home" });
      } catch (e) {
        showToast(String(e));
      }
    });
    document.getElementById("pl-like-toggle")?.addEventListener("click", async (ev) => {
      const btn = ev.currentTarget;
      const nowSaved = !state.playlists.some((p) => p.id === pl.id);
      try {
        await invoke("sc_toggle_playlist_like", { playlistId: pl.id, like: nowSaved });
        if (nowSaved) state.playlists.unshift(pl);
        else state.playlists = state.playlists.filter((p) => p.id !== pl.id);
        btn.classList.toggle("btn-fav-active", nowSaved);
        btn.textContent = nowSaved ? "★ В медиатеке" : "☆ В медиатеку";
        renderSidebarPlaylists();
        showToast(nowSaved ? "Добавлено в медиатеку" : "Удалено из медиатеки");
      } catch (e) {
        showToast(String(e));
      }
    });
    try {
      let tracks = await invoke("sc_get_playlist_tracks", { playlistId: pl.id });
      if (state.currentView !== v) return;
      const box = document.getElementById("pl-tracks");
      const filterWrap = document.getElementById("pl-filter-wrap");
      const filterInput = document.getElementById("pl-filter-input");
      if (filterWrap && tracks.length > 3) filterWrap.style.display = "flex";
      const paintPlTracks = () => {
        const term = (filterInput?.value || "").trim().toLowerCase();
        const visible = term
          ? tracks.filter((t) => (t.title || "").toLowerCase().includes(term) || (t.user?.username || "").toLowerCase().includes(term))
          : tracks;
        document.getElementById("pl-head-count").textContent = ruTracks(tracks.length);
        box.innerHTML = visible.length
          ? renderTrackRows(visible, false, { removablePlaylistId: isOwn ? pl.id : null })
          : `<div class="empty-state"><p>${term ? "Ничего не найдено." : "В этом плейлисте пока нет треков."}</p></div>`;
        if (visible.length) {
          bindTrackRows(box, visible, {
            onRemoveTrack: isOwn
              ? async (tr) => {
                  try {
                    const updated = await invoke("sc_remove_track_from_playlist", { playlistId: pl.id, trackId: tr.id });
                    tracks = tracks.filter((x) => x.id !== tr.id);
                    const idx = state.playlists.findIndex((x) => x.id === pl.id);
                    if (idx >= 0 && updated) state.playlists[idx] = updated;
                    paintPlTracks();
                    showToast("Трек убран из плейлиста");
                  } catch (e) {
                    showToast(String(e));
                  }
                }
              : null,
          });
        }
      };
      filterInput?.addEventListener("input", paintPlTracks);
      paintPlTracks();
      document.getElementById("pl-play")?.addEventListener("click", () => tracks.length && playTrack(tracks[0], tracks));
      document.getElementById("pl-shuffle")?.addEventListener("click", () => {
        if (tracks.length) {
          const sh = [...tracks].sort(() => Math.random() - 0.5);
          playTrack(sh[0], sh);
        }
      });
    } catch (err) {
      showToast(String(err));
    }
    return;
  }

  if (v.type === "artist") {
    const artist = v.artist;
    const renderProfile = (prof) => {
      const user = prof.user && prof.user.id ? prof.user : artist;
      const av = artworkUrl(user.avatar_url);
      const tracks = prof.tracks || [];
      const topTracks = [...tracks].sort((a, b) => (b.playback_count || 0) - (a.playback_count || 0));
      const allAlbums = [...(prof.albums || [])].sort((a, b) => (parseDate(b)?.getTime() || 0) - (parseDate(a)?.getTime() || 0));
      const fullAlbums = allAlbums.filter((a) => (a.track_count || a.tracks?.length || 0) > 6 && String(a.set_type || "").toLowerCase() !== "ep");
      const eps = allAlbums.filter((a) => !fullAlbums.includes(a));
      const singles = [...tracks].sort((a, b) => (parseDate(b)?.getTime() || 0) - (parseDate(a)?.getTime() || 0));

      const latestCandidates = [];
      if (fullAlbums[0]) latestCandidates.push({ date: parseDate(fullAlbums[0]), title: fullAlbums[0].title, count: ruTracks(fullAlbums[0].track_count || 1), art: artworkUrl(fullAlbums[0].artwork_url, user), target: { type: "release", album: fullAlbums[0] } });
      if (eps[0]) latestCandidates.push({ date: parseDate(eps[0]), title: eps[0].title, count: ruTracks(eps[0].track_count || 1), art: artworkUrl(eps[0].artwork_url, user), target: { type: "release", album: eps[0] } });
      if (singles[0]) latestCandidates.push({ date: parseDate(singles[0]), title: `${singles[0].title} — Сингл`, count: "1 трек", art: artworkUrl(singles[0].artwork_url, user), target: { type: "release", single: singles[0] } });
      latestCandidates.sort((a, b) => (b.date?.getTime() || 0) - (a.date?.getTime() || 0));
      const latest = latestCandidates[0];

      main.innerHTML = `
        <div class="artist-hero">
          <div class="artist-hero-bg" style="background-image:url('${esc(av)}')"></div>
          <div class="artist-hero-content">
            <img class="artist-hero-avatar" src="${esc(av)}" alt="" />
            <div>
              <div class="artist-hero-name">${esc(user.username)}</div>
              <div class="artist-hero-sub">${(user.followers_count || 0).toLocaleString("ru-RU")} подписчиков</div>
              <div class="artist-hero-actions">
                <button id="art-play" class="btn-primary">Воспроизвести</button>
                <button id="art-shuffle" class="btn-secondary">Перемешать</button>
              </div>
            </div>
          </div>
        </div>
        ${latest ? `
          <div id="art-latest" class="latest-release-card">
            <img src="${esc(latest.art)}" alt="" />
            <div>
              <div class="latest-release-date">${esc(formatRuDate(latest.date, true))}</div>
              <div class="latest-release-title">${esc(latest.title)}</div>
              <div class="latest-release-count">${esc(latest.count)}</div>
            </div>
          </div>` : ""}
        ${topTracks.length ? `
          <div class="section-header"><h2>Популярные треки</h2></div>
          <div id="art-top">${renderTrackRows(topTracks.slice(0, 6))}</div>` : ""}
        ${fullAlbums.length ? `
          <div class="section-header"><h2>Альбомы</h2></div>
          <div class="card-row-scroll" id="art-albums">
            ${fullAlbums.map((al, i) => `
              <div class="media-card" data-al-idx="${i}">
                <div class="card-cover-wrap"><img src="${esc(artworkUrl(al.artwork_url, user))}" alt="" /></div>
                <div class="card-title">${esc(al.title)}</div>
                <div class="card-sub">${parseDate(al)?.getFullYear() || ""}</div>
              </div>`).join("")}
          </div>` : ""}
        ${(eps.length || singles.length) ? `
          <div class="section-header"><h2>Синглы и EP</h2></div>
          <div class="card-row-scroll" id="art-singles">
            ${eps.map((ep, i) => `
              <div class="media-card" data-ep-idx="${i}">
                <div class="card-cover-wrap"><img src="${esc(artworkUrl(ep.artwork_url, user))}" alt="" /></div>
                <div class="card-title">${esc(ep.title)}</div>
                <div class="card-sub">${parseDate(ep)?.getFullYear() || ""}</div>
              </div>`).join("")}
            ${singles.slice(0, 20).map((sg, i) => `
              <div class="media-card" data-sg-idx="${i}">
                <div class="card-cover-wrap"><img src="${esc(artworkUrl(sg.artwork_url, user))}" alt="" /></div>
                <div class="card-title">${esc(sg.title)} — Сингл</div>
                <div class="card-sub">${parseDate(sg)?.getFullYear() || ""}</div>
              </div>`).join("")}
          </div>` : ""}
      `;

      document.getElementById("art-play")?.addEventListener("click", () => topTracks.length && playTrack(topTracks[0], topTracks));
      document.getElementById("art-shuffle")?.addEventListener("click", () => {
        if (topTracks.length) {
          const sh = [...topTracks].sort(() => Math.random() - 0.5);
          playTrack(sh[0], sh);
        }
      });
      document.getElementById("art-latest")?.addEventListener("click", () => navigate(latest.target));
      if (topTracks.length) bindTrackRows(document.getElementById("art-top"), topTracks.slice(0, 6));
      main.querySelectorAll("[data-al-idx]").forEach((c) => c.addEventListener("click", () => navigate({ type: "release", album: fullAlbums[Number(c.dataset.alIdx)] })));
      main.querySelectorAll("[data-ep-idx]").forEach((c) => c.addEventListener("click", () => navigate({ type: "release", album: eps[Number(c.dataset.epIdx)] })));
      main.querySelectorAll("[data-sg-idx]").forEach((c) => c.addEventListener("click", () => navigate({ type: "release", single: singles[Number(c.dataset.sgIdx)] })));
    };

    if (state.artistCache.has(artist.id)) {
      renderProfile(state.artistCache.get(artist.id));
    } else {
      const avInit = artworkUrl(artist.avatar_url);
      main.innerHTML = `
        <div class="artist-hero">
          <div class="artist-hero-bg" style="background-image:url('${esc(avInit)}')"></div>
          <div class="artist-hero-content">
            ${imgTag(avInit, "artist-hero-avatar")}
            <div>
              <div class="artist-hero-name">${esc(artist.username || "Артист")}</div>
              <div class="artist-hero-sub">Загружаем дискографию…</div>
            </div>
          </div>
        </div>
        <div class="empty-state"><p>Загружаем треки и релизы ${esc(artist.username || "")}…</p></div>`;
      try {
        const uid = Number(artist.id);
        if (!Number.isFinite(uid) || uid <= 0) {
          throw new Error("Некорректный ID артиста");
        }
        const prof = await invoke("sc_get_artist_profile", { userId: uid });
        state.artistCache.set(artist.id, prof);
        if (state.currentView === v) renderProfile(prof);
      } catch (err) {
        if (state.currentView === v) {
          main.innerHTML = `<div class="empty-state"><h3>Не удалось загрузить профиль</h3><p>${esc(err)}</p><button id="retry-artist" class="btn-primary">Повторить</button></div>`;
          document.getElementById("retry-artist")?.addEventListener("click", () => renderCurrentView());
        }
      }
    }
    return;
  }

  if (v.type === "release") {
    let album = v.album || null;
    const single = v.single || null;
    let tracks = single ? [single] : [];
    const artist = album?.user || single?.user;

    const renderRelease = () => {
      const title = album ? album.title : single?.title || "Релиз";
      const art = artworkUrl(album?.artwork_url || single?.artwork_url, artist);
      const date = parseDate(album || single);
      const genre = album?.genre || single?.genre || "";
      const totalSec = tracks.reduce((s, t) => s + trackDurSec(t), 0);
      const mins = Math.max(1, Math.round(totalSec / 60));
      const inLib = isReleaseSavedOnPC(album, single);

      main.innerHTML = `
        <div class="release-hero">
          <img class="release-cover" src="${esc(art)}" alt="" />
          <div>
            <div class="release-title">${esc(title)}</div>
            ${artist ? `<button id="rel-artist" class="release-artist-btn">${esc(artist.username)}</button>` : ""}
            <div class="release-meta">${[genre, date?.getFullYear(), album ? "Альбом" : "Сингл"].filter(Boolean).join(" • ")}</div>
            <div class="release-actions">
              <button id="rel-play" class="btn-primary">Воспроизвести</button>
              <button id="rel-shuffle" class="btn-secondary">Перемешать</button>
              <button id="rel-fav" class="btn-secondary ${inLib ? "btn-fav-active" : ""}" title="${inLib ? "Удалить из медиатеки" : "Добавить альбом в избранное"}">
                ${inLib ? "★ В медиатеке (Удалить)" : "☆ В медиатеку"}
              </button>
            </div>
          </div>
        </div>
        <div id="rel-tracks">${renderTrackRows(tracks, true)}</div>
        <div class="release-footer">
          ${date ? `<div>${esc(formatRuDate(date))}</div>` : ""}
          <div>${ruTracks(tracks.length)}, ${mins} мин.</div>
          ${artist ? `<div>℗ ${date?.getFullYear() || ""} ${esc(artist.username)}</div>` : ""}
        </div>
      `;
      document.getElementById("rel-artist")?.addEventListener("click", () => navigate({ type: "artist", artist }));
      document.getElementById("rel-play")?.addEventListener("click", () => tracks.length && playTrack(tracks[0], tracks));
      document.getElementById("rel-shuffle")?.addEventListener("click", () => {
        if (tracks.length) {
          const sh = [...tracks].sort(() => Math.random() - 0.5);
          playTrack(sh[0], sh);
        }
      });
      document.getElementById("rel-fav")?.addEventListener("click", async () => {
        if (isReleaseSavedOnPC(album, single)) {
          await removeReleaseFromPCLibrary(album, single);
          showToast("Удалено из медиатеки");
        } else {
          await saveReleaseToPCLibrary(album, single, tracks);
          showToast("Добавлено в избранные альбомы");
        }
        renderRelease();
      });
      bindTrackRows(document.getElementById("rel-tracks"), tracks);
    };

    renderRelease();

    if (album) {
      if (album.id < 0 && album.tracks?.length) {
        tracks = album.tracks;
        renderRelease();
      } else {
        const full = await invoke("sc_get_playlist_tracks", { playlistId: album.id }).catch(() => []);
        if (full.length && state.currentView === v) {
          tracks = full;
          renderRelease();
        }
      }
    } else if (single && v.resolveParent && artist) {
      const prof = state.artistCache.get(artist.id) || (await invoke("sc_get_artist_profile", { userId: artist.id }).catch(() => null));
      if (prof) {
        state.artistCache.set(artist.id, prof);
        const parent = (prof.albums || []).find((al) => (al.tracks || []).some((t) => t.id === single.id));
        if (parent && state.currentView === v) {
          album = parent;
          const full = await invoke("sc_get_playlist_tracks", { playlistId: parent.id }).catch(() => []);
          if (full.length && state.currentView === v) {
            tracks = full;
            renderRelease();
          }
        }
      }
    }
    return;
  }

  if (v.type === "search") {
    main.innerHTML = `<h1 class="page-title">Поиск: «${esc(v.query)}»</h1><div class="empty-state"><p>Ищем…</p></div>`;
    try {
      const res = await invoke("sc_search", { query: v.query });
      if (state.currentView !== v) return;
      const tracks = res.tracks || [];
      const users = res.users || [];
      const pls = res.playlists || [];
      main.innerHTML = `
        <h1 class="page-title">Поиск: «${esc(v.query)}»</h1>
        ${users.length ? `
          <div class="section-header"><h2>Артисты</h2></div>
          <div class="card-row-scroll">
            ${users.slice(0, 8).map((u, i) => `
              <div class="media-card" data-su="${i}">
                <div class="card-cover-wrap round"><img src="${esc(artworkUrl(u.avatar_url))}" alt="" /></div>
                <div class="card-title" style="text-align:center">${esc(u.username)}</div>
              </div>`).join("")}
          </div>` : ""}
        ${tracks.length ? `
          <div class="section-header"><h2>Треки</h2></div>
          <div id="search-tracks">${renderTrackRows(tracks)}</div>` : ""}
        ${pls.length ? `
          <div class="section-header"><h2>Плейлисты и альбомы</h2></div>
          <div class="card-grid">
            ${pls.slice(0, 10).map((pl, i) => `
              <div class="media-card" data-sp="${i}">
                <div class="card-cover-wrap"><img src="${esc(artworkUrl(pl.artwork_url, pl.user))}" alt="" /></div>
                <div class="card-title">${esc(pl.title)}</div>
                <div class="card-sub">${esc(pl.user?.username || "")}</div>
              </div>`).join("")}
          </div>` : ""}
      `;
      main.querySelectorAll("[data-su]").forEach((c) => c.addEventListener("click", () => navigate({ type: "artist", artist: users[Number(c.dataset.su)] })));
      main.querySelectorAll("[data-sp]").forEach((c) => {
        const pl = pls[Number(c.dataset.sp)];
        c.addEventListener("click", () => navigate(pl.is_album ? { type: "release", album: pl } : { type: "playlist", playlist: pl }));
      });
      if (tracks.length) bindTrackRows(document.getElementById("search-tracks"), tracks);
    } catch (err) {
      showToast(String(err));
    }
  }
}

// Elastic Sliders (Scrubber & Volume)
function bindElasticSlider(el, onInput, onCommit) {
  let dragging = false;
  const calc = (clientX) => {
    const rect = el.getBoundingClientRect();
    return Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
  };
  el.addEventListener("pointerdown", (e) => {
    dragging = true;
    el.classList.add("dragging");
    el.setPointerCapture(e.pointerId);
    onInput(calc(e.clientX));
  });
  el.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    onInput(calc(e.clientX));
  });
  el.addEventListener("pointerup", (e) => {
    if (!dragging) return;
    dragging = false;
    el.classList.remove("dragging");
    onCommit(calc(e.clientX));
  });
}

let isScrubbing = false;
function seekToSeconds(sec) {
  const target = Math.max(0, Number(sec) || 0);
  if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
    ytPlayer.seekTo(target, true);
    broadcastConnectState(true);
    return;
  }
  audio.currentTime = target;
  broadcastConnectState(true);
}

function seekToFraction(frac) {
  if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
    const dur = ytPlayer.getDuration() || trackDurSec(state.currentTrack);
    if (dur > 0) ytPlayer.seekTo(dur * frac, true);
    broadcastConnectState(true);
    return;
  }
  const dur = Number.isFinite(audio.duration) ? audio.duration : trackDurSec(state.currentTrack);
  if (dur > 0) audio.currentTime = dur * frac;
  broadcastConnectState(true);
}

const handleScrubInput = (frac) => {
  isScrubbing = true;
  const dur = state.playbackMode === "youtube" && ytPlayer
    ? (ytPlayer.getDuration() || trackDurSec(state.currentTrack))
    : (Number.isFinite(audio.duration) ? audio.duration : trackDurSec(state.currentTrack));
  setScrubberVisual(frac, dur * frac, dur);
};
const handleScrubCommit = (frac) => {
  seekToFraction(frac);
  isScrubbing = false;
};
bindElasticSlider(document.getElementById("scrubber-track"), handleScrubInput, handleScrubCommit);
bindElasticSlider(document.getElementById("np-scrubber-track"), handleScrubInput, handleScrubCommit);

let volumeSaveTimer = null;
let isMuted = false;
let volumeBeforeMute = 0.85;

function updateMuteButtonUI() {
  const onIcon = document.getElementById("vol-icon-on");
  const offIcon = document.getElementById("vol-icon-muted");
  const btn = document.getElementById("btn-mute");
  const fill = document.getElementById("volume-fill");
  onIcon?.classList.toggle("hidden", isMuted);
  offIcon?.classList.toggle("hidden", !isMuted);
  btn?.classList.toggle("active", isMuted);
  if (fill) {
    fill.style.opacity = isMuted ? "0.32" : "1";
  }
}

function toggleMuteVolume() {
  const currentSaved = Math.max(0, Math.min(1, state.config?.volume ?? audio.volume ?? 0.85));
  if (!isMuted) {
    volumeBeforeMute = currentSaved > 0.01 ? currentSaved : 0.5;
    isMuted = true;
    audio.muted = true;
    if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.mute === "function") {
      try { ytPlayer.mute(); } catch {}
    }
  } else {
    isMuted = false;
    audio.muted = false;
    audio.volume = volumeBeforeMute;
    if (state.config) state.config.volume = volumeBeforeMute;
    if (state.playbackMode === "youtube" && ytPlayer) {
      try {
        if (typeof ytPlayer.unMute === "function") ytPlayer.unMute();
        ytPlayer.setVolume(Math.round(volumeBeforeMute * 100));
      } catch {}
    }
    const fill = document.getElementById("volume-fill");
    if (fill) fill.style.transform = `scaleX(${volumeBeforeMute})`;
  }
  updateMuteButtonUI();
  broadcastMiniState();
  broadcastConnectState(true);
}

function setAppVolume(frac, persist = false) {
  const v = Math.max(0, Math.min(1, frac));
  if (v > 0.001 && isMuted) {
    isMuted = false;
    audio.muted = false;
    if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.unMute === "function") {
      try { ytPlayer.unMute(); } catch {}
    }
    updateMuteButtonUI();
  }
  audio.volume = v;
  if (v > 0.01) volumeBeforeMute = v;
  if (state.config) state.config.volume = v;
  if (state.playbackMode === "youtube" && ytPlayer) {
    try { ytPlayer.setVolume(Math.round(v * 100)); } catch {}
  }
  const fill = document.getElementById("volume-fill");
  if (fill) fill.style.transform = `scaleX(${v})`;
  if (persist && state.config) {
    clearTimeout(volumeSaveTimer);
    volumeSaveTimer = setTimeout(() => {
      if (state.config) invoke("save_config", { cfg: state.config }).catch(() => {});
    }, 500);
  }
  broadcastMiniState();
  broadcastConnectState(persist);
}

bindElasticSlider(
  document.getElementById("volume-track"),
  (frac) => setAppVolume(frac, false),
  (frac) => setAppVolume(frac, true)
);

let lastMiniTick = 0;
audio.addEventListener("timeupdate", () => {
  if (isScrubbing || state.playbackMode !== "audio") return;
  const dur = Number.isFinite(audio.duration) && audio.duration > 0 ? audio.duration : trackDurSec(state.currentTrack);
  const cur = audio.currentTime || 0;
  const frac = dur > 0 ? Math.min(1, cur / dur) : 0;
  if (!document.hidden) {
    setScrubberVisual(frac, cur, dur);
    syncActiveLyric(cur);
  }
  if (state.isPlaying && state.currentTrack) {
    recordListeningProgress(state.currentTrack, cur);
  }
  maybePreResolveNextTrack(cur, dur);
  saveSessionSnapshot(false);
  const now = performance.now();
  if (now - lastMiniTick > 250) {
    lastMiniTick = now;
    broadcastMiniState(frac);
  }
  maybeTickConnectBroadcast();
});
audio.addEventListener("play", () => {
  updatePlayIcon();
  syncDiscordPresence(true);
});
audio.addEventListener("pause", () => {
  updatePlayIcon();
  syncDiscordPresence(true);
  saveSessionSnapshot(true);
  saveListeningStats();
});
audio.addEventListener("ended", playNext);

// Settings & EQ Modals
async function refreshLyricsCacheStatsUI() {
  const el = document.getElementById("cache-lyrics-stats");
  if (!el) return;
  try {
    const st = await invoke("get_cache_stats");
    const kb = Math.max(0, Math.round((st?.bytes || 0) / 1024));
    el.textContent = `Сохранено текстов: ${st?.count || 0} (${kb} КБ)`;
  } catch {
    el.textContent = "Кэш текстов пуст";
  }
}

function openSettingsModal() {
  const c = state.config;
  const acctCard = document.getElementById("settings-account-card");
  const loginBtn = document.getElementById("btn-sc-web-login");
  const verifyBtn = document.getElementById("btn-sc-verify");
  const logoutBtn = document.getElementById("btn-sc-logout");
  const profEditBox = document.getElementById("settings-profile-edit");
  const diagEl = document.getElementById("sc-session-diag");
  if (diagEl) {
    diagEl.textContent = "";
    diagEl.style.color = "";
  }
  const profStatusEl = document.getElementById("prof-save-status");
  if (profStatusEl) {
    profStatusEl.textContent = "";
    profStatusEl.style.color = "";
  }
  pendingProfileAvatarDataUri = null;
  if (c.oauth_token && c.oauth_token.trim()) {
    const uname = state.me?.username || "Подключён";
    if (acctCard) acctCard.textContent = `Аккаунт SoundCloud: ${uname} (авторизован)`;
    if (loginBtn) loginBtn.textContent = "Переподключить SoundCloud";
    verifyBtn?.classList.remove("hidden");
    logoutBtn?.classList.remove("hidden");
    profEditBox?.classList.remove("hidden");
    const avaPreview = document.getElementById("prof-ava-preview");
    if (avaPreview) avaPreview.src = artworkUrl(state.me?.avatar_url) || "";
    const uIn = document.getElementById("prof-username");
    const fnIn = document.getElementById("prof-fullname");
    const cIn = document.getElementById("prof-city");
    const bIn = document.getElementById("prof-bio");
    if (uIn) uIn.value = state.me?.username || "";
    if (fnIn) fnIn.value = state.me?.full_name || "";
    if (cIn) cIn.value = state.me?.city || "";
    if (bIn) bIn.value = state.me?.description || "";
  } else {
    if (acctCard) acctCard.textContent = "Войдите через официальное окно SoundCloud — токен сохранится автоматически, без ручного копирования.";
    if (loginBtn) loginBtn.textContent = "Войти через SoundCloud";
    verifyBtn?.classList.add("hidden");
    logoutBtn?.classList.add("hidden");
    profEditBox?.classList.add("hidden");
  }
  document.getElementById("cfg-proxy-enabled").checked = !!c.proxy_enabled;
  document.getElementById("cfg-proxy-type").value = c.proxy_type || "socks5";
  document.getElementById("cfg-proxy-host").value = c.proxy_host || "127.0.0.1";
  document.getElementById("cfg-proxy-port").value = c.proxy_port || 10808;
  document.getElementById("cfg-proxy-user").value = c.proxy_username || "";
  document.getElementById("cfg-proxy-pass").value = c.proxy_password || "";
  document.getElementById("cfg-theme").value = c.theme || "dark";
  document.getElementById("cfg-accent").value = c.accent_color || "#FA243C";
  document.getElementById("cfg-close-to-tray").checked = c.close_to_tray !== false;
  document.getElementById("cfg-discord-rpc").checked = c.discord_rpc_enabled !== false;
  document.getElementById("cfg-restore-mini").checked = !!c.restore_taskbar_mini;
  document.getElementById("ping-status").textContent = "";
  refreshLyricsCacheStatsUI();
  renderAccountStatsUI();
  document.getElementById("modal-settings").classList.add("open");
}

// Listening Stats (Week / Month / All Time + Wrapped/Replay Page + Cross-Device Sync)
const STATS_LEGACY_KEY = "cloudx_listening_stats_v1";
const statsRuntime = {
  userId: null,
  store: null,
  remoteStore: null,
  selectedPeriod: "week",
  lastTrackId: null,
  lastPosSec: 0,
  sessionSec: 0,
  playCounted: false,
  lastSavedAt: 0,
};

function statsLocalKey() {
  return statsRuntime.userId ? `cloudx_stats_pc_${statsRuntime.userId}` : STATS_LEGACY_KEY;
}
function statsRemoteKey() {
  return statsRuntime.userId ? `cloudx_stats_ios_${statsRuntime.userId}` : "cloudx_stats_ios_guest";
}

function switchListeningStatsAccount(userId) {
  const norm = userId && Number(userId) > 0 ? String(userId) : null;
  if (norm === statsRuntime.userId && statsRuntime.store) return;
  saveListeningStats();
  statsRuntime.userId = norm;
  statsRuntime.store = null;
  statsRuntime.remoteStore = null;
  loadListeningStats();
  if (state.currentView?.type === "stats") renderCurrentView();
}

function loadListeningStats() {
  if (statsRuntime.store) return statsRuntime.store;
  try {
    let raw = localStorage.getItem(statsLocalKey());
    if (!raw && statsLocalKey() !== STATS_LEGACY_KEY) {
      raw = localStorage.getItem(STATS_LEGACY_KEY);
      if (raw) localStorage.setItem(statsLocalKey(), raw);
    }
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed === "object") {
        statsRuntime.store = {
          daily: parsed.daily || {},
          dailyTracks: parsed.dailyTracks || {},
          totalSec: Number(parsed.totalSec) || 0,
          totalPlays: Number(parsed.totalPlays) || 0,
          tracks: parsed.tracks || {},
        };
      }
    }
    const rRaw = localStorage.getItem(statsRemoteKey());
    if (rRaw) {
      const rParsed = JSON.parse(rRaw);
      if (rParsed && typeof rParsed === "object") statsRuntime.remoteStore = rParsed;
    }
  } catch {}
  if (!statsRuntime.store) {
    statsRuntime.store = { daily: {}, dailyTracks: {}, totalSec: 0, totalPlays: 0, tracks: {} };
  }
  return statsRuntime.store;
}

function saveListeningStats() {
  if (!statsRuntime.store) return;
  try {
    localStorage.setItem(statsLocalKey(), JSON.stringify(statsRuntime.store));
  } catch {}
}

function exportCompactStatsForCloud() {
  const st = loadListeningStats();
  const now = new Date();
  const recentDaily = {};
  const recentDailyTracks = {};
  for (let i = 0; i < 30; i++) {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
    const k = statsTodayKey(d);
    if (st.daily[k] > 0) recentDaily[k] = st.daily[k];
    if (st.dailyTracks?.[k] && Object.keys(st.dailyTracks[k]).length) {
      recentDailyTracks[k] = {};
      for (const [tid, e] of Object.entries(st.dailyTracks[k])) {
        recentDailyTracks[k][tid] = { plays: e.plays || 0, seconds: e.sec || 0 };
      }
    }
  }
  const topList = Object.values(st.tracks || {})
    .sort((a, b) => (b.plays - a.plays) || (b.sec - a.sec))
    .slice(0, 25);
  const compactTracks = {};
  for (const t of topList) {
    compactTracks[String(t.id)] = {
      id: Number(t.id),
      title: t.title || "",
      artist: t.artist || "",
      artworkURL: t.cover || null,
      playCount: t.plays || 0,
      secondsListened: t.sec || 0,
      lastPlayedAt: (t.lastAt ? t.lastAt / 1000 : Date.now() / 1000) - 978307200, // Apple ReferenceDate
    };
  }
  return JSON.stringify({
    dailySeconds: recentDaily,
    dailyTrackStats: recentDailyTracks,
    totalSeconds: st.totalSec || 0,
    totalPlays: st.totalPlays || 0,
    tracks: compactTracks,
  });
}

function applyRemoteIosStatsPayload(text) {
  try {
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== "object") return;
    const norm = {
      daily: parsed.dailySeconds || {},
      dailyTracks: {},
      totalSec: Number(parsed.totalSeconds) || 0,
      totalPlays: Number(parsed.totalPlays) || 0,
      tracks: {},
    };
    for (const [day, map] of Object.entries(parsed.dailyTrackStats || {})) {
      norm.dailyTracks[day] = {};
      for (const [tid, e] of Object.entries(map || {})) {
        norm.dailyTracks[day][tid] = { plays: Number(e.plays) || 0, sec: Number(e.seconds) || 0 };
      }
    }
    for (const [tid, t] of Object.entries(parsed.tracks || {})) {
      norm.tracks[tid] = {
        id: Number(t.id),
        title: t.title || "",
        artist: t.artist || "",
        cover: t.artworkURL || "",
        plays: Number(t.playCount) || 0,
        sec: Number(t.secondsListened) || 0,
        lastAt: Date.now(),
      };
    }
    statsRuntime.remoteStore = norm;
    localStorage.setItem(statsRemoteKey(), JSON.stringify(norm));
    if (state.currentView?.type === "stats") {
      renderStatsPage(document.getElementById("main-content"));
    }
  } catch {}
}

function getMergedListeningStats() {
  const local = loadListeningStats();
  const rem = statsRuntime.remoteStore;
  if (!rem) return local;
  const out = {
    daily: { ...local.daily },
    dailyTracks: {},
    totalSec: (local.totalSec || 0) + (rem.totalSec || 0),
    totalPlays: (local.totalPlays || 0) + (rem.totalPlays || 0),
    tracks: {},
  };
  for (const [d, s] of Object.entries(rem.daily || {})) {
    out.daily[d] = (out.daily[d] || 0) + (Number(s) || 0);
  }
  const mergeDays = (src) => {
    for (const [day, map] of Object.entries(src || {})) {
      if (!out.dailyTracks[day]) out.dailyTracks[day] = {};
      for (const [tid, e] of Object.entries(map || {})) {
        if (!out.dailyTracks[day][tid]) out.dailyTracks[day][tid] = { plays: 0, sec: 0 };
        out.dailyTracks[day][tid].plays += Number(e.plays) || 0;
        out.dailyTracks[day][tid].sec += Number(e.sec) || 0;
      }
    }
  };
  mergeDays(local.dailyTracks);
  mergeDays(rem.dailyTracks);

  const mergeTracks = (src) => {
    for (const [tid, t] of Object.entries(src || {})) {
      if (!out.tracks[tid]) {
        out.tracks[tid] = { ...t };
      } else {
        out.tracks[tid].plays += Number(t.plays) || 0;
        out.tracks[tid].sec += Number(t.sec) || 0;
        if (!out.tracks[tid].cover && t.cover) out.tracks[tid].cover = t.cover;
      }
    }
  };
  mergeTracks(local.tracks);
  mergeTracks(rem.tracks);
  return out;
}

function statsTodayKey(dateObj = new Date()) {
  const y = dateObj.getFullYear();
  const m = String(dateObj.getMonth() + 1).padStart(2, "0");
  const d = String(dateObj.getDate()).padStart(2, "0");
  return `${y}-${m}-${d}`;
}

function recordListeningProgress(track, currentSec) {
  if (!track || !track.id || !Number.isFinite(currentSec)) return;
  const st = loadListeningStats();
  if (statsRuntime.lastTrackId !== track.id) {
    statsRuntime.lastTrackId = track.id;
    statsRuntime.lastPosSec = currentSec;
    statsRuntime.sessionSec = 0;
    statsRuntime.playCounted = false;
    return;
  }
  const delta = currentSec - statsRuntime.lastPosSec;
  statsRuntime.lastPosSec = currentSec;
  if (delta <= 0.05 || delta >= 3.5) return;

  const dayKey = statsTodayKey();
  st.daily[dayKey] = (st.daily[dayKey] || 0) + delta;
  st.totalSec += delta;
  statsRuntime.sessionSec += delta;

  const tid = String(track.id);
  if (!st.dailyTracks[dayKey]) st.dailyTracks[dayKey] = {};
  if (!st.dailyTracks[dayKey][tid]) st.dailyTracks[dayKey][tid] = { plays: 0, sec: 0 };
  st.dailyTracks[dayKey][tid].sec += delta;

  const rec = st.tracks[tid] || {
    id: track.id,
    title: track.title || "Без названия",
    artist: track.user?.username || "Исполнитель",
    cover: artworkUrl(track.artwork_url, track.user) || "",
    plays: 0,
    sec: 0,
    lastAt: Date.now(),
  };
  rec.title = track.title || rec.title;
  rec.artist = track.user?.username || rec.artist;
  const cov = artworkUrl(track.artwork_url, track.user);
  if (cov) rec.cover = cov;
  rec.sec += delta;
  rec.lastAt = Date.now();

  if (!statsRuntime.playCounted && statsRuntime.sessionSec >= 10) {
    statsRuntime.playCounted = true;
    rec.plays += 1;
    st.dailyTracks[dayKey][tid].plays += 1;
    st.totalPlays += 1;
  }
  st.tracks[tid] = rec;

  const now = Date.now();
  if (now - statsRuntime.lastSavedAt >= 12000) {
    statsRuntime.lastSavedAt = now;
    saveListeningStats();
    publishLocalStatsToCloud();
  }
}

function formatListeningDuration(sec) {
  const mins = Math.floor((sec || 0) / 60);
  if (mins < 1) return "0 мин";
  if (mins < 60) return `${mins} мин`;
  const h = Math.floor(mins / 60);
  const m = mins % 60;
  return m === 0 ? `${h} ч` : `${h} ч ${m} м`;
}

function ruPlaysLabel(n) {
  const m10 = n % 10;
  const m100 = n % 100;
  if (m10 === 1 && m100 !== 11) return `${n} раз`;
  if (m10 >= 2 && m10 <= 4 && !(m100 >= 12 && m100 <= 14)) return `${n} раза`;
  return `${n} раз`;
}

function ruMinutesWord(n) {
  const m10 = n % 10;
  const m100 = n % 100;
  if (m10 === 1 && m100 !== 11) return "минута";
  if (m10 >= 2 && m10 <= 4 && !(m100 >= 12 && m100 <= 14)) return "минуты";
  return "минут";
}

function computePeriodStats(period) {
  saveListeningStats();
  const st = getMergedListeningStats();
  const now = new Date();
  const weekdays = ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"];

  const dailyBars = [];
  for (let i = 6; i >= 0; i--) {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
    const k = statsTodayKey(d);
    dailyBars.push({
      key: k,
      label: weekdays[d.getDay()],
      sec: st.daily[k] || 0,
      isToday: i === 0,
    });
  }

  let totalSec = 0;
  let totalPlays = 0;
  let tracksList = [];

  if (period === "all") {
    totalSec = st.totalSec || 0;
    totalPlays = st.totalPlays || 0;
    tracksList = Object.values(st.tracks || {})
      .filter((t) => (t.plays || 0) > 0 || (t.sec || 0) >= 10)
      .map((t) => ({ ...t }));
  } else {
    const days = period === "week" ? 7 : 30;
    const agg = {};
    for (let i = 0; i < days; i++) {
      const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
      const k = statsTodayKey(d);
      totalSec += st.daily[k] || 0;
      const dayMap = st.dailyTracks?.[k];
      if (dayMap) {
        for (const [tid, entry] of Object.entries(dayMap)) {
          if (!agg[tid]) agg[tid] = { plays: 0, sec: 0 };
          agg[tid].plays += entry.plays || 0;
          agg[tid].sec += entry.sec || 0;
          totalPlays += entry.plays || 0;
        }
      }
    }
    if (Object.keys(agg).length === 0 && totalSec > 0) {
      const cutoff = Date.now() - days * 86400 * 1000;
      for (const [tid, t] of Object.entries(st.tracks || {})) {
        if ((t.lastAt || 0) >= cutoff) {
          agg[tid] = { plays: t.plays || 0, sec: t.sec || 0 };
          totalPlays += t.plays || 0;
        }
      }
    }
    for (const [tid, a] of Object.entries(agg)) {
      const meta = st.tracks?.[tid];
      if (!meta || (a.plays <= 0 && a.sec < 10)) continue;
      tracksList.push({
        id: meta.id,
        title: meta.title,
        artist: meta.artist,
        cover: meta.cover || "",
        plays: a.plays,
        sec: a.sec,
      });
    }
  }

  tracksList.sort((a, b) => (b.plays - a.plays) || (b.sec - a.sec));

  const artistMap = {};
  for (const t of tracksList) {
    if (!t.artist) continue;
    if (!artistMap[t.artist]) artistMap[t.artist] = { name: t.artist, sec: 0, plays: 0, cover: t.cover || "" };
    artistMap[t.artist].sec += t.sec || 0;
    artistMap[t.artist].plays += Math.max(1, t.plays || 0);
    if (!artistMap[t.artist].cover && t.cover) artistMap[t.artist].cover = t.cover;
  }
  const topArtists = Object.values(artistMap).sort((a, b) => b.sec - a.sec).slice(0, 4);

  return {
    period,
    totalSec,
    totalMins: Math.floor(totalSec / 60),
    totalPlays,
    uniqueTracks: tracksList.length,
    topTracks: tracksList.slice(0, 5),
    topArtists,
    dailyBars,
  };
}

function findPlayableTrackById(id) {
  const numId = Number(id);
  return (
    state.likes.find((t) => t.id === numId) ||
    state.stream.find((t) => t.id === numId) ||
    state.queue.find((t) => t.id === numId) ||
    null
  );
}

function renderStatsPage(main) {
  const period = statsRuntime.selectedPeriod || "week";
  const snap = computePeriodStats(period);
  const periodMeta = {
    week: { title: "Неделя", sub: "За последние 7 дней" },
    month: { title: "Месяц", sub: "За последние 30 дней" },
    all: { title: "Всё время", sub: "За всё время в Cloud X" },
  }[period];

  const fav = snap.topTracks[0] || null;
  let heroHtml = "";
  if (fav) {
    const canPlay = !!findPlayableTrackById(fav.id);
    heroHtml = `
      <div class="wrapped-hero">
        ${fav.cover ? `<div class="wrapped-hero-bg" style="background-image:url('${esc(fav.cover)}')"></div>` : `<div class="wrapped-hero-bg wrapped-hero-bg-fallback"></div>`}
        <div class="wrapped-hero-shade"></div>
        <div class="wrapped-hero-inner">
          <div class="wrapped-badge">#1 НА РЕПИТЕ • ${esc(periodMeta.title.toUpperCase())}</div>
          <div class="wrapped-hero-row">
            ${fav.cover ? `<img class="wrapped-hero-cover" src="${esc(fav.cover)}" alt="" />` : `<div class="wrapped-hero-cover"></div>`}
            <div class="wrapped-hero-meta">
              <div class="wrapped-hero-title">${esc(fav.title)}</div>
              <div class="wrapped-hero-artist">${esc(fav.artist)}</div>
              <div class="wrapped-hero-pills">
                <span class="wrapped-pill-strong">${esc(ruPlaysLabel(Math.max(1, fav.plays)))}</span>
                <span class="wrapped-pill-soft">${esc(formatListeningDuration(fav.sec))}</span>
              </div>
              ${canPlay ? `<button class="wrapped-play-btn" data-play-stat-id="${fav.id}">▶ Включить трек</button>` : ""}
            </div>
          </div>
        </div>
      </div>`;
  } else {
    heroHtml = `
      <div class="wrapped-empty">
        <div class="wrapped-empty-title">Твои итоги — ${esc(periodMeta.title.toLowerCase())}</div>
        <div class="wrapped-empty-sub">Включай треки в Cloud X — здесь появятся твой главный трек на репите, минуты музыки, график активности и Топ-5.</div>
      </div>`;
  }

  const maxDaySec = Math.max(60, ...snap.dailyBars.map((b) => b.sec));
  const barsHtml = snap.dailyBars
    .map((b) => {
      const mins = Math.floor(b.sec / 60);
      const pct = Math.max(8, Math.min(100, Math.round((b.sec / maxDaySec) * 100)));
      const peak = b.isToday || b.sec >= maxDaySec * 0.99;
      return `
        <div class="wrapped-bar-col">
          <div class="wrapped-bar-min">${mins > 0 ? mins : ""}</div>
          <div class="wrapped-bar-track">
            <div class="wrapped-bar-fill ${peak ? "peak" : ""}" style="height:${pct}%"></div>
          </div>
          <div class="wrapped-bar-day ${b.isToday ? "today" : ""}">${esc(b.label)}</div>
        </div>`;
    })
    .join("");

  const maxTrackScore = snap.topTracks.length
    ? Math.max(1, Math.max(1, snap.topTracks[0].plays) * 100 + snap.topTracks[0].sec)
    : 1;
  const topTracksHtml = snap.topTracks.length
    ? `
      <div class="section-header"><h2>Топ треков</h2></div>
      <div class="wrapped-top-list">
        ${snap.topTracks
          .map((t, i) => {
            const score = Math.max(1, t.plays) * 100 + t.sec;
            const pct = Math.max(12, Math.min(100, Math.round((score / maxTrackScore) * 100)));
            return `
              <div class="wrapped-top-row" data-play-stat-id="${t.id}">
                <div class="wrapped-rank ${i === 0 ? "top1" : ""}">${i + 1}</div>
                ${t.cover ? `<img class="wrapped-row-cover" src="${esc(t.cover)}" alt="" />` : `<div class="wrapped-row-cover"></div>`}
                <div class="wrapped-row-info">
                  <div class="wrapped-row-title">${esc(t.title)}</div>
                  <div class="wrapped-row-artist">${esc(t.artist)}</div>
                  <div class="wrapped-row-bar"><span style="width:${pct}%"></span></div>
                </div>
                <div class="wrapped-row-right">
                  <div class="wrapped-row-plays">×${Math.max(1, t.plays)}</div>
                  <div class="wrapped-row-time">${esc(formatListeningDuration(t.sec))}</div>
                </div>
              </div>`;
          })
          .join("")}
      </div>`
    : "";

  const topArtistsHtml = snap.topArtists.length
    ? `
      <div class="section-header"><h2>Топ артистов</h2></div>
      <div class="wrapped-artists-grid">
        ${snap.topArtists
          .map(
            (a, i) => `
              <div class="wrapped-artist-card">
                ${a.cover ? `<img class="wrapped-artist-ava" src="${esc(a.cover)}" alt="" />` : `<div class="wrapped-artist-ava"></div>`}
                <div class="wrapped-artist-meta">
                  <div class="wrapped-artist-name">#${i + 1} ${esc(a.name)}</div>
                  <div class="wrapped-artist-sub">${esc(formatListeningDuration(a.sec))} • ${esc(ruPlaysLabel(a.plays))}</div>
                </div>
              </div>`
          )
          .join("")}
      </div>`
    : "";

  main.innerHTML = `
    <div class="wrapped-header">
      <h1 class="page-title" style="margin:0">Статистика</h1>
      <div class="wrapped-header-right">
        <div class="wrapped-seg">
          <button class="wrapped-seg-btn ${period === "week" ? "active" : ""}" data-wperiod="week">Неделя</button>
          <button class="wrapped-seg-btn ${period === "month" ? "active" : ""}" data-wperiod="month">Месяц</button>
          <button class="wrapped-seg-btn ${period === "all" ? "active" : ""}" data-wperiod="all">Всё время</button>
        </div>
        <button id="btn-wrapped-reset" class="btn-secondary" style="height:34px;padding:0 13px;font-size:12.5px">Сбросить</button>
      </div>
    </div>

    ${heroHtml}

    <div class="wrapped-metrics-grid">
      <div class="wrapped-metric-big">
        <div class="wrapped-metric-kicker">${esc(periodMeta.sub.toUpperCase())}</div>
        <div class="wrapped-metric-num-row">
          <span class="wrapped-big-num">${snap.totalMins}</span>
          <span class="wrapped-big-unit">${esc(ruMinutesWord(snap.totalMins))}</span>
        </div>
        <div class="wrapped-metric-foot">${snap.totalMins >= 60 ? `Это ${esc(formatListeningDuration(snap.totalSec))} чистой музыки` : "Слушайте треки — счётчик обновляется автоматически"}</div>
      </div>
      <div class="wrapped-metric-small">
        <div class="wrapped-metric-label">Прослушиваний</div>
        <div class="wrapped-small-num">${snap.totalPlays}</div>
      </div>
      <div class="wrapped-metric-small">
        <div class="wrapped-metric-label">Разных треков</div>
        <div class="wrapped-small-num">${snap.uniqueTracks}</div>
      </div>
    </div>

    <div class="wrapped-activity-card">
      <div class="wrapped-activity-head">
        <span>Активность за 7 дней</span>
        <span class="wrapped-activity-unit">мин / день</span>
      </div>
      <div class="wrapped-bars">${barsHtml}</div>
    </div>

    ${topTracksHtml}
    ${topArtistsHtml}
  `;

  main.querySelectorAll("[data-wperiod]").forEach((btn) => {
    btn.addEventListener("click", () => {
      statsRuntime.selectedPeriod = btn.dataset.wperiod;
      renderStatsPage(main);
    });
  });

  main.querySelectorAll("[data-play-stat-id]").forEach((el) => {
    el.addEventListener("click", () => {
      const tr = findPlayableTrackById(el.dataset.playStatId);
      if (tr) playTrack(tr, [tr]);
      else showToast("Трек не найден в текущей библиотеке");
    });
  });

  document.getElementById("btn-wrapped-reset")?.addEventListener("click", () => {
    statsRuntime.store = { daily: {}, dailyTracks: {}, totalSec: 0, totalPlays: 0, tracks: {} };
    statsRuntime.remoteStore = null;
    localStorage.removeItem(statsRemoteKey());
    statsRuntime.lastTrackId = null;
    statsRuntime.sessionSec = 0;
    statsRuntime.playCounted = false;
    saveListeningStats();
    publishLocalStatsToCloud();
    renderStatsPage(main);
    showToast("Статистика прослушивания сброшена");
  });
}

function renderAccountStatsUI() {}

// =====================================================================
// Profile Editing (Avatar, Username, Full Name, City, Bio)
// =====================================================================
let pendingProfileAvatarDataUri = null;

function setupProfileEditorUI() {
  const fileIn = document.getElementById("prof-ava-file");
  fileIn?.addEventListener("change", () => {
    const file = fileIn.files?.[0];
    if (!file) return;
    const reader = new FileReader();
    reader.onload = () => {
      const img = new Image();
      img.onload = () => {
        const maxSide = 512;
        const scale = Math.min(1, maxSide / Math.max(img.width, img.height));
        const w = Math.max(1, Math.round(img.width * scale));
        const h = Math.max(1, Math.round(img.height * scale));
        const canvas = document.createElement("canvas");
        canvas.width = w;
        canvas.height = h;
        const ctx = canvas.getContext("2d");
        ctx.drawImage(img, 0, 0, w, h);
        pendingProfileAvatarDataUri = canvas.toDataURL("image/jpeg", 0.84);
        const preview = document.getElementById("prof-ava-preview");
        if (preview) preview.src = pendingProfileAvatarDataUri;
      };
      img.src = reader.result;
    };
    reader.readAsDataURL(file);
  });

  document.getElementById("btn-save-profile")?.addEventListener("click", async () => {
    const btn = document.getElementById("btn-save-profile");
    const statusEl = document.getElementById("prof-save-status");
    const username = (document.getElementById("prof-username")?.value || "").trim();
    const fullName = (document.getElementById("prof-fullname")?.value || "").trim();
    const city = (document.getElementById("prof-city")?.value || "").trim();
    const description = (document.getElementById("prof-bio")?.value || "").trim();
    if (!username) {
      if (statusEl) {
        statusEl.style.color = "#ff453a";
        statusEl.textContent = "Укажите ник.";
      }
      return;
    }
    if (btn) btn.disabled = true;
    if (statusEl) {
      statusEl.style.color = "";
      statusEl.textContent = "Сохраняем…";
    }
    try {
      const hadAvatar = !!pendingProfileAvatarDataUri;
      const updated = await invoke("sc_update_profile", {
        username,
        fullName,
        description,
        city,
        avatarDataUri: pendingProfileAvatarDataUri,
      });
      const avatarOk = updated?._avatar_updated !== false;
      state.me = updated || (await invoke("sc_get_me"));
      pendingProfileAvatarDataUri = null;
      const sideName = document.getElementById("sidebar-username");
      if (sideName && state.me?.username) sideName.textContent = state.me.username;
      const sideAva = document.getElementById("sidebar-avatar");
      if (sideAva && state.me?.avatar_url && !String(state.me.avatar_url).toLowerCase().includes("default_avatar")) {
        sideAva.innerHTML = `<img src="${esc(artworkUrl(state.me.avatar_url))}" style="width:100%;height:100%;object-fit:cover;border-radius:50%" />`;
      }
      if (hadAvatar && !avatarOk) {
        if (statusEl) {
          statusEl.style.color = "#ff9f0a";
          statusEl.textContent = "Ник сохранён, но SoundCloud не принял загрузку фото через API — смените аватар через сайт soundcloud.com.";
        }
        showToast("Ник обновлён; фото нужно загрузить через сайт SoundCloud");
      } else {
        if (statusEl) {
          statusEl.style.color = "#34c759";
          statusEl.textContent = "Профиль обновлён на SoundCloud.";
        }
        showToast("Профиль SoundCloud обновлён");
      }
    } catch (e) {
      if (statusEl) {
        statusEl.style.color = "#ff453a";
        statusEl.textContent = `Ошибка: ${String(e)}`;
      }
    } finally {
      if (btn) btn.disabled = false;
    }
  });
}

// =====================================================================
// Cloud X Direct Chat (MQTT-over-WSS retained sync: iPhone <-> Windows PC)
// =====================================================================
const chatRuntime = {
  userId: null,
  ws: null,
  connected: false,
  brokerIdx: 0,
  rxBuf: new Uint8Array(0),
  pktId: 200,
  pingTimer: null,
  reconnectTimer: null,
  subscribed: new Set(),
  pendingPublishes: [],
  conversations: [],
  messagesByRoom: {},
  typingPeers: {},
  lastTypingSent: {},
  unreadCount: 0,
  activePeer: null,
  replyTo: null,
  searchQuery: "",
  searchUsers: [],
};

function chatRoomId(a, b) {
  const lo = Math.min(Number(a), Number(b));
  const hi = Math.max(Number(a), Number(b));
  return `${lo}_${hi}`;
}

function chatCacheKey(uid) {
  return `cloudx.dm.cache.v1.${uid}`;
}

function loadChatCache(uid) {
  try {
    const raw = localStorage.getItem(chatCacheKey(uid));
    if (!raw) return;
    const obj = JSON.parse(raw);
    chatRuntime.conversations = Array.isArray(obj.conversations) ? obj.conversations : [];
    chatRuntime.messagesByRoom = obj.messagesByRoom && typeof obj.messagesByRoom === "object" ? obj.messagesByRoom : {};
  } catch {}
}

function saveChatCache() {
  if (!chatRuntime.userId) return;
  try {
    localStorage.setItem(
      chatCacheKey(chatRuntime.userId),
      JSON.stringify({
        conversations: chatRuntime.conversations,
        messagesByRoom: chatRuntime.messagesByRoom,
      })
    );
  } catch {}
}

function stopCloudXChat() {
  if (chatRuntime.pingTimer) { clearInterval(chatRuntime.pingTimer); chatRuntime.pingTimer = null; }
  if (chatRuntime.reconnectTimer) { clearTimeout(chatRuntime.reconnectTimer); chatRuntime.reconnectTimer = null; }
  if (chatRuntime.ws) { try { chatRuntime.ws.close(); } catch {} chatRuntime.ws = null; }
  chatRuntime.connected = false;
  chatRuntime.subscribed.clear();
  chatRuntime.rxBuf = new Uint8Array(0);
}

function startCloudXChat(uid) {
  const numUid = Number(uid) || null;
  if (!numUid) {
    chatRuntime.userId = null;
    stopCloudXChat();
    chatRuntime.conversations = [];
    chatRuntime.messagesByRoom = {};
    return;
  }
  if (chatRuntime.userId === numUid && chatRuntime.ws && chatRuntime.ws.readyState <= WebSocket.OPEN) {
    return;
  }
  chatRuntime.userId = numUid;
  loadChatCache(numUid);
  connectCloudXChatWS();
}

function connectCloudXChatWS() {
  stopCloudXChat();
  const uid = chatRuntime.userId;
  if (!uid) return;

  const url = CONNECT_BROKERS[chatRuntime.brokerIdx % CONNECT_BROKERS.length];
  let ws;
  try {
    ws = new WebSocket(url, "mqtt");
  } catch {
    scheduleChatReconnect();
    return;
  }
  ws.binaryType = "arraybuffer";
  chatRuntime.ws = ws;

  ws.onopen = () => {
    if (chatRuntime.ws !== ws) return;
    const cid = `cxchat_pc_${uid}_${Math.random().toString(36).slice(2, 8)}`;
    ws.send(mqttBuildConnect(cid, null, null));
  };

  ws.onmessage = (ev) => {
    if (chatRuntime.ws !== ws) return;
    if (!(ev.data instanceof ArrayBuffer)) return;
    const chunk = new Uint8Array(ev.data);
    chatRuntime.rxBuf = concatBytes(chatRuntime.rxBuf, chunk);
    const drained = mqttDrainBuffer(chatRuntime.rxBuf);
    chatRuntime.rxBuf = drained.rest;

    if (drained.isConnAck) {
      chatRuntime.connected = true;
      const topics = [
        `cloudx/dm/v1/inbox/${uid}/+`,
        `cloudx/dm/v1/room/${chatRoomId(uid, uid)}/history`,
      ];
      for (const c of chatRuntime.conversations.slice(0, 25)) {
        const rid = chatRoomId(uid, c.peer_id);
        topics.push(`cloudx/dm/v1/room/${rid}/history`);
        if (Number(c.peer_id) !== Number(uid)) {
          topics.push(`cloudx/dm/v1/room/${rid}/typing`);
        }
      }
      if (chatRuntime.activePeer) {
        const rid = chatRoomId(uid, chatRuntime.activePeer.id);
        topics.push(`cloudx/dm/v1/room/${rid}/history`);
        if (Number(chatRuntime.activePeer.id) !== Number(uid)) {
          topics.push(`cloudx/dm/v1/room/${rid}/typing`);
        }
      }
      chatSubscribeTopics(topics);
      flushChatPendingPublishes();
      updateChatStatusBadge();
    }

    for (const pub of drained.publishes) {
      handleIncomingChatPublish(pub.topic, pub.text);
    }
  };

  ws.onerror = () => {};
  ws.onclose = () => {
    if (chatRuntime.ws !== ws) return;
    chatRuntime.connected = false;
    updateChatStatusBadge();
    scheduleChatReconnect();
  };

  chatRuntime.pingTimer = setInterval(() => {
    if (chatRuntime.ws === ws && ws.readyState === WebSocket.OPEN) {
      try { ws.send(new Uint8Array([0xc0, 0x00])); } catch {}
    }
  }, 20000);
}

function scheduleChatReconnect() {
  if (!chatRuntime.userId) return;
  if (chatRuntime.reconnectTimer) clearTimeout(chatRuntime.reconnectTimer);
  chatRuntime.reconnectTimer = setTimeout(() => {
    chatRuntime.brokerIdx = (chatRuntime.brokerIdx + 1) % CONNECT_BROKERS.length;
    connectCloudXChatWS();
  }, 3200);
}

function chatSubscribeTopics(topics) {
  if (!chatRuntime.ws || !chatRuntime.connected || chatRuntime.ws.readyState !== WebSocket.OPEN) return;
  const fresh = [...new Set(topics)].filter((t) => !chatRuntime.subscribed.has(t));
  if (!fresh.length) return;
  chatRuntime.pktId = (chatRuntime.pktId + 1) & 0xffff;
  if (chatRuntime.pktId === 0) chatRuntime.pktId = 1;
  fresh.forEach((t) => chatRuntime.subscribed.add(t));
  try { chatRuntime.ws.send(mqttBuildSubscribe(chatRuntime.pktId, fresh)); } catch {}
}

function chatPublishRaw(topic, obj, retain = true) {
  const jsonStr = JSON.stringify(obj);
  if (!chatRuntime.ws || !chatRuntime.connected || chatRuntime.ws.readyState !== WebSocket.OPEN) {
    if (retain) {
      chatRuntime.pendingPublishes = chatRuntime.pendingPublishes.filter((p) => p.topic !== topic);
      chatRuntime.pendingPublishes.push({ topic, jsonStr, retain });
      if (chatRuntime.pendingPublishes.length > 20) chatRuntime.pendingPublishes.shift();
    }
    return;
  }
  try { chatRuntime.ws.send(mqttBuildPublish(topic, jsonStr, retain)); } catch {}
}

function chatPublishRetained(topic, obj) {
  chatPublishRaw(topic, obj, true);
}

function flushChatPendingPublishes() {
  if (!chatRuntime.ws || !chatRuntime.connected || chatRuntime.ws.readyState !== WebSocket.OPEN) return;
  const items = chatRuntime.pendingPublishes.splice(0);
  for (const it of items) {
    try { chatRuntime.ws.send(mqttBuildPublish(it.topic, it.jsonStr, it.retain)); } catch {}
  }
}

function updateChatSidebarBadge() {
  const btn = document.querySelector('.side-item[data-route="chat"]');
  if (!btn) return;
  let dot = btn.querySelector(".chat-side-badge");
  if (chatRuntime.unreadCount > 0 && state.currentView?.type !== "chat") {
    if (!dot) {
      dot = document.createElement("span");
      dot.className = "chat-side-badge";
      btn.appendChild(dot);
    }
    dot.textContent = chatRuntime.unreadCount > 9 ? "9+" : String(chatRuntime.unreadCount);
  } else if (dot) {
    dot.remove();
  }
}

function sendCloudXTyping(peerId) {
  const uid = Number(state.me?.id);
  if (!uid || Number(peerId) === uid) return;
  const now = Date.now();
  if (now - (chatRuntime.lastTypingSent[peerId] || 0) < 2200) return;
  chatRuntime.lastTypingSent[peerId] = now;
  const rid = chatRoomId(uid, peerId);
  chatPublishRaw(`cloudx/dm/v1/room/${rid}/typing`, { user_id: uid, ts: now }, false);
}

function updateChatThreadSubtitle() {
  const el = document.getElementById("chat-thread-sub");
  const peer = chatRuntime.activePeer;
  if (!el || !peer) return;
  const isSelf = Number(peer.id) === Number(state.me?.id);
  if (isSelf) {
    el.textContent = "Заметки • Синхронизация iPhone ↔ ПК";
    el.style.color = "";
    return;
  }
  const ts = chatRuntime.typingPeers[Number(peer.id)] || 0;
  if (Date.now() - ts < 4800) {
    el.textContent = "печатает…";
    el.style.color = "var(--accent)";
  } else {
    el.textContent = "Cloud X Чат • Синхронизация iPhone ↔ ПК";
    el.style.color = "";
  }
}

function deleteCloudXMessage(msgId, peerId) {
  const uid = Number(state.me?.id);
  if (!uid) return;
  const rid = chatRoomId(uid, peerId);
  const list = (chatRuntime.messagesByRoom[rid] || []).filter((m) => m.id !== msgId);
  chatRuntime.messagesByRoom[rid] = list;
  saveChatCache();
  chatPublishRetained(`cloudx/dm/v1/room/${rid}/history`, { room_id: rid, messages: list });
  paintChatMessages(false);
}

function clearCloudXConversation(peerId) {
  const uid = Number(state.me?.id);
  if (!uid) return;
  const rid = chatRoomId(uid, peerId);
  chatRuntime.messagesByRoom[rid] = [];
  const idx = chatRuntime.conversations.findIndex((c) => Number(c.peer_id) === Number(peerId));
  if (idx >= 0) chatRuntime.conversations[idx].last_text = "История очищена";
  saveChatCache();
  chatPublishRetained(`cloudx/dm/v1/room/${rid}/history`, { room_id: rid, messages: [] });
  paintChatConvList();
  paintChatMessages(false);
}

function upsertChatConversation(conv) {
  const idx = chatRuntime.conversations.findIndex((c) => Number(c.peer_id) === Number(conv.peer_id));
  if (idx >= 0) {
    if ((conv.last_at || "") >= (chatRuntime.conversations[idx].last_at || "")) {
      chatRuntime.conversations[idx] = conv;
    }
  } else {
    chatRuntime.conversations.push(conv);
  }
  chatRuntime.conversations.sort((a, b) => String(b.last_at || "").localeCompare(String(a.last_at || "")));
}

function handleIncomingChatPublish(topic, payloadText) {
  const uid = chatRuntime.userId;
  if (!uid) return;
  let obj;
  try { obj = JSON.parse(payloadText); } catch { return; }

  if (topic.startsWith(`cloudx/dm/v1/inbox/${uid}/`)) {
    if (obj && obj.peer_id) {
      const prev = chatRuntime.conversations.find((c) => Number(c.peer_id) === Number(obj.peer_id));
      const isNewerFromOther = Number(obj.sender_id) !== Number(uid) && (!prev || (obj.last_at || "") > (prev.last_at || ""));
      upsertChatConversation(obj);
      const rid = chatRoomId(uid, obj.peer_id);
      const subList = [`cloudx/dm/v1/room/${rid}/history`];
      if (Number(obj.peer_id) !== Number(uid)) subList.push(`cloudx/dm/v1/room/${rid}/typing`);
      chatSubscribeTopics(subList);
      saveChatCache();
      if (isNewerFromOther && state.currentView?.type !== "chat") {
        chatRuntime.unreadCount += 1;
        updateChatSidebarBadge();
      }
      if (state.currentView?.type === "chat") paintChatConvList();
    }
    return;
  }

  if (topic.startsWith("cloudx/dm/v1/room/") && topic.endsWith("/typing")) {
    const senderId = Number(obj?.user_id || 0);
    if (senderId && senderId !== Number(uid)) {
      chatRuntime.typingPeers[senderId] = Date.now();
      updateChatThreadSubtitle();
      setTimeout(() => updateChatThreadSubtitle(), 5000);
    }
    return;
  }

  if (topic.startsWith("cloudx/dm/v1/room/") && topic.endsWith("/history")) {
    const rid = obj?.room_id;
    const incoming = Array.isArray(obj?.messages) ? obj.messages : [];
    if (!rid) return;
    if (incoming.length === 0) {
      chatRuntime.messagesByRoom[rid] = [];
    } else {
      const incomingIds = new Set(incoming.map((m) => m.id));
      const newestIncomingAt = incoming.reduce((acc, m) => (String(m.sent_at || "") > acc ? String(m.sent_at || "") : acc), "");
      const byId = new Map();
      for (const m of chatRuntime.messagesByRoom[rid] || []) {
        if (incomingIds.has(m.id) || String(m.sent_at || "") > newestIncomingAt) {
          byId.set(m.id, m);
        }
      }
      for (const m of incoming) {
        const prev = byId.get(m.id);
        if (prev) {
          byId.set(m.id, { ...prev, reactions: m.reactions ?? null });
        } else {
          byId.set(m.id, m);
        }
      }
      chatRuntime.messagesByRoom[rid] = [...byId.values()]
        .sort((a, b) => String(a.sent_at || "").localeCompare(String(b.sent_at || "")))
        .slice(-60);
    }
    const selfRid = chatRoomId(uid, uid);
    const roomMsgs = chatRuntime.messagesByRoom[rid] || [];
    if (rid === selfRid && roomMsgs.length && state.me?.id) {
      const last = roomMsgs[roomMsgs.length - 1];
      const preview = last.track
        ? (last.text ? `♪ ${last.track.title}: ${last.text}` : `♪ ${last.track.title} — ${last.track.artist}`)
        : last.text;
      upsertChatConversation({
        peer_id: Number(uid),
        peer_name: state.me.full_name || state.me.username || "Избранное",
        peer_username: state.me.username || "",
        peer_avatar: state.me.avatar_url || null,
        last_text: preview,
        last_at: last.sent_at || new Date().toISOString(),
        sender_id: Number(last.sender_id || uid),
      });
      if (state.currentView?.type === "chat") paintChatConvList();
    }
    saveChatCache();
    if (state.currentView?.type === "chat" && chatRuntime.activePeer && chatRoomId(uid, chatRuntime.activePeer.id) === rid) {
      paintChatMessages(true);
    }
  }
}

function sendCloudXChatMessage(peer, text, track = null, replyTo = null) {
  const me = state.me;
  if (!me?.id || !peer?.id) {
    showToast("Сначала войдите в аккаунт SoundCloud");
    return false;
  }
  const trimmed = String(text || "").trim();
  if (!trimmed && !track) return false;

  const nowIso = new Date().toISOString();
  const rid = chatRoomId(me.id, peer.id);
  const compactTrack = track
    ? {
        id: Number(track.id),
        title: track.title || "Трек",
        artist: track.user?.username || track.artist || "",
        artist_id: Number(track.user?.id || track.artist_id || 0) || null,
        artist_avatar: track.user?.avatar_url || track.artist_avatar || null,
        artwork_url: track.artwork_url || track.user?.avatar_url || null,
        duration: Math.max(Number(track.full_duration || 0), Number(track.duration || 0)) || null,
        permalink_url: track.permalink_url || null,
      }
    : null;

  const msg = {
    id: (crypto?.randomUUID ? crypto.randomUUID() : `${Date.now()}_${Math.random().toString(36).slice(2, 9)}`),
    sender_id: Number(me.id),
    sender_name: me.full_name || me.username || "Я",
    text: trimmed,
    reply_to: replyTo || null,
    sent_at: nowIso,
    track: compactTrack,
    reactions: null,
  };

  const list = [...(chatRuntime.messagesByRoom[rid] || []), msg].slice(-60);
  chatRuntime.messagesByRoom[rid] = list;

  const preview = compactTrack
    ? (trimmed ? `♪ ${compactTrack.title}: ${trimmed}` : `♪ ${compactTrack.title} — ${compactTrack.artist}`)
    : trimmed;

  const myConv = {
    peer_id: Number(peer.id),
    peer_name: peer.full_name || peer.username || "Пользователь",
    peer_username: peer.username || "",
    peer_avatar: peer.avatar_url || null,
    last_text: preview,
    last_at: nowIso,
    sender_id: Number(me.id),
  };
  upsertChatConversation(myConv);
  saveChatCache();

  chatSubscribeTopics([`cloudx/dm/v1/room/${rid}/history`]);
  chatPublishRetained(`cloudx/dm/v1/room/${rid}/history`, { room_id: rid, messages: list });
  chatPublishRetained(`cloudx/dm/v1/inbox/${me.id}/${peer.id}`, myConv);
  if (Number(peer.id) !== Number(me.id)) {
    const peerConv = {
      peer_id: Number(me.id),
      peer_name: me.full_name || me.username || "Пользователь",
      peer_username: me.username || "",
      peer_avatar: me.avatar_url || null,
      last_text: preview,
      last_at: nowIso,
      sender_id: Number(me.id),
    };
    chatPublishRetained(`cloudx/dm/v1/inbox/${peer.id}/${me.id}`, peerConv);
  }
  return true;
}

function toggleCloudXReaction(emoji, msgId, peerId) {
  const uid = Number(state.me?.id);
  if (!uid) return;
  const rid = chatRoomId(uid, peerId);
  const list = [...(chatRuntime.messagesByRoom[rid] || [])];
  const idx = list.findIndex((m) => m.id === msgId);
  if (idx < 0) return;
  const rx = { ...(list[idx].reactions || {}) };
  const arr = Array.isArray(rx[emoji]) ? [...rx[emoji]] : [];
  const pos = arr.indexOf(uid);
  if (pos >= 0) arr.splice(pos, 1);
  else arr.push(uid);
  if (arr.length) rx[emoji] = arr;
  else delete rx[emoji];
  list[idx] = { ...list[idx], reactions: Object.keys(rx).length ? rx : null };
  chatRuntime.messagesByRoom[rid] = list;
  saveChatCache();
  chatPublishRetained(`cloudx/dm/v1/room/${rid}/history`, { room_id: rid, messages: list });
  paintChatMessages(false);
}

function updateChatStatusBadge() {
  const el = document.getElementById("chat-status-badge");
  if (!el) return;
  el.textContent = chatRuntime.connected ? "● В сети (iPhone ↔ ПК)" : "● Подключение…";
  el.style.color = chatRuntime.connected ? "#34c759" : "#ff9f0a";
}

function formatChatTimeHHMM(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleTimeString("ru-RU", { hour: "2-digit", minute: "2-digit" });
}

function formatChatDayHeader(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  const now = new Date();
  const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
  if (sameDay(d, now)) return "Сегодня";
  const yest = new Date(now);
  yest.setDate(now.getDate() - 1);
  if (sameDay(d, yest)) return "Вчера";
  return d.toLocaleDateString("ru-RU", { day: "numeric", month: "long" });
}

async function renderChatPage(main) {
  chatRuntime.unreadCount = 0;
  updateChatSidebarBadge();
  if (!state.config?.oauth_token?.trim() || !state.me?.id) {
    main.innerHTML = `
      <div class="page-head"><h1>Сообщения</h1></div>
      <div class="empty-state">
        <p>Войдите в аккаунт SoundCloud в Настройках, чтобы переписываться и отправлять треки между iPhone и ПК.</p>
        <button id="chat-open-settings" class="btn-primary" style="margin-top:12px">Открыть настройки</button>
      </div>
    `;
    document.getElementById("chat-open-settings")?.addEventListener("click", openSettingsModal);
    return;
  }

  try {
    startCloudXChat(state.me.id);
  } catch (e) {
    console.error("chat start error:", e);
  }

  main.innerHTML = `
    <div class="chat-page-head">
      <div class="chat-page-title-row">
        <h1 class="page-title" style="margin:0">Сообщения</h1>
        <span id="chat-status-badge" class="chat-status-pill"></span>
      </div>
      <button id="chat-refresh-btn" class="chat-reconnect-btn" title="Переподключить чат">
        <svg viewBox="0 0 16 16" width="13" height="13"><path d="M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 2.8v2.7h-2.7" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>
        <span>Переподключить</span>
      </button>
    </div>
    <div class="chat-shell">
      <div class="chat-sidebar">
        <div class="chat-sidebar-head">
          <input id="chat-user-search" class="text-input" type="text" placeholder="Найти друга по нику…" value="${esc(chatRuntime.searchQuery)}" />
        </div>
        <div id="chat-conv-list" class="chat-conv-list"></div>
      </div>
      <div id="chat-thread-pane" class="chat-thread">
        <div class="empty-state" style="margin:auto">Выберите диалог слева (или «Избранное» для обмена треками с iPhone) либо найдите друга по нику SoundCloud.</div>
      </div>
    </div>
  `;

  updateChatStatusBadge();
  document.getElementById("chat-refresh-btn")?.addEventListener("click", () => {
    connectCloudXChatWS();
    showToast("Переподключаем чат…");
  });

  const searchIn = document.getElementById("chat-user-search");
  let searchDebounce = null;
  searchIn?.addEventListener("input", () => {
    chatRuntime.searchQuery = searchIn.value.trim();
    clearTimeout(searchDebounce);
    if (chatRuntime.searchQuery.length < 2) {
      chatRuntime.searchUsers = [];
      paintChatConvList();
      return;
    }
    const reqQuery = chatRuntime.searchQuery;
    searchDebounce = setTimeout(async () => {
      try {
        const res = await invoke("sc_search", { query: reqQuery });
        if (chatRuntime.searchQuery !== reqQuery) return;
        const found = Array.isArray(res?.users) ? res.users : (Array.isArray(res?.artists) ? res.artists : []);
        chatRuntime.searchUsers = found.slice(0, 12);
      } catch {
        if (chatRuntime.searchQuery !== reqQuery) return;
        chatRuntime.searchUsers = [];
      }
      paintChatConvList();
    }, 300);
  });

  paintChatConvList();
  if (chatRuntime.activePeer) {
    paintChatThreadShell();
    paintChatMessages(true);
  }
}

function paintChatConvList() {
  const listEl = document.getElementById("chat-conv-list");
  if (!listEl) return;

  const myId = Number(state.me?.id);
  const items = [];

  // Поиск пользователей SoundCloud
  if (chatRuntime.searchQuery.length >= 2 && chatRuntime.searchUsers.length) {
    items.push(`<div class="side-section-label" style="padding:4px 8px">Найдено на SoundCloud</div>`);
    for (const u of chatRuntime.searchUsers) {
      const active = Number(chatRuntime.activePeer?.id) === Number(u.id) ? " active" : "";
      items.push(`
        <button class="chat-conv-item${active}" data-chat-uid="${u.id}" data-chat-src="search">
          <img class="chat-conv-ava" src="${esc(artworkUrl(u.avatar_url))}" onerror="this.style.visibility='hidden'" />
          <div class="chat-conv-meta">
            <div class="chat-conv-name">${esc(u.username || u.full_name || "Пользователь")}</div>
            <div class="chat-conv-prev">@${esc(u.username || "")} • Написать</div>
          </div>
        </button>
      `);
    }
  }

  // Избранное (Заметки — сам себе, мгновенный обмен треками между iPhone и ПК)
  if (state.me?.id) {
    const selfConv = chatRuntime.conversations.find((c) => Number(c.peer_id) === myId);
    const active = Number(chatRuntime.activePeer?.id) === myId ? " active" : "";
    items.push(`
      <button class="chat-conv-item${active}" data-chat-uid="${myId}" data-chat-src="self">
        <div class="chat-conv-ava" style="display:grid;place-items:center;background:var(--accent);color:#fff;font-weight:700;font-size:16px">★</div>
        <div class="chat-conv-meta">
          <div class="chat-conv-name">Избранное (Заметки)</div>
          <div class="chat-conv-prev">${esc(selfConv?.last_text || "Кидайте треки между iPhone и ПК")}</div>
        </div>
      </button>
    `);
  }

  // Диалоги
  const otherConvs = chatRuntime.conversations.filter((c) => Number(c.peer_id) !== myId);
  if (otherConvs.length) {
    items.push(`<div class="side-section-label" style="padding:4px 8px">Диалоги</div>`);
    for (const c of otherConvs) {
      const active = Number(chatRuntime.activePeer?.id) === Number(c.peer_id) ? " active" : "";
      items.push(`
        <button class="chat-conv-item${active}" data-chat-uid="${c.peer_id}" data-chat-src="conv">
          <img class="chat-conv-ava" src="${esc(artworkUrl(c.peer_avatar))}" onerror="this.style.visibility='hidden'" />
          <div class="chat-conv-meta">
            <div class="chat-conv-name">${esc(c.peer_name || c.peer_username || "Пользователь")}</div>
            <div class="chat-conv-prev">${esc(c.last_text || "Открыть диалог")}</div>
          </div>
        </button>
      `);
    }
  }

  // Подписки
  const seenIds = new Set([myId, ...chatRuntime.conversations.map((c) => Number(c.peer_id))]);
  const followList = (state.followings || []).filter((u) => u && !seenIds.has(Number(u.id))).slice(0, 15);
  if (followList.length) {
    items.push(`<div class="side-section-label" style="padding:4px 8px">Ваши подписки</div>`);
    for (const u of followList) {
      const active = Number(chatRuntime.activePeer?.id) === Number(u.id) ? " active" : "";
      items.push(`
        <button class="chat-conv-item${active}" data-chat-uid="${u.id}" data-chat-src="follow">
          <img class="chat-conv-ava" src="${esc(artworkUrl(u.avatar_url))}" onerror="this.style.visibility='hidden'" />
          <div class="chat-conv-meta">
            <div class="chat-conv-name">${esc(u.username || u.full_name || "Пользователь")}</div>
            <div class="chat-conv-prev">@${esc(u.username || "")}</div>
          </div>
        </button>
      `);
    }
  }

  listEl.innerHTML = items.join("");
  listEl.querySelectorAll("[data-chat-uid]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const uid = Number(btn.dataset.chatUid);
      const src = btn.dataset.chatSrc;
      let peer = null;
      if (src === "self") peer = state.me;
      else if (src === "search") peer = chatRuntime.searchUsers.find((u) => Number(u.id) === uid);
      else if (src === "follow") peer = (state.followings || []).find((u) => Number(u.id) === uid);
      else {
        const c = chatRuntime.conversations.find((x) => Number(x.peer_id) === uid);
        if (c) peer = { id: c.peer_id, username: c.peer_username || c.peer_name, full_name: c.peer_name, avatar_url: c.peer_avatar };
      }
      if (!peer) return;
      if (src === "search") {
        chatRuntime.searchQuery = "";
        chatRuntime.searchUsers = [];
        const inp = document.getElementById("chat-user-search");
        if (inp) inp.value = "";
      }
      chatRuntime.activePeer = peer;
      chatRuntime.replyTo = null;
      const rid = chatRoomId(state.me.id, peer.id);
      const subTopics = [`cloudx/dm/v1/room/${rid}/history`];
      if (Number(peer.id) !== Number(state.me.id)) subTopics.push(`cloudx/dm/v1/room/${rid}/typing`);
      chatSubscribeTopics(subTopics);
      paintChatConvList();
      paintChatThreadShell();
      paintChatMessages(true);
    });
  });
}

function paintChatThreadShell() {
  const pane = document.getElementById("chat-thread-pane");
  const peer = chatRuntime.activePeer;
  if (!pane || !peer) return;
  const isSelf = Number(peer.id) === Number(state.me?.id);
  pane.innerHTML = `
    <div class="chat-thread-head" style="justify-content:space-between">
      <div style="display:flex;align-items:center;gap:12px;min-width:0">
        ${isSelf
          ? `<div class="chat-conv-ava" style="display:grid;place-items:center;background:var(--accent);color:#fff;font-weight:700;font-size:16px">★</div>`
          : `<img class="chat-conv-ava" src="${esc(artworkUrl(peer.avatar_url))}" onerror="this.style.visibility='hidden'" />`}
        <div style="min-width:0">
          <div class="chat-conv-name" style="font-size:15px">${esc(isSelf ? "Избранное (Заметки)" : (peer.full_name || peer.username || "Пользователь"))}</div>
          <div id="chat-thread-sub" class="chat-conv-prev">${isSelf ? "Заметки • Синхронизация iPhone ↔ ПК" : "Cloud X Чат • Синхронизация iPhone ↔ ПК"}</div>
        </div>
      </div>
      <button id="chat-clear-btn" class="chat-reconnect-btn" title="Очистить историю переписки">Очистить</button>
    </div>
    <div id="chat-messages-box" class="chat-messages"></div>
    <div id="chat-reply-bar" class="hidden" style="display:flex;align-items:center;justify-content:space-between;padding:6px 14px;border-top:1px solid var(--border);background:var(--bg-elevated);font-size:12px">
      <span id="chat-reply-text" style="color:var(--text-secondary);white-space:nowrap;overflow:hidden;text-overflow:ellipsis"></span>
      <button id="chat-reply-clear" class="icon-btn-sm">✕</button>
    </div>
    <div class="chat-composer">
      <button id="chat-attach-current" class="chat-attach-btn" title="Прикрепить трек (Сейчас играет / Любимые / Поиск)">♪</button>
      <input id="chat-msg-input" class="text-input" type="text" placeholder="Написать сообщение…" autocomplete="off" />
      <button id="chat-send-btn" class="btn-primary">Отправить</button>
    </div>
  `;

  updateChatThreadSubtitle();
  document.getElementById("chat-clear-btn")?.addEventListener("click", () => {
    clearCloudXConversation(peer.id);
    showToast("История диалога очищена");
  });

  document.getElementById("chat-reply-clear")?.addEventListener("click", () => {
    chatRuntime.replyTo = null;
    updateChatReplyBar();
  });

  const input = document.getElementById("chat-msg-input");
  const doSend = (track = null) => {
    const txt = (input?.value || "").trim();
    if (!txt && !track) return;
    if (sendCloudXChatMessage(chatRuntime.activePeer, txt, track, chatRuntime.replyTo)) {
      if (input) input.value = "";
      chatRuntime.replyTo = null;
      updateChatReplyBar();
      paintChatConvList();
      paintChatMessages(true);
    }
  };

  document.getElementById("chat-send-btn")?.addEventListener("click", () => doSend(null));
  input?.addEventListener("input", () => {
    if (input.value.trim() && !isSelf) sendCloudXTyping(peer.id);
  });
  input?.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && !e.shiftKey) {
      e.preventDefault();
      doSend(null);
    }
  });
  document.getElementById("chat-attach-current")?.addEventListener("click", () => {
    openChatPickTrackModal((chosenTrack) => doSend(chosenTrack));
  });
}

function updateChatReplyBar() {
  const bar = document.getElementById("chat-reply-bar");
  const txt = document.getElementById("chat-reply-text");
  if (!bar || !txt) return;
  if (chatRuntime.replyTo) {
    bar.classList.remove("hidden");
    txt.textContent = `Ответ на: ${chatRuntime.replyTo}`;
  } else {
    bar.classList.add("hidden");
  }
}

function paintChatMessages(scrollBottom) {
  const box = document.getElementById("chat-messages-box");
  const peer = chatRuntime.activePeer;
  if (!box || !peer || !state.me?.id) return;
  const rid = chatRoomId(state.me.id, peer.id);
  const msgs = chatRuntime.messagesByRoom[rid] || [];

  if (!msgs.length) {
    box.innerHTML = `<div class="field-hint" style="margin:auto">Сообщений пока нет — напишите привет или отправьте текущий трек кнопкой ♪.</div>`;
    return;
  }

  let prevDay = "";
  const rowsHtml = msgs.map((m) => {
    const dayLabel = formatChatDayHeader(m.sent_at);
    let daySepHtml = "";
    if (dayLabel && dayLabel !== prevDay) {
      prevDay = dayLabel;
      daySepHtml = `<div class="chat-day-sep"><span>${esc(dayLabel)}</span></div>`;
    }
    const isMine = Number(m.sender_id) === Number(state.me.id);
    const hhmm = formatChatTimeHHMM(m.sent_at);
    let cardHtml = "";
    if (m.track) {
      const tr = m.track;
      const isPlayingThis = Number(state.currentTrack?.id) === Number(tr.id) && !audio.paused;
      const isLiked = state.likedIds.has(Number(tr.id));
      cardHtml = `
        <div class="chat-track-card">
          <button class="chat-track-play" data-chat-play-mid="${esc(m.id)}" title="Воспроизвести">
            <img src="${esc(artworkUrl(tr.artwork_url))}" onerror="this.style.visibility='hidden'" />
            <span class="chat-track-play-overlay">${isPlayingThis ? "❚❚" : "▶"}</span>
          </button>
          <div class="chat-track-meta">
            <div class="chat-track-title">${esc(tr.title || "Трек")}</div>
            <div class="chat-track-artist">${esc(tr.artist || "")}</div>
            <div class="chat-track-dur">${formatSec((tr.duration || 0) / 1000)}</div>
          </div>
          <button class="icon-btn-sm" data-chat-queue-mid="${esc(m.id)}" title="В очередь">+</button>
          <button class="icon-btn-sm" data-chat-like-mid="${esc(m.id)}" style="color:${isLiked ? "var(--accent)" : "var(--text-secondary)"}" title="Лайк">${isLiked ? "♥" : "♡"}</button>
        </div>
      `;
    }

    const replyHtml = m.reply_to
      ? `<div style="font-size:11.5px;opacity:0.78;border-left:2px solid currentColor;padding-left:6px;margin-bottom:4px">${esc(m.reply_to)}</div>`
      : "";
    const bubbleHtml = (m.text || m.reply_to)
      ? `<div class="chat-bubble">${replyHtml}<div>${esc(m.text || "")}</div><div style="font-size:10px;opacity:0.68;text-align:right;margin-top:3px">${esc(hhmm)}</div></div>`
      : (hhmm ? `<div style="font-size:10.5px;color:var(--text-secondary)">${esc(hhmm)}</div>` : "");

    const rxEntries = Object.entries(m.reactions || {}).filter(([, arr]) => Array.isArray(arr) && arr.length);
    const rxHtml = rxEntries.length
      ? `<div style="display:flex;gap:4px;flex-wrap:wrap">${rxEntries.map(([em, arr]) => `<button class="btn-secondary" style="padding:2px 7px;font-size:12px;border-radius:999px" data-rx-mid="${esc(m.id)}" data-rx-em="${esc(em)}">${em}${arr.length > 1 ? " " + arr.length : ""}</button>`).join("")}</div>`
      : "";

    const quickTools = `<div class="chat-msg-tools">
      <button class="icon-btn-sm" style="width:22px;height:22px;font-size:11px" data-reply-mid="${esc(m.id)}" title="Ответить">↩</button>
      ${m.text ? `<button class="icon-btn-sm" style="width:22px;height:22px;font-size:11px" data-copy-mid="${esc(m.id)}" title="Копировать">⧉</button>` : ""}
      ${["🔥", "❤️", "👍", "😭", "💀"].map((em) => `<button class="icon-btn-sm" style="width:22px;height:22px;font-size:11px" data-rx-mid="${esc(m.id)}" data-rx-em="${em}">${em}</button>`).join("")}
      ${isMine ? `<button class="icon-btn-sm" style="width:22px;height:22px;font-size:11px;color:#ff453a" data-del-mid="${esc(m.id)}" title="Удалить">✕</button>` : ""}
    </div>`;

    return `${daySepHtml}<div class="chat-msg-row${isMine ? " mine" : ""}">${cardHtml}${bubbleHtml}${rxHtml}${quickTools}</div>`;
  });

  box.innerHTML = rowsHtml.join("");

  box.querySelectorAll("[data-chat-play-mid]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const m = msgs.find((x) => x.id === btn.dataset.chatPlayMid);
      if (!m?.track) return;
      if (Number(state.currentTrack?.id) === Number(m.track.id)) {
        togglePlayPause();
        setTimeout(() => paintChatMessages(false), 150);
        return;
      }
      let fullTr = null;
      if (m.track.permalink_url) {
        try {
          const r = await invoke("sc_resolve_url", { url: m.track.permalink_url });
          if (r?.id) fullTr = r;
        } catch {}
      }
      if (!fullTr) {
        fullTr = {
          id: m.track.id,
          title: m.track.title,
          duration: m.track.duration || 0,
          artwork_url: m.track.artwork_url,
          permalink_url: m.track.permalink_url,
          user: { id: m.track.artist_id || 0, username: m.track.artist, avatar_url: m.track.artist_avatar || null },
        };
      }
      playTrack(fullTr, [fullTr]);
      setTimeout(() => paintChatMessages(false), 200);
    });
  });

  box.querySelectorAll("[data-chat-queue-mid]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const m = msgs.find((x) => x.id === btn.dataset.chatQueueMid);
      if (!m?.track) return;
      let fullTr = null;
      if (m.track.permalink_url) {
        try {
          const r = await invoke("sc_resolve_url", { url: m.track.permalink_url });
          if (r?.id) fullTr = r;
        } catch {}
      }
      if (!fullTr) {
        fullTr = {
          id: m.track.id,
          title: m.track.title,
          duration: m.track.duration || 0,
          artwork_url: m.track.artwork_url,
          permalink_url: m.track.permalink_url,
          user: { id: m.track.artist_id || 0, username: m.track.artist, avatar_url: m.track.artist_avatar || null },
        };
      }
      state.queue.splice(state.queueIndex + 1, 0, fullTr);
      showToast(`Добавлено в очередь: ${fullTr.title}`);
    });
  });

  box.querySelectorAll("[data-chat-like-mid]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const m = msgs.find((x) => x.id === btn.dataset.chatLikeMid);
      if (!m?.track?.id) return;
      const tid = Number(m.track.id);
      const willLike = !state.likedIds.has(tid);
      try {
        await invoke("sc_toggle_like", { trackId: tid, like: willLike });
        if (willLike) state.likedIds.add(tid);
        else state.likedIds.delete(tid);
        showToast(willLike ? "Добавлено в любимые" : "Удалено из любимых");
        paintChatMessages(false);
      } catch (e) {
        showToast(String(e));
      }
    });
  });

  box.querySelectorAll("[data-rx-mid]").forEach((btn) => {
    btn.addEventListener("click", () => {
      toggleCloudXReaction(btn.dataset.rxEm, btn.dataset.rxMid, peer.id);
    });
  });

  box.querySelectorAll("[data-reply-mid]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const m = msgs.find((x) => x.id === btn.dataset.replyMid);
      if (!m) return;
      chatRuntime.replyTo = (m.track ? `♪ ${m.track.title}` : (m.text || "")).slice(0, 64);
      updateChatReplyBar();
      document.getElementById("chat-msg-input")?.focus();
    });
  });

  box.querySelectorAll("[data-copy-mid]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const m = msgs.find((x) => x.id === btn.dataset.copyMid);
      if (!m?.text) return;
      navigator.clipboard?.writeText(m.text).catch(() => {});
      showToast("Текст скопирован");
    });
  });

  box.querySelectorAll("[data-del-mid]").forEach((btn) => {
    btn.addEventListener("click", () => {
      deleteCloudXMessage(btn.dataset.delMid, peer.id);
    });
  });

  if (scrollBottom) box.scrollTop = box.scrollHeight;
}

function openChatPickTrackModal(onPick) {
  const modal = document.getElementById("modal-chat-pick-track");
  const body = document.getElementById("chat-pick-track-body");
  if (!modal || !body) return;
  modal.classList.add("open");

  let searchResults = [];
  let query = "";
  let debounce = null;

  const paintList = () => {
    const listEl = document.getElementById("chat-pick-track-list");
    if (!listEl) return;
    const rows = [];
    if (state.currentTrack && !query) {
      rows.push(`<div class="side-section-label" style="padding:4px 2px">Сейчас играет</div>`);
      rows.push(renderPickTrackRow(state.currentTrack, "cur"));
    }
    if (query.length >= 2 && searchResults.length) {
      rows.push(`<div class="side-section-label" style="padding:4px 2px">Результаты поиска</div>`);
      for (const t of searchResults) rows.push(renderPickTrackRow(t, "search"));
    }
    const qLow = query.toLowerCase();
    const likes = (state.likes || []).filter((t) =>
      !qLow || (t.title || "").toLowerCase().includes(qLow) || (t.user?.username || "").toLowerCase().includes(qLow)
    ).slice(0, 30);
    if (likes.length) {
      rows.push(`<div class="side-section-label" style="padding:4px 2px">Любимые треки</div>`);
      for (const t of likes) rows.push(renderPickTrackRow(t, "like"));
    }
    listEl.innerHTML = rows.length ? rows.join("") : `<div class="field-hint">Ничего не найдено</div>`;
    listEl.querySelectorAll("[data-pick-tid]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const tid = Number(btn.dataset.pickTid);
        const src = btn.dataset.pickSrc;
        let tr = null;
        if (src === "cur") tr = state.currentTrack;
        else if (src === "search") tr = searchResults.find((x) => Number(x.id) === tid);
        else tr = (state.likes || []).find((x) => Number(x.id) === tid);
        if (!tr) return;
        modal.classList.remove("open");
        onPick(tr);
      });
    });
  };

  const renderPickTrackRow = (t, src) => `
    <div class="share-chat-contact-row">
      <div class="share-chat-contact-left">
        <img class="chat-conv-ava" style="width:36px;height:36px;border-radius:8px" src="${esc(artworkUrl(t.artwork_url || t.user?.avatar_url))}" onerror="this.style.visibility='hidden'" />
        <div style="min-width:0">
          <div class="chat-conv-name">${esc(t.title || "Трек")}</div>
          <div class="chat-conv-prev">${esc(t.user?.username || "")} • ${formatSec((t.full_duration || t.duration || 0) / 1000)}</div>
        </div>
      </div>
      <button class="btn-primary" style="padding:6px 12px;font-size:12.5px" data-pick-tid="${t.id}" data-pick-src="${src}">Отправить</button>
    </div>
  `;

  body.innerHTML = `
    <input id="chat-pick-track-input" class="text-input" type="text" placeholder="Поиск трека по названию или артисту…" autocomplete="off" style="margin-bottom:10px" />
    <div id="chat-pick-track-list" style="max-height:360px;overflow-y:auto"></div>
  `;
  paintList();

  const inp = document.getElementById("chat-pick-track-input");
  inp?.focus();
  inp?.addEventListener("input", () => {
    query = inp.value.trim();
    clearTimeout(debounce);
    if (query.length < 2) {
      searchResults = [];
      paintList();
      return;
    }
    const reqQ = query;
    debounce = setTimeout(async () => {
      try {
        const res = await invoke("sc_search", { query: reqQ });
        if (query !== reqQ) return;
        searchResults = Array.isArray(res?.tracks) ? res.tracks.slice(0, 15) : [];
      } catch {
        if (query !== reqQ) return;
        searchResults = [];
      }
      paintList();
    }, 300);
  });
}

async function openShareTrackToChatModal(track) {
  const modal = document.getElementById("modal-share-chat");
  const body = document.getElementById("share-chat-body");
  if (!modal || !body || !track) return;
  if (!state.config?.oauth_token?.trim() || !state.me?.id) {
    showToast("Сначала войдите в SoundCloud в Настройках");
    return;
  }

  try {
    startCloudXChat(state.me.id);
  } catch (e) {
    console.error("chat start error:", e);
  }
  modal.classList.add("open");

  const seen = new Set();
  const contacts = [];
  if (state.me?.id) { seen.add(Number(state.me.id)); contacts.push(state.me); }
  for (const c of chatRuntime.conversations) {
    if (c.peer_id && !seen.has(Number(c.peer_id))) {
      seen.add(Number(c.peer_id));
      contacts.push({ id: c.peer_id, username: c.peer_username || c.peer_name, full_name: c.peer_name, avatar_url: c.peer_avatar });
    }
  }
  for (const f of state.followings || []) {
    if (f && !seen.has(Number(f.id))) { seen.add(Number(f.id)); contacts.push(f); }
  }

  body.innerHTML = `
    <div style="display:flex;align-items:center;gap:12px;margin-bottom:12px">
      <img src="${esc(artworkUrl(track.artwork_url, track.user))}" style="width:46px;height:46px;border-radius:8px;object-fit:cover;background:var(--surface-hover)" />
      <div style="min-width:0">
        <div style="font-size:14px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${esc(track.title || "Трек")}</div>
        <div style="font-size:12px;color:var(--text-secondary)">${esc(track.user?.username || "")}</div>
      </div>
    </div>
    <input id="share-chat-comment" class="text-input" type="text" placeholder="Комментарий (необязательно)…" style="margin-bottom:10px" />
    <input id="share-chat-search" class="text-input" type="text" placeholder="Поиск друга по нику…" style="margin-bottom:10px" />
    <div id="share-chat-list" style="max-height:280px;overflow-y:auto"></div>
  `;

  const paintList = (users) => {
    const listEl = document.getElementById("share-chat-list");
    if (!listEl) return;
    if (!users.length) {
      listEl.innerHTML = `<div class="field-hint">Нет контактов — введите ник друга выше.</div>`;
      return;
    }
    listEl.innerHTML = users.slice(0, 20).map((u) => {
      const isSelf = Number(u.id) === Number(state.me?.id);
      return `
      <div class="share-chat-contact-row">
        <div class="share-chat-contact-left">
          ${isSelf
            ? `<div class="chat-conv-ava" style="width:34px;height:34px;display:grid;place-items:center;background:var(--accent);color:#fff;font-weight:700">★</div>`
            : `<img class="chat-conv-ava" style="width:34px;height:34px" src="${esc(artworkUrl(u.avatar_url))}" onerror="this.style.visibility='hidden'" />`}
          <div style="min-width:0">
            <div style="font-size:13.5px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${esc(isSelf ? "Избранное (Заметки)" : (u.username || u.full_name || "Пользователь"))}</div>
            <div style="font-size:11.5px;color:var(--text-secondary)">${isSelf ? "На iPhone и ПК" : "@" + esc(u.username || "")}</div>
          </div>
        </div>
        <button class="btn-primary" style="padding:6px 12px;font-size:12.5px" data-send-peer="${u.id}">Отправить</button>
      </div>`;
    }).join("");

    listEl.querySelectorAll("[data-send-peer]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const peerId = Number(btn.dataset.sendPeer);
        const peer = users.find((x) => Number(x.id) === peerId);
        if (!peer) return;
        const comment = (document.getElementById("share-chat-comment")?.value || "").trim();
        if (sendCloudXChatMessage(peer, comment, track, null)) {
          btn.disabled = true;
          btn.textContent = "Отправлено";
          showToast("Трек отправлен в чат");
        }
      });
    });
  };

  paintList(contacts);
  const sIn = document.getElementById("share-chat-search");
  let sTimer = null;
  sIn?.addEventListener("input", () => {
    const q = sIn.value.trim();
    clearTimeout(sTimer);
    if (q.length < 2) { paintList(contacts); return; }
    sTimer = setTimeout(async () => {
      try {
        const res = await invoke("sc_search", { query: q });
        const found = Array.isArray(res?.users) ? res.users : (Array.isArray(res?.artists) ? res.artists : []);
        paintList(found);
      } catch {
        paintList(contacts);
      }
    }, 300);
  });
}

function buildEqUI() {
  const box = document.getElementById("eq-bands");
  box.innerHTML = EQ_LABELS.map((lbl, i) => `
    <div class="eq-band">
      <span class="eq-band-db" id="eq-db-${i}">0 дБ</span>
      <input type="range" min="-12" max="12" step="0.5" value="0" data-band="${i}" />
      <span class="eq-band-hz">${lbl}</span>
    </div>`).join("");

  box.querySelectorAll("input[data-band]").forEach((inp) => {
    inp.addEventListener("input", () => {
      const i = Number(inp.dataset.band);
      const val = Number(inp.value);
      state.config.eq_gains[i] = val;
      document.getElementById(`eq-db-${i}`).textContent = `${val > 0 ? "+" : ""}${val} дБ`;
      applyAudioSettings();
    });
    inp.addEventListener("change", () => invoke("save_config", { cfg: state.config }).catch(() => {}));
  });
}

function syncEqUI() {
  document.getElementById("eq-enabled").checked = !!state.config.eq_enabled;
  document.getElementById("eq-preamp").value = state.config.preamp_db || 0;
  document.getElementById("eq-preamp-val").textContent = `+${Number(state.config.preamp_db || 0).toFixed(1)} дБ`;
  document.getElementById("eq-pitch").checked = !!state.config.pitch_shift;
  (state.config.eq_gains || [0, 0, 0, 0, 0, 0]).forEach((v, i) => {
    const inp = document.querySelector(`input[data-band="${i}"]`);
    if (inp) inp.value = v;
    const lbl = document.getElementById(`eq-db-${i}`);
    if (lbl) lbl.textContent = `${v > 0 ? "+" : ""}${v} дБ`;
  });
}

// Events Wiring
async function init() {
  buildEqUI();
  state.config = await invoke("get_config");
  state.proxyPort = await invoke("get_proxy_port");
  applyTheme();
  applyAudioSettings();
  document.getElementById("volume-fill").style.transform = `scaleX(${state.config.volume ?? 0.85})`;

  // Window controls & native titlebar dragging (isolated from control buttons — zero stolen clicks!)
  const bindWinBtn = (id, fn) => {
    const el = document.getElementById(id);
    if (!el) return;
    el.addEventListener("mousedown", (e) => e.stopPropagation());
    el.addEventListener("dblclick", (e) => e.stopPropagation());
    el.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      fn();
    });
  };
  bindWinBtn("win-min", () => invoke("win_minimize").catch(() => {}));
  bindWinBtn("win-max", () => invoke("win_toggle_maximize").catch(() => {}));
  bindWinBtn("win-close", () => invoke("win_close").catch(() => {}));
  bindWinBtn("btn-refresh", () => bootstrapData());

  const bindDragRegion = (el) => {
    if (!el) return;
    el.addEventListener("mousedown", (e) => {
      if (e.button !== 0 || e.target.closest("button, input, select, .titlebar-controls")) return;
      if (e.detail === 2) {
        invoke("win_toggle_maximize").catch(() => {});
      } else {
        invoke("win_start_drag").catch(() => {});
      }
    });
  };
  bindDragRegion(document.querySelector(".titlebar-drag"));
  bindDragRegion(document.querySelector(".titlebar-brand"));
  bindDragRegion(document.getElementById("np-drag-bar"));

  // History
  document.getElementById("btn-back").addEventListener("click", () => {
    if (state.historyIndex > 0) {
      state.historyIndex--;
      navigate(state.history[state.historyIndex], false);
    }
  });
  document.getElementById("btn-forward").addEventListener("click", () => {
    if (state.historyIndex < state.history.length - 1) {
      state.historyIndex++;
      navigate(state.history[state.historyIndex], false);
    }
  });

  // Sidebar collapse / expand toggle
  const sidebarEl = document.querySelector(".sidebar");
  const toggleSidebarBtn = document.getElementById("btn-toggle-sidebar");
  const applySidebarCollapsed = (collapsed) => {
    sidebarEl?.classList.toggle("collapsed", collapsed);
    toggleSidebarBtn?.classList.toggle("active", collapsed);
    try { localStorage.setItem("cloudx_sidebar_collapsed", collapsed ? "1" : "0"); } catch {}
  };
  if (localStorage.getItem("cloudx_sidebar_collapsed") === "1") {
    applySidebarCollapsed(true);
  }
  toggleSidebarBtn?.addEventListener("click", () => {
    applySidebarCollapsed(!sidebarEl?.classList.contains("collapsed"));
  });
  document.querySelector(".sidebar-search")?.addEventListener("click", () => {
    if (sidebarEl?.classList.contains("collapsed")) {
      applySidebarCollapsed(false);
      setTimeout(() => document.getElementById("sidebar-search-input")?.focus(), 180);
    }
  });

  // Sidebar routes
  document.querySelectorAll(".side-item[data-route]").forEach((b) => {
    b.addEventListener("click", () => navigate({ type: b.dataset.route }));
  });

  // Search
  let searchTimer = null;
  document.getElementById("sidebar-search-input").addEventListener("input", (e) => {
    const q = e.target.value.trim();
    clearTimeout(searchTimer);
    if (!q) return;
    searchTimer = setTimeout(() => navigate({ type: "search", query: q }), 340);
  });

  // Player controls
  document.getElementById("btn-play").addEventListener("click", togglePlayPause);
  document.getElementById("btn-mute")?.addEventListener("click", toggleMuteVolume);
  document.getElementById("btn-next").addEventListener("click", playNext);
  document.getElementById("btn-prev").addEventListener("click", playPrev);
  document.getElementById("np-play").addEventListener("click", togglePlayPause);
  document.getElementById("np-next").addEventListener("click", playNext);
  document.getElementById("np-prev").addEventListener("click", playPrev);
  document.getElementById("btn-shuffle").addEventListener("click", (e) => {
    state.shuffle = !state.shuffle;
    e.currentTarget.classList.toggle("active", state.shuffle);
  });
  document.getElementById("btn-repeat").addEventListener("click", (e) => {
    state.repeat = state.repeat === "off" ? "all" : state.repeat === "all" ? "one" : "off";
    e.currentTarget.classList.toggle("active", state.repeat !== "off");
    showToast(state.repeat === "one" ? "Повтор одного трека" : state.repeat === "all" ? "Повтор очереди" : "Повтор выключен");
  });

  document.getElementById("btn-like").addEventListener("click", async () => {
    if (!state.currentTrack) return;
    const id = state.currentTrack.id;
    const willLike = !state.likedIds.has(id);
    try {
      await invoke("sc_toggle_like", { trackId: id, like: willLike });
      if (willLike) state.likedIds.add(id);
      else state.likedIds.delete(id);
      updatePlayerUI();
      broadcastMiniState();
      showToast(willLike ? "Добавлено в любимые" : "Удалено из любимых");
    } catch (err) {
      showToast(String(err));
    }
  });

  // Clickable title (→ album/single) & artist (→ artist profile)
  const openTrackRelease = () => {
    if (!state.currentTrack) return;
    document.getElementById("now-playing-overlay").classList.remove("open");
    navigate({ type: "release", single: state.currentTrack, resolveParent: true });
  };
  const openTrackArtist = () => {
    if (!state.currentTrack?.user) return;
    document.getElementById("now-playing-overlay").classList.remove("open");
    navigate({ type: "artist", artist: state.currentTrack.user });
  };
  document.getElementById("player-title").addEventListener("click", openTrackRelease);
  document.getElementById("player-artist").addEventListener("click", openTrackArtist);
  document.getElementById("np-title").addEventListener("click", openTrackRelease);
  document.getElementById("np-artist").addEventListener("click", openTrackArtist);

  // Fullscreen Now Playing (smooth morph)
  document.getElementById("player-cover-btn").addEventListener("click", () => {
    if (!state.currentTrack) return;
    renderNowPlayingLyrics();
    document.getElementById("now-playing-overlay").classList.add("open");
  });
  document.getElementById("np-close").addEventListener("click", () => {
    document.getElementById("now-playing-overlay").classList.remove("open");
  });

  // Right panel
  document.getElementById("btn-lyrics").addEventListener("click", () => {
    state.rightPanel = state.rightPanel === "lyrics" ? null : "lyrics";
    renderRightPanel();
  });
  document.getElementById("btn-queue").addEventListener("click", () => {
    state.rightPanel = state.rightPanel === "queue" ? null : "queue";
    renderRightPanel();
  });
  document.getElementById("rp-tab-lyrics").addEventListener("click", () => {
    state.rightPanel = "lyrics";
    renderRightPanel();
  });
  document.getElementById("rp-tab-queue").addEventListener("click", () => {
    state.rightPanel = "queue";
    renderRightPanel();
  });
  document.getElementById("rp-close").addEventListener("click", () => {
    state.rightPanel = null;
    renderRightPanel();
  });

  // Speed popover
  const speedMenu = document.getElementById("speed-menu");
  document.getElementById("btn-speed").addEventListener("click", (e) => {
    e.stopPropagation();
    speedMenu.classList.toggle("hidden");
    speedMenu.querySelectorAll("button").forEach((b) => {
      b.classList.toggle("active", Math.abs(Number(b.dataset.speed) - (state.config.speed || 1)) < 0.01);
    });
  });
  speedMenu.querySelectorAll("button").forEach((b) => {
    b.addEventListener("click", () => {
      state.config.speed = Number(b.dataset.speed);
      applyAudioSettings();
      invoke("save_config", { cfg: state.config }).catch(() => {});
      speedMenu.classList.add("hidden");
    });
  });
  document.addEventListener("click", () => speedMenu.classList.add("hidden"));

  // Modals & Taskbar Mini-Player
  document.getElementById("btn-sources").addEventListener("click", () => {
    if (!state.currentTrack) return;
    openAudioSourcePicker(state.currentTrack);
  });

  document.getElementById("btn-taskbar-mini").addEventListener("click", async (e) => {
    const btn = e.currentTarget;
    try {
      broadcastMiniState();
      const visible = await invoke("toggle_taskbar_mini", { show: null });
      state.taskbarMiniOpen = !!visible;
      btn.classList.toggle("active", state.taskbarMiniOpen);
      if (state.taskbarMiniOpen) {
        broadcastMiniState();
        showToast("Мини-плеер закреплён в панели задач");
      } else {
        showToast("Мини-плеер скрыт");
      }
    } catch (err) {
      showToast(String(err));
    }
  });

  // Обработка команд от мини-плеера панели задач через Rust-мост (мгновенно даже в свёрнутом окне)
  let drainingMini = false;
  let drainPending = false;
  async function drainMiniCommands() {
    if (drainingMini) {
      drainPending = true;
      return;
    }
    drainingMini = true;
    try {
      do {
        drainPending = false;
        const cmds = await invoke("poll_mini_cmds");
        for (const p of cmds || []) {
          if (p.cmd === "toggle") togglePlayPause();
          else if (p.cmd === "next") playNext();
          else if (p.cmd === "prev") playPrev();
          else if (p.cmd === "like") document.getElementById("btn-like").click();
          else if (p.cmd === "seek" && Number.isFinite(p.fraction)) seekToFraction(p.fraction);
          else if (p.cmd === "volume_live" && Number.isFinite(p.fraction)) setAppVolume(p.fraction, false);
          else if (p.cmd === "volume" && Number.isFinite(p.fraction)) setAppVolume(p.fraction, true);
          else if (p.cmd === "closed") {
            state.taskbarMiniOpen = false;
            document.getElementById("btn-taskbar-mini").classList.remove("active");
          }
        }
      } while (drainPending);
    } catch {} finally {
      drainingMini = false;
    }
  }
  window.__drainMiniCmds = drainMiniCommands;
  setInterval(() => {
    if (state.taskbarMiniOpen) drainMiniCommands();
  }, 200);

  document.getElementById("btn-open-settings").addEventListener("click", openSettingsModal);
  document.getElementById("btn-eq").addEventListener("click", () => {
    syncEqUI();
    document.getElementById("modal-eq").classList.add("open");
  });
  document.querySelectorAll(".modal-close").forEach((b) => {
    b.addEventListener("click", () => document.getElementById(b.dataset.close).classList.remove("open"));
  });

  // Swatches
  document.querySelectorAll(".swatch").forEach((sw) => {
    sw.addEventListener("click", () => {
      document.getElementById("cfg-accent").value = sw.dataset.color;
    });
  });

  // Save settings
  document.getElementById("btn-save-settings").addEventListener("click", async () => {
    const nextCfg = {
      ...state.config,
      proxy_enabled: document.getElementById("cfg-proxy-enabled").checked,
      proxy_type: document.getElementById("cfg-proxy-type").value,
      proxy_host: document.getElementById("cfg-proxy-host").value.trim(),
      proxy_port: Number(document.getElementById("cfg-proxy-port").value) || 10808,
      proxy_username: document.getElementById("cfg-proxy-user").value.trim(),
      proxy_password: document.getElementById("cfg-proxy-pass").value,
      theme: document.getElementById("cfg-theme").value,
      accent_color: document.getElementById("cfg-accent").value,
      close_to_tray: document.getElementById("cfg-close-to-tray").checked,
      discord_rpc_enabled: document.getElementById("cfg-discord-rpc").checked,
      restore_taskbar_mini: document.getElementById("cfg-restore-mini").checked,
    };
    try {
      state.config = await invoke("save_config", { cfg: nextCfg });
      applyTheme();
      syncDiscordPresence(true);
      document.getElementById("modal-settings").classList.remove("open");
      showToast("Настройки сохранены");
      refreshConnectSubsystem();
      bootstrapData();
    } catch (err) {
      showToast(String(err));
    }
  });

  // Ping
  document.getElementById("btn-test-ping").addEventListener("click", async () => {
    const statusEl = document.getElementById("ping-status");
    statusEl.textContent = "Проверяем…";
    statusEl.style.color = "";
    const tempCfg = {
      ...state.config,
      proxy_enabled: document.getElementById("cfg-proxy-enabled").checked,
      proxy_type: document.getElementById("cfg-proxy-type").value,
      proxy_host: document.getElementById("cfg-proxy-host").value.trim(),
      proxy_port: Number(document.getElementById("cfg-proxy-port").value) || 10808,
      proxy_username: document.getElementById("cfg-proxy-user").value.trim(),
      proxy_password: document.getElementById("cfg-proxy-pass").value,
    };
    const res = await invoke("check_ping", { cfg: tempCfg });
    statusEl.textContent = res.message;
    statusEl.style.color = res.ok ? "#30D158" : "#FF453A";
  });

  // EQ events
  document.getElementById("eq-enabled").addEventListener("change", (e) => {
    state.config.eq_enabled = e.target.checked;
    applyAudioSettings();
    invoke("save_config", { cfg: state.config }).catch(() => {});
  });
  document.getElementById("eq-preamp").addEventListener("input", (e) => {
    state.config.preamp_db = Number(e.target.value);
    document.getElementById("eq-preamp-val").textContent = `+${state.config.preamp_db.toFixed(1)} дБ`;
    applyAudioSettings();
  });
  document.getElementById("eq-preamp").addEventListener("change", () => {
    invoke("save_config", { cfg: state.config }).catch(() => {});
  });
  document.getElementById("eq-pitch").addEventListener("change", (e) => {
    state.config.pitch_shift = e.target.checked;
    applyAudioSettings();
    invoke("save_config", { cfg: state.config }).catch(() => {});
  });
  document.querySelectorAll("#eq-presets [data-preset]").forEach((b) => {
    b.addEventListener("click", () => {
      state.config.eq_enabled = true;
      state.config.eq_gains = [...EQ_PRESETS[b.dataset.preset]];
      syncEqUI();
      applyAudioSettings();
      invoke("save_config", { cfg: state.config }).catch(() => {});
    });
  });

  // Keyboard shortcuts
  document.addEventListener("keydown", (e) => {
    if (["INPUT", "TEXTAREA", "SELECT"].includes(document.activeElement?.tagName)) return;
    if (e.code === "Space") {
      e.preventDefault();
      togglePlayPause();
    } else if (e.code === "ArrowRight") {
      audio.currentTime = Math.min(audio.duration || 0, audio.currentTime + 5);
    } else if (e.code === "ArrowLeft") {
      audio.currentTime = Math.max(0, audio.currentTime - 5);
    } else if (e.code === "Escape") {
      document.getElementById("now-playing-overlay").classList.remove("open");
      document.getElementById("modal-settings").classList.remove("open");
      document.getElementById("modal-eq").classList.remove("open");
      document.getElementById("modal-sources").classList.remove("open");
      document.getElementById("modal-connect").classList.remove("open");
      document.getElementById("modal-create-playlist").classList.remove("open");
      document.getElementById("modal-add-playlist").classList.remove("open");
    } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "f") {
      e.preventDefault();
      document.getElementById("sidebar-search-input").focus();
    }
  });

  // Direct SoundCloud WebView2 Login & Logout
  window.__onAuthTokenCaptured = async () => {
    try {
      state.config = await invoke("get_config");
      document.getElementById("modal-settings")?.classList.remove("open");
      showToast("Вход через SoundCloud выполнен");
      refreshConnectSubsystem();
      await bootstrapData();
      navigate({ type: "stream" });
    } catch (e) {
      showToast(String(e));
    }
  };
  document.getElementById("btn-sc-web-login")?.addEventListener("click", () => {
    invoke("open_soundcloud_login").catch((e) => showToast(String(e)));
  });
  document.getElementById("btn-sc-manual-token")?.addEventListener("click", async () => {
    const inp = document.getElementById("input-manual-oauth");
    const raw = (inp?.value || "").trim();
    if (!raw) {
      showToast("Вставьте oauth_token");
      return;
    }
    try {
      state.config = await invoke("sc_set_oauth_token", { token: raw });
      if (inp) inp.value = "";
      document.getElementById("modal-settings")?.classList.remove("open");
      showToast("Вход по токену выполнен");
      refreshConnectSubsystem();
      await bootstrapData();
      navigate({ type: "home" });
    } catch (e) {
      showToast(`Ошибка: ${String(e)}`);
    }
  });
  document.getElementById("btn-sc-verify")?.addEventListener("click", async () => {
    const btn = document.getElementById("btn-sc-verify");
    const diagEl = document.getElementById("sc-session-diag");
    if (!diagEl) return;
    if (btn) btn.disabled = true;
    diagEl.style.color = "";
    diagEl.textContent = "Проверяем сессию…";
    const tok = (state.config?.oauth_token || "").trim();
    const proxyTag = state.config?.proxy_enabled ? "Прокси: вкл" : "Прокси: выкл";
    const tokenTag = !tok
      ? "Токен отсутствует"
      : /^2-\d+-\d+-[A-Za-z0-9_\-]+$/.test(tok)
      ? "Токен: OK (2-...)"
      : "Токен: нестандартный формат";
    try {
      const me = await invoke("sc_get_me");
      state.me = me;
      diagEl.style.color = "#34c759";
      diagEl.textContent = `Сессия активна: ${me?.username || "OK"} • ${tokenTag} • ${proxyTag}`;
    } catch (e) {
      diagEl.style.color = "#ff453a";
      diagEl.textContent = `Ошибка сессии: ${String(e)} • ${tokenTag} • ${proxyTag}`;
    } finally {
      if (btn) btn.disabled = false;
    }
  });
  document.getElementById("btn-sc-logout")?.addEventListener("click", async () => {
    try {
      state.config = await invoke("sc_logout");
      state.me = null;
      state.likes = [];
      state.likedIds = new Set();
      state.playlists = [];
      state.followings = [];
      state.stream = [];
      document.getElementById("sidebar-username").textContent = "Войти в аккаунт";
      document.getElementById("sidebar-sub").textContent = "Настройки и прокси";
      document.getElementById("sidebar-avatar").textContent = "CX";
      renderSidebarPlaylists();
      openSettingsModal();
      navigate({ type: "home" });
      showToast("Вы вышли из аккаунта SoundCloud");
    } catch (e) {
      showToast(String(e));
    }
  });

  // Settings category tabs & shortcuts
  document.querySelectorAll("#settings-nav .settings-tab").forEach((tab) => {
    tab.addEventListener("click", () => {
      const target = tab.dataset.stab;
      document.querySelectorAll("#settings-nav .settings-tab").forEach((t) => t.classList.toggle("active", t === tab));
      document.querySelectorAll(".settings-pane").forEach((p) => p.classList.toggle("active", p.dataset.spane === target));
      if (target === "account") renderAccountStatsUI();
    });
  });
  document.getElementById("btn-open-stats-page")?.addEventListener("click", () => {
    document.getElementById("modal-settings").classList.remove("open");
    navigate({ type: "stats" });
  });
  document.getElementById("btn-open-github")?.addEventListener("click", () => {
    invoke("open_external_url", { url: "https://github.com/txkaimxra/soundcloud" }).catch(() => {});
  });
  document.getElementById("btn-settings-open-eq")?.addEventListener("click", () => {
    document.getElementById("modal-settings").classList.remove("open");
    syncEqUI();
    document.getElementById("modal-eq").classList.add("open");
  });
  document.getElementById("btn-settings-open-connect")?.addEventListener("click", () => {
    document.getElementById("modal-settings").classList.remove("open");
    document.getElementById("btn-connect")?.click();
  });
  document.getElementById("btn-clear-lyrics-cache")?.addEventListener("click", async () => {
    try {
      await invoke("clear_lyrics_cache");
      refreshLyricsCacheStatsUI();
      showToast("Кэш текстов очищен");
    } catch (e) {
      showToast(String(e));
    }
  });

  // Track right-click context menu actions
  document.addEventListener("click", (e) => {
    if (!e.target.closest("#track-ctx-menu")) closeTrackContextMenu();
  });
  document.querySelectorAll("#track-ctx-menu [data-ctx]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const tr = ctxMenuTrack;
      const act = btn.dataset.ctx;
      closeTrackContextMenu();
      if (!tr) return;
      if (act === "play_next") {
        if (!state.queue.length) {
          playTrack(tr, [tr]);
        } else {
          state.queue.splice(state.currentIndex + 1, 0, tr);
          if (state.rightPanel === "queue") renderRightPanel();
          showToast("Добавлено следующим в очередь");
        }
      } else if (act === "add_queue") {
        state.queue.push(tr);
        if (state.rightPanel === "queue") renderRightPanel();
        showToast("Добавлено в очередь");
      } else if (act === "add_playlist") {
        openAddToPlaylistModal(tr);
      } else if (act === "go_artist" && tr.user) {
        navigate({ type: "artist", artist: tr.user });
      } else if (act === "sources") {
        openAudioSourcePicker(tr);
      } else if (act === "share_chat") {
        openShareTrackToChatModal(tr);
      } else if (act === "copy_link") {
        const url = tr.permalink_url || "";
        if (url) {
          navigator.clipboard?.writeText(url).catch(() => {});
          showToast("Ссылка скопирована");
        }
      }
    });
  });

  setupPlaylistModalsUI();
  setupConnectUI();
  setupProfileEditorUI();
  navigate({ type: "home" });
  await bootstrapData();

  // Restore last playback session (paused on exact second)
  const sess = state.config?.last_session;
  if (sess && sess.track) {
    state.queue = Array.isArray(sess.queue) && sess.queue.length ? sess.queue : [sess.track];
    state.currentIndex = Math.max(0, Math.min(state.queue.length - 1, Number(sess.currentIndex) || 0));
    state.currentTrack = sess.track;
    restoredPendingPosition = Number(sess.positionSec) || 0;
    const durGuess = trackDurSec(sess.track);
    setScrubberVisual(durGuess > 0 ? restoredPendingPosition / durGuess : 0, restoredPendingPosition, durGuess);
    updatePlayerUI();
    highlightPlayingRow();
    loadLyricsForTrack(sess.track, playSeq);
    broadcastMiniState(durGuess > 0 ? restoredPendingPosition / durGuess : 0);
  }
  if (state.config?.restore_taskbar_mini) {
    invoke("toggle_taskbar_mini", { show: true })
      .then((open) => {
        state.taskbarMiniOpen = !!open;
        document.getElementById("btn-taskbar-mini")?.classList.toggle("active", state.taskbarMiniOpen);
        broadcastMiniState();
      })
      .catch(() => {});
  }

  initConnectSubsystem();
}

// ============================================================================
// SoundCloud+ Connect (Spotify Connect sync: Wi-Fi LAN <3ms + Cloud WSS MQTT)
// ============================================================================

const CONNECT_BROKERS = [
  "wss://broker.emqx.io:8084/mqtt",
  "wss://broker-cn.emqx.io:8084/mqtt",
];

const connectRuntime = {
  info: null,
  ws: null,
  brokerIdx: 0,
  cloudConnected: false,
  pingTimer: null,
  reconnectTimer: null,
  lastBroadcastAt: 0,
  lastPhoneName: "",
  lastPhoneSeenAt: 0,
};

const utf8Enc = new TextEncoder();
const utf8Dec = new TextDecoder();

function mqttVarLen(n) {
  const out = [];
  let x = n;
  do {
    let b = x % 128;
    x = Math.floor(x / 128);
    if (x > 0) b |= 0x80;
    out.push(b);
  } while (x > 0);
  return out;
}

function mqttStrBytes(str) {
  const b = utf8Enc.encode(str);
  const len = Math.min(65535, b.length);
  const out = new Uint8Array(2 + len);
  out[0] = (len >> 8) & 0xff;
  out[1] = len & 0xff;
  out.set(b.subarray(0, len), 2);
  return out;
}

function concatBytes(...arrays) {
  const total = arrays.reduce((acc, a) => acc + a.length, 0);
  const res = new Uint8Array(total);
  let off = 0;
  for (const a of arrays) {
    res.set(a, off);
    off += a.length;
  }
  return res;
}

function mqttBuildConnect(clientId, willTopic, willJson) {
  const proto = mqttStrBytes("MQTT");
  const hasWill = Boolean(willTopic && willJson);
  // 0x26 = CleanSession(0x02) | WillFlag(0x04) | WillRetain(0x20)
  const flags = hasWill ? 0x26 : 0x02;
  const vh = concatBytes(proto, new Uint8Array([4, flags, 0, 25]));
  let pl = mqttStrBytes(clientId);
  if (hasWill) {
    pl = concatBytes(pl, mqttStrBytes(willTopic), mqttStrBytes(willJson));
  }
  const rem = concatBytes(vh, pl);
  return concatBytes(new Uint8Array([0x10, ...mqttVarLen(rem.length)]), rem);
}

function mqttBuildSubscribe(pktId, topics) {
  const parts = [new Uint8Array([(pktId >> 8) & 0xff, pktId & 0xff])];
  for (const t of topics) {
    parts.push(mqttStrBytes(t), new Uint8Array([0x00]));
  }
  const rem = concatBytes(...parts);
  return concatBytes(new Uint8Array([0x82, ...mqttVarLen(rem.length)]), rem);
}

function mqttBuildPublish(topic, jsonStr, retain = false) {
  const tBytes = mqttStrBytes(topic);
  const pBytes = utf8Enc.encode(jsonStr);
  const rem = concatBytes(tBytes, pBytes);
  return concatBytes(new Uint8Array([retain ? 0x31 : 0x30, ...mqttVarLen(rem.length)]), rem);
}

function mqttDrainBuffer(bufBytes) {
  let off = 0;
  let isConnAck = false;
  const publishes = [];

  while (off < bufBytes.length) {
    const startPkt = off;
    const hdr = bufBytes[off++];
    const type = hdr >> 4;
    const qos = (hdr >> 1) & 0x03;
    let mult = 1;
    let remLen = 0;
    let ok = false;
    while (off < bufBytes.length) {
      const eb = bufBytes[off++];
      remLen += (eb & 127) * mult;
      if ((eb & 128) === 0) {
        ok = true;
        break;
      }
      mult *= 128;
    }
    if (!ok || off + remLen > bufBytes.length) {
      off = startPkt;
      break;
    }
    const start = off;
    const end = off + remLen;
    off = end;

    if (type === 2) {
      isConnAck = true;
    } else if (type === 3 && start + 2 <= end) {
      const tLen = (bufBytes[start] << 8) | bufBytes[start + 1];
      let cur = start + 2 + tLen;
      if (cur <= end) {
        const topic = utf8Dec.decode(bufBytes.subarray(start + 2, cur));
        if (qos > 0) cur += 2;
        if (cur <= end) {
          const text = utf8Dec.decode(bufBytes.subarray(cur, end));
          publishes.push({ topic, text });
        }
      }
    }
  }
  const rest = off > 0 ? bufBytes.slice(off) : bufBytes;
  return { isConnAck, publishes, rest: rest.length > 262144 ? new Uint8Array(0) : rest };
}

function compactTrackForConnect(tr) {
  if (!tr) return null;
  return {
    id: tr.id,
    title: tr.title || "",
    duration: tr.duration || 0,
    full_duration: tr.full_duration || tr.duration || 0,
    artwork_url: tr.artwork_url || null,
    permalink_url: tr.permalink_url || null,
    waveform_url: tr.waveform_url || null,
    genre: tr.genre || null,
    release_date: tr.release_date || null,
    created_at: tr.created_at || null,
    streamable: tr.streamable ?? true,
    policy: tr.policy || null,
    track_authorization: tr.track_authorization || null,
    user: tr.user
      ? {
          id: tr.user.id,
          username: tr.user.username || "",
          full_name: tr.user.full_name || null,
          avatar_url: tr.user.avatar_url || null,
          permalink_url: tr.user.permalink_url || null,
          followers_count: tr.user.followers_count || null,
          track_count: tr.user.track_count || null,
        }
      : null,
  };
}

function buildConnectStateObject(roomKey = null) {
  const tr = state.currentTrack;
  let curSec = 0;
  let durSec = tr ? trackDurSec(tr) : 0;
  if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.getCurrentTime === "function") {
    curSec = ytPlayer.getCurrentTime() || 0;
    durSec = ytPlayer.getDuration() || durSec;
  } else {
    curSec = audio.currentTime || 0;
    if (Number.isFinite(audio.duration) && audio.duration > 0) durSec = audio.duration;
  }

  return {
    type: "state",
    room: roomKey || connectRuntime.info?.acct_room || connectRuntime.info?.pin_room || "",
    ts: Date.now(),
    device_name: connectRuntime.info?.device_name || "ПК Windows",
    online: true,
    lan_ips: connectRuntime.info?.lan_ips || [],
    lan_port: connectRuntime.info?.ws_port || 43821,
    is_playing: !!state.isPlaying,
    position: Math.max(0, curSec),
    duration: Math.max(0, durSec),
    volume: Math.max(0, Math.min(1, state.config?.volume ?? audio.volume ?? 0.85)),
    speed: state.config?.speed || 1.0,
    pitch_shift: state.config?.pitch_shift !== false,
    shuffle: !!state.shuffle,
    repeat: state.repeat || "off",
    liked: tr ? state.likedIds.has(tr.id) : false,
    quality_badge: state.qualityBadge || "",
    track: compactTrackForConnect(tr),
    upcoming: state.queue
      .slice(Math.max(0, state.currentIndex + 1), Math.max(0, state.currentIndex + 4))
      .map(compactTrackForConnect)
      .filter(Boolean),
  };
}

function publishLocalStatsToCloud() {
  const acct = connectRuntime.info?.acct_room;
  if (!acct || !connectRuntime.cloudConnected || connectRuntime.ws?.readyState !== WebSocket.OPEN) return;
  try {
    connectRuntime.ws.send(mqttBuildPublish(`scplus/v1/${acct}/stats_pc`, exportCompactStatsForCloud(), true));
  } catch {}
}

function maybeTickConnectBroadcast() {
  const now = performance.now();
  if (now - connectRuntime.lastBroadcastAt >= 1200) {
    broadcastConnectState(false);
  }
}

function broadcastConnectState(force = false) {
  if (!connectRuntime.info) return;
  const now = performance.now();
  if (!force && now - connectRuntime.lastBroadcastAt < 250) return;
  connectRuntime.lastBroadcastAt = now;

  const baseJson = JSON.stringify(buildConnectStateObject());
  invoke("connect_broadcast_state", { stateJson: baseJson }).catch(() => {});

  if (connectRuntime.cloudConnected && connectRuntime.ws?.readyState === WebSocket.OPEN) {
    for (const room of connectRuntime.info.rooms || []) {
      const pktJson = JSON.stringify(buildConnectStateObject(room));
      try {
        connectRuntime.ws.send(mqttBuildPublish(`scplus/v1/${room}/state`, pktJson, true));
      } catch {}
    }
  }
}

async function handleIncomingRemoteCmd(cmd) {
  if (!cmd || typeof cmd !== "object") return;
  if (cmd.phone_name) {
    connectRuntime.lastPhoneName = cmd.phone_name;
    connectRuntime.lastPhoneSeenAt = Date.now();
    updateConnectModalUI();
  }

  const act = cmd.action;
  if (act === "auth_handoff" && cmd.str_value) {
    try {
      state.config = await invoke("sc_set_oauth_token", { token: String(cmd.str_value) });
      document.getElementById("modal-settings")?.classList.remove("open");
      showToast("Вход в SoundCloud получен с iPhone!");
      refreshConnectSubsystem();
      await bootstrapData();
      broadcastConnectState(true);
    } catch (e) {
      showToast(`Ошибка передачи входа: ${String(e)}`);
    }
    return;
  }
  if (act === "ping") {
    broadcastConnectState(true);
    setTimeout(() => broadcastConnectState(true), 280);
    return;
  }
  if (act === "toggle") {
    togglePlayPause();
  } else if (act === "play") {
    if (!state.isPlaying) togglePlayPause();
  } else if (act === "pause") {
    if (state.isPlaying) togglePlayPause();
  } else if (act === "next") {
    playNext();
  } else if (act === "prev") {
    playPrev();
  } else if (act === "seek" && Number.isFinite(cmd.value)) {
    seekToSeconds(cmd.value);
  } else if (act === "volume" && Number.isFinite(cmd.value)) {
    setAppVolume(cmd.value, true);
  } else if (act === "speed" && Number.isFinite(cmd.value)) {
    state.config.speed = Number(cmd.value);
    if (typeof cmd.bool_value === "boolean") {
      state.config.pitch_shift = cmd.bool_value;
    }
    applyAudioSettings();
    invoke("save_config", { cfg: state.config }).catch(() => {});
  } else if (act === "shuffle") {
    state.shuffle = typeof cmd.bool_value === "boolean" ? cmd.bool_value : !state.shuffle;
    document.getElementById("btn-shuffle").classList.toggle("active", state.shuffle);
  } else if (act === "repeat") {
    state.repeat = cmd.str_value || (state.repeat === "off" ? "all" : state.repeat === "all" ? "one" : "off");
    document.getElementById("btn-repeat").classList.toggle("active", state.repeat !== "off");
  } else if (act === "like") {
    document.getElementById("btn-like")?.click();
  } else if (act === "play_tracks" && cmd.track) {
    const q = Array.isArray(cmd.queue) && cmd.queue.length ? cmd.queue : [cmd.track];
    await playTrack(cmd.track, q, {
      startPosition: Number(cmd.start_position) || 0,
      autoPlay: cmd.auto_play !== false,
    });
  } else if (act === "sync_saved_singles" && Array.isArray(cmd.singles)) {
    let changed = false;
    for (const s of cmd.singles) {
      if (s && s.id && !state.savedAlbums.some((a) => a.id === s.id)) {
        state.savedAlbums.unshift(s);
        changed = true;
      }
    }
    if (changed) {
      state.config.saved_albums = state.savedAlbums.filter((a) => a.id < 0);
      invoke("save_config", { cfg: state.config }).catch(() => {});
      renderSidebarAlbums();
      if (state.currentView?.type === "home" || state.currentView?.type === "albums") renderCurrentView();
    }
  }

  broadcastConnectState(true);
  setTimeout(() => broadcastConnectState(true), 120);
  setTimeout(() => broadcastConnectState(true), 450);
}

let drainingConnect = false;
async function drainConnectCommands() {
  if (drainingConnect) return;
  drainingConnect = true;
  try {
    const cmds = await invoke("connect_poll_cmds");
    for (const c of cmds || []) {
      await handleIncomingRemoteCmd(c);
    }
  } catch {} finally {
    drainingConnect = false;
  }
}
window.__drainConnectCmds = drainConnectCommands;

function connectCloudRelay() {
  clearTimeout(connectRuntime.reconnectTimer);
  clearInterval(connectRuntime.pingTimer);
  if (connectRuntime.ws) {
    try { connectRuntime.ws.onclose = null; connectRuntime.ws.close(); } catch {}
    connectRuntime.ws = null;
  }
  connectRuntime.cloudConnected = false;
  updateConnectModalUI();

  const rooms = connectRuntime.info?.rooms || [];
  if (!rooms.length) return;

  const url = CONNECT_BROKERS[connectRuntime.brokerIdx % CONNECT_BROKERS.length];
  let ws;
  try {
    ws = new WebSocket(url, "mqtt");
    ws.binaryType = "arraybuffer";
  } catch {
    scheduleCloudReconnect();
    return;
  }
  connectRuntime.ws = ws;

  ws.onopen = () => {
    const cid = "scplus_pc_" + Math.random().toString(36).slice(2, 10);
    const primaryRoom = rooms[0];
    const willJson = JSON.stringify({ type: "offline", room: primaryRoom, online: false });
    ws.send(mqttBuildConnect(cid, `scplus/v1/${primaryRoom}/state`, willJson));
  };

  let wsRecvBuf = new Uint8Array(0);
  ws.onmessage = (ev) => {
    if (!(ev.data instanceof ArrayBuffer)) return;
    wsRecvBuf = concatBytes(wsRecvBuf, new Uint8Array(ev.data));
    const parsed = mqttDrainBuffer(wsRecvBuf);
    wsRecvBuf = parsed.rest;
    if (parsed.isConnAck) {
      connectRuntime.cloudConnected = true;
      updateConnectModalUI();
      const subTopics = rooms.map((r) => `scplus/v1/${r}/cmd`);
      if (connectRuntime.info?.acct_room) {
        subTopics.push(`scplus/v1/${connectRuntime.info.acct_room}/stats_ios`);
      }
      ws.send(mqttBuildSubscribe(1, subTopics));
      broadcastConnectState(true);
      publishLocalStatsToCloud();

      clearInterval(connectRuntime.pingTimer);
      connectRuntime.pingTimer = setInterval(() => {
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(new Uint8Array([0xc0, 0x00]));
        }
      }, 20000);
    }
    for (const pub of parsed.publishes) {
      if (pub.topic && pub.topic.endsWith("/stats_ios")) {
        applyRemoteIosStatsPayload(pub.text);
        continue;
      }
      try {
        const cmd = JSON.parse(pub.text);
        handleIncomingRemoteCmd(cmd);
      } catch {}
    }
  };

  ws.onerror = () => {};
  ws.onclose = () => {
    connectRuntime.cloudConnected = false;
    clearInterval(connectRuntime.pingTimer);
    updateConnectModalUI();
    connectRuntime.brokerIdx = (connectRuntime.brokerIdx + 1) % CONNECT_BROKERS.length;
    scheduleCloudReconnect();
  };
}

function scheduleCloudReconnect() {
  clearTimeout(connectRuntime.reconnectTimer);
  connectRuntime.reconnectTimer = setTimeout(connectCloudRelay, 2500);
}

async function initConnectSubsystem() {
  try {
    connectRuntime.info = await invoke("connect_get_info");
    updateConnectModalUI();
    connectCloudRelay();
    broadcastConnectState(true);
    setInterval(async () => {
      drainConnectCommands();
      if (document.getElementById("modal-connect").classList.contains("open")) {
        try {
          connectRuntime.info = await invoke("connect_get_info");
          updateConnectModalUI();
        } catch {}
      }
    }, 220);
  } catch {}
}

async function refreshConnectSubsystem() {
  try {
    connectRuntime.info = await invoke("connect_get_info");
    updateConnectModalUI();
    connectCloudRelay();
    broadcastConnectState(true);
  } catch {}
}

function formatPairCode(raw) {
  const d = String(raw || "").replace(/\D/g, "");
  return d.length === 6 ? `${d.slice(0, 3)} ${d.slice(3)}` : (raw || "------");
}

function updateConnectModalUI() {
  const info = connectRuntime.info;
  const btn = document.getElementById("btn-connect");
  const dot = document.getElementById("connect-dot");
  const phoneRecent = connectRuntime.lastPhoneName && (Date.now() - connectRuntime.lastPhoneSeenAt < 180000);
  const hasLanClient = (info?.lan_clients || 0) > 0;
  const activePhone = hasLanClient || phoneRecent;

  btn?.classList.toggle("connected", activePhone);
  dot?.classList.toggle("hidden", !(connectRuntime.cloudConnected || hasLanClient));

  if (!info) return;
  document.getElementById("connect-pc-name").textContent = info.device_name || "ПК Windows";
  document.getElementById("connect-pair-code").textContent = formatPairCode(info.connect_code);

  const phoneStatus = document.getElementById("connect-phone-status");
  if (activePhone) {
    phoneStatus.textContent = `Подключено: ${connectRuntime.lastPhoneName || "iPhone"} (${hasLanClient ? "Локальная Wi-Fi" : "Интернет"})`;
    phoneStatus.style.color = "#30D158";
  } else {
    phoneStatus.textContent = "Готов к управлению с iPhone (по Wi-Fi и через мобильный интернет)";
    phoneStatus.style.color = "";
  }

  const lanBadge = document.getElementById("connect-lan-badge");
  const ips = info.lan_ips || [];
  lanBadge.textContent = ips.length ? `Wi-Fi: ${ips[0]}:${info.ws_port}` : `Wi-Fi порт: ${info.ws_port}`;

  const cloudBadge = document.getElementById("connect-cloud-badge");
  cloudBadge.textContent = connectRuntime.cloudConnected ? "Облако LTE: подключено" : "Облако LTE: переподключение…";
  cloudBadge.classList.toggle("ok", connectRuntime.cloudConnected);

  const acctHint = document.getElementById("connect-acct-hint");
  if (state.me?.username && info.acct_room) {
    acctHint.innerHTML = `Автосинхрон активен для аккаунта <b>@${esc(state.me.username)}</b> — просто откройте <b>Устройства</b> в Cloud X на iPhone.`;
  }

  document.getElementById("connect-ip-hint").textContent = ips.length
    ? `Локальный адрес ПК для прямого ввода в Wi-Fi: ${ips.join(", ")} (порт ${info.ws_port})`
    : `Порт локальной сети: ${info.ws_port}`;
}

function setupConnectUI() {
  document.getElementById("btn-connect")?.addEventListener("click", async () => {
    try {
      connectRuntime.info = await invoke("connect_get_info");
    } catch {}
    updateConnectModalUI();
    document.getElementById("modal-connect").classList.add("open");
  });

  document.getElementById("btn-copy-code")?.addEventListener("click", () => {
    const code = connectRuntime.info?.connect_code || "";
    if (code && navigator.clipboard) {
      navigator.clipboard.writeText(code).catch(() => {});
      showToast("Код сопряжения скопирован");
    }
  });

  document.getElementById("btn-regen-code")?.addEventListener("click", async () => {
    try {
      connectRuntime.info = await invoke("connect_regenerate_code");
      updateConnectModalUI();
      connectCloudRelay();
      showToast("Код сопряжения обновлён");
    } catch (e) {
      showToast(String(e));
    }
  });
}

// ============================================================================
// Создание, переименование и пополнение плейлистов на ПК
// ============================================================================

let plModalMode = { kind: "create", initialTrack: null, targetPlaylist: null };

function openCreatePlaylistModal(initialTrack = null) {
  plModalMode = { kind: "create", initialTrack, targetPlaylist: null };
  document.getElementById("pl-modal-title").textContent = "Создать плейлист";
  document.getElementById("btn-submit-playlist").textContent = "Создать";
  document.getElementById("pl-title-input").value = "";
  document.getElementById("pl-private-input").checked = false;
  document.getElementById("pl-private-row").classList.remove("hidden");
  document.getElementById("pl-modal-hint").textContent = initialTrack
    ? `В новый плейлист сразу добавится трек «${initialTrack.title}».`
    : "Плейлист сохранится в вашем аккаунте SoundCloud и синхронизируется с iPhone.";
  document.getElementById("modal-create-playlist").classList.add("open");
  setTimeout(() => document.getElementById("pl-title-input").focus(), 60);
}

function openRenamePlaylistModal(playlist) {
  plModalMode = { kind: "rename", initialTrack: null, targetPlaylist: playlist };
  document.getElementById("pl-modal-title").textContent = "Переименовать плейлист";
  document.getElementById("btn-submit-playlist").textContent = "Сохранить";
  document.getElementById("pl-title-input").value = playlist.title || "";
  document.getElementById("pl-private-row").classList.add("hidden");
  document.getElementById("pl-modal-hint").textContent = "Новое название сразу обновится в SoundCloud.";
  document.getElementById("modal-create-playlist").classList.add("open");
  setTimeout(() => document.getElementById("pl-title-input").focus(), 60);
}

function openAddToPlaylistModal(track) {
  const modal = document.getElementById("modal-add-playlist");
  const body = document.getElementById("add-playlist-body");
  const ownPlaylists = state.playlists.filter((p) => state.me?.id && p.user?.id === state.me.id && !isAlbumObject(p));

  body.innerHTML = `
    <button id="btn-create-with-track" class="source-card" style="margin-bottom:10px;border-color:var(--accent)">
      <span class="source-badge sc">+ НОВЫЙ</span>
      <div class="source-info">
        <div class="source-title">Создать новый плейлист…</div>
        <div class="source-channel">Сразу с треком «${esc(track.title)}»</div>
      </div>
    </button>
    ${ownPlaylists.length ? ownPlaylists.map((p, idx) => `
      <button class="source-card" data-own-pl="${idx}">
        <img src="${esc(artworkUrl(p.artwork_url || p.tracks?.[0]?.artwork_url, p.user))}" alt="" style="width:38px;height:38px;border-radius:6px;object-fit:cover;background:var(--surface)" />
        <div class="source-info">
          <div class="source-title">${esc(p.title)}</div>
          <div class="source-channel">${ruTracks(p.track_count || p.tracks?.length || 0)}</div>
        </div>
      </button>`).join("") : `<div class="empty-state" style="padding:18px 8px"><p>У вас пока нет собственных плейлистов.</p></div>`}
  `;

  modal.classList.add("open");

  document.getElementById("btn-create-with-track")?.addEventListener("click", () => {
    modal.classList.remove("open");
    openCreatePlaylistModal(track);
  });

  body.querySelectorAll("[data-own-pl]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const targetPl = ownPlaylists[Number(btn.dataset.ownPl)];
      modal.classList.remove("open");
      try {
        const updated = await invoke("sc_add_track_to_playlist", { playlistId: targetPl.id, trackId: track.id });
        const idx = state.playlists.findIndex((x) => x.id === targetPl.id);
        if (idx >= 0 && updated) state.playlists[idx] = updated;
        showToast(`Добавлено в «${targetPl.title}»`);
      } catch (e) {
        showToast(String(e));
      }
    });
  });
}

function setupPlaylistModalsUI() {
  document.getElementById("btn-new-playlist")?.addEventListener("click", () => openCreatePlaylistModal(null));

  const submit = async () => {
    const title = document.getElementById("pl-title-input").value.trim();
    if (!title) return;
    document.getElementById("modal-create-playlist").classList.remove("open");

    if (plModalMode.kind === "rename" && plModalMode.targetPlaylist) {
      try {
        const pl = plModalMode.targetPlaylist;
        const updated = await invoke("sc_rename_playlist", { playlistId: pl.id, title });
        pl.title = title;
        const idx = state.playlists.findIndex((x) => x.id === pl.id);
        if (idx >= 0) state.playlists[idx] = updated || pl;
        const head = document.getElementById("pl-head-title");
        if (head) head.textContent = title;
        renderSidebarPlaylists();
        showToast("Плейлист переименован");
      } catch (e) {
        showToast(String(e));
      }
      return;
    }

    try {
      const isPrivate = document.getElementById("pl-private-input").checked;
      const trackIds = plModalMode.initialTrack ? [plModalMode.initialTrack.id] : [];
      const created = await invoke("sc_create_playlist", { title, isPrivate, trackIds });
      if (created && created.id) {
        state.playlists = [created, ...state.playlists.filter((p) => p.id !== created.id)];
        renderSidebarPlaylists();
        showToast(`Плейлист «${created.title || title}» создан`);
        navigate({ type: "playlist", playlist: created });
      }
    } catch (e) {
      showToast(String(e));
    }
  };

  document.getElementById("btn-submit-playlist")?.addEventListener("click", submit);
  document.getElementById("pl-title-input")?.addEventListener("keydown", (e) => {
    if (e.key === "Enter") submit();
  });
}

init();
