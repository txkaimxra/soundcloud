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
  lyrics: null, // { synced: [{time, text}], plain: string }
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
    broadcastMiniState(frac);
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
      artist: tr?.user?.username || "SoundCloud+",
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

function updateSidebarActive() {
  document.querySelectorAll(".side-item").forEach((el) => {
    const r = el.dataset.route;
    const pid = el.dataset.playlistId;
    let active = false;
    if (r && state.currentView.type === r) active = true;
    if (pid && state.currentView.type === "playlist" && String(state.currentView.playlist?.id) === pid) active = true;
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
    if (playlists.status === "fulfilled") state.playlists = playlists.value || [];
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

function renderSidebarPlaylists() {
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
        if (pl.is_album) navigate({ type: "release", album: pl });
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

async function playTrack(track, queue = null) {
  if (!track) return;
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

  state.currentTrack = track;
  state.lyrics = null;
  state.activeLyricIdx = -1;
  setScrubberVisual(0, 0, trackDurSec(track));
  updatePlayerUI();
  highlightPlayingRow();
  renderNowPlayingLyrics();
  if (state.rightPanel === "lyrics" || state.rightPanel === "queue") renderRightPanel();
  broadcastMiniState(0);

  loadLyricsForTrack(track, seq);

  let resolved = null;
  try {
    ensureAudioGraph();
    resolved = await invoke("sc_resolve_stream", { track });
  } catch (_err) {
    resolved = null;
  }

  if (seq !== playSeq) return;

  if (resolved && resolved.url) {
    await playResolvedSoundCloud(resolved, track, seq);
    return;
  }

  // Авто-фоллбэк через YouTube Official, если трек на SoundCloud забанен / DRM / SNIP
  try {
    const sources = await invoke("sc_find_audio_sources", { track });
    if (seq !== playSeq) return;
    const ytCand = (sources || []).find((s) => s.kind === "youtube" && s.video_id);
    if (ytCand) {
      showToast("Воспроизведение через YT Official");
      await playYouTubeCandidate(ytCand, track, seq);
      return;
    }
    const scCand = (sources || []).find((s) => s.kind === "soundcloud" && s.track_json);
    if (scCand) {
      const res2 = await invoke("sc_resolve_stream", { track: scCand.track_json });
      if (seq !== playSeq) return;
      await playResolvedSoundCloud(res2, track, seq);
      return;
    }
    showToast("Трек недоступен (DRM / нет альтернатив)");
  } catch (e2) {
    if (seq === playSeq) showToast(String(e2));
  }
}

async function playResolvedSoundCloud(res, track, seq = playSeq) {
  if (seq !== playSeq) return;
  stopYouTubeIfActive();
  state.playbackMode = "audio";
  state.qualityBadge = res.quality_badge || "";
  const badgeEl = document.getElementById("quality-badge");
  badgeEl.textContent = state.qualityBadge;
  badgeEl.classList.toggle("hidden", !state.qualityBadge);

  if (hls) {
    try {
      hls.detachMedia();
      hls.destroy();
    } catch {}
    hls = null;
  }

  if (res.is_hls && window.Hls && window.Hls.isSupported()) {
    const localHls = new window.Hls({ enableWorker: true });
    hls = localHls;
    localHls.loadSource(res.url);
    localHls.attachMedia(audio);
    localHls.on(window.Hls.Events.MANIFEST_PARSED, () => {
      if (seq !== playSeq) return;
      applyAudioSettings();
      audio.play().catch(() => {});
    });
  } else {
    audio.src = res.url;
    applyAudioSettings();
    audio.play().catch(() => {});
  }

  updateMediaSession(track);
}

async function playYouTubeCandidate(cand, track, seq = playSeq) {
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

  const player = await ensureYouTubePlayer();
  if (seq !== playSeq || state.currentTrack?.id !== track.id) return;
  player.setVolume(Math.round((state.config?.volume ?? 0.85) * 100));
  player.loadVideoById(cand.video_id);
  if (typeof player.setPlaybackRate === "function") {
    try { player.setPlaybackRate(state.config?.speed || 1.0); } catch {}
  }
  state.isPlaying = true;
  updatePlayIcon();
  startYouTubeTicker();
  updateMediaSession(track);
  broadcastMiniState(0);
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
    artistEl.textContent = "SoundCloud+";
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
    const res = await invoke("sc_fetch_lyrics", {
      artist: track.user?.username || "",
      title: track.title || "",
    });
    if (seq !== playSeq || state.currentTrack?.id !== track.id) return;
    if (res && res.syncedLyrics) {
      state.lyrics = { synced: parseLrc(res.syncedLyrics), plain: res.plainLyrics || "" };
    } else if (res && res.plainLyrics) {
      state.lyrics = { synced: [], plain: res.plainLyrics };
    } else {
      state.lyrics = { synced: [], plain: "" };
    }
    if (state.rightPanel === "lyrics") renderRightPanel();
    renderNowPlayingLyrics();
  } catch {
    if (seq === playSeq) state.lyrics = { synced: [], plain: "" };
  }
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
  if (!state.lyrics) return `<div class="empty-state"><p>Ищем текст песни…</p></div>`;
  if (state.lyrics.synced.length) {
    return state.lyrics.synced
      .map((l, i) => {
        const delay = Math.min(i * 22, 340);
        return `<div class="lyric-line ${i === state.activeLyricIdx ? "active" : ""}" style="--stagger:${delay}ms" data-idx="${i}" data-time="${l.time}">${esc(l.text)}</div>`;
      })
      .join("");
  }
  if (state.lyrics.plain) {
    return state.lyrics.plain
      .split("\n")
      .map((line, i) => {
        const delay = Math.min(i * 18, 320);
        return `<div class="lyric-line plain-line" style="--stagger:${delay}ms">${esc(line || " ")}</div>`;
      })
      .join("");
  }
  return `<div class="empty-state"><p>Текст для этого трека не найден.</p></div>`;
}

function renderNowPlayingLyrics() {
  const el = document.getElementById("np-lyrics");
  el.innerHTML = renderLyricsMarkup();
  el.querySelectorAll(".lyric-line[data-time]").forEach((row) => {
    row.addEventListener("click", () => {
      const t = Number(row.dataset.time);
      if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
        ytPlayer.seekTo(t, true);
      } else {
        audio.currentTime = t;
      }
    });
  });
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
    body.querySelectorAll(".lyric-line[data-time]").forEach((row) => {
      row.addEventListener("click", () => {
        const t = Number(row.dataset.time);
        if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
          ytPlayer.seekTo(t, true);
        } else {
          audio.currentTime = t;
        }
      });
    });
  } else {
    const upcoming = state.queue.slice(state.currentIndex + 1);
    if (!upcoming.length) {
      body.innerHTML = `<div class="empty-state"><p>Очередь пуста.</p></div>`;
      return;
    }
    body.innerHTML = `<div class="track-list">${upcoming
      .map((tr, off) => {
        const realIdx = state.currentIndex + 1 + off;
        return `<div class="track-row" data-qidx="${realIdx}">
          <img class="track-thumb" src="${esc(artworkUrl(tr.artwork_url, tr.user))}" alt="" />
          <div class="track-row-main">
            <div class="track-row-title">${esc(tr.title)}</div>
            <div class="track-row-artist">${esc(tr.user?.username)}</div>
          </div>
        </div>`;
      })
      .join("")}</div>`;
    body.querySelectorAll(".track-row[data-qidx]").forEach((row) => {
      row.addEventListener("click", () => {
        const i = Number(row.dataset.qidx);
        state.currentIndex = i;
        playTrack(state.queue[i], state.queue);
      });
    });
  }
}

// Views Rendering
function renderTrackRows(tracks, numbered = false) {
  return `<div class="track-list">${tracks
    .map((tr, i) => {
      const isPlayingThis = state.currentTrack?.id === tr.id;
      const playing = isPlayingThis ? "playing" : "";
      const art = artworkUrl(tr.artwork_url, tr.user);
      const numCell = isPlayingThis
        ? `<div class="track-num"><div class="eq-bars"><span></span><span></span><span></span></div></div>`
        : `<div class="track-num">${i + 1}</div>`;
      return `<div class="track-row ${playing}" data-track-id="${tr.id}" data-idx="${i}">
        ${numbered ? numCell : `<img class="track-thumb" src="${esc(art)}" alt="" />`}
        <div class="track-row-main">
          <div class="track-row-title">${esc(tr.title || "Без названия")}</div>
          ${numbered ? "" : `<span class="track-row-artist" data-artist-id="${tr.user?.id || ""}">${esc(tr.user?.username || "Артист")}</span>`}
        </div>
        <div class="track-row-actions">
          <button class="track-more-btn" data-src-track="${i}" title="Выбрать источник звука (5 вариантов)">
            <svg viewBox="0 0 16 16" width="14" height="14"><circle cx="3.2" cy="8" r="1.3" fill="currentColor"/><circle cx="8" cy="8" r="1.3" fill="currentColor"/><circle cx="12.8" cy="8" r="1.3" fill="currentColor"/></svg>
          </button>
          <div class="track-row-dur">${formatSec(trackDurSec(tr))}</div>
        </div>
      </div>`;
    })
    .join("")}</div>`;
}

function bindTrackRows(container, tracks) {
  container.querySelectorAll(".track-row[data-idx]").forEach((row) => {
    row.addEventListener("click", (e) => {
      const moreBtn = e.target.closest(".track-more-btn");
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

  if (!state.config?.oauth_token?.trim() && ["home", "stream", "likes", "artists"].includes(v.type)) {
    main.innerHTML = `<div class="empty-state" style="margin-top:60px">
      <h3>Добро пожаловать в SoundCloud+</h3>
      <p>Введите OAuth-токен (и прокси, если SoundCloud ограничен в вашей сети), чтобы загрузить любимые треки, плейлисты и ленту.</p>
      <button id="btn-empty-settings" class="btn-primary">Открыть настройки</button>
    </div>`;
    document.getElementById("btn-empty-settings").addEventListener("click", openSettingsModal);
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
      <div id="likes-list">${state.likes.length ? renderTrackRows(state.likes) : `<div class="empty-state"><p>Список любимых треков пуст.</p></div>`}</div>
    `;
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
    main.innerHTML = `
      <div class="release-hero">
        <img class="release-cover" src="${esc(artworkUrl(pl.artwork_url || pl.tracks?.[0]?.artwork_url, pl.user))}" alt="" />
        <div>
          <div class="release-title">${esc(pl.title)}</div>
          <button class="release-artist-btn" id="pl-author">${esc(pl.user?.username || "SoundCloud")}</button>
          <div class="release-meta">${ruTracks(pl.track_count || pl.tracks?.length || 0)}</div>
          <div class="release-actions">
            <button id="pl-play" class="btn-primary">Воспроизвести</button>
            <button id="pl-shuffle" class="btn-secondary">Перемешать</button>
          </div>
        </div>
      </div>
      <div id="pl-tracks"><div class="empty-state"><p>Загружаем треки…</p></div></div>
    `;
    document.getElementById("pl-author")?.addEventListener("click", () => {
      if (pl.user) navigate({ type: "artist", artist: pl.user });
    });
    try {
      const tracks = await invoke("sc_get_playlist_tracks", { playlistId: pl.id });
      if (state.currentView !== v) return;
      const box = document.getElementById("pl-tracks");
      box.innerHTML = renderTrackRows(tracks);
      bindTrackRows(box, tracks);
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
      bindTrackRows(document.getElementById("rel-tracks"), tracks);
    };

    renderRelease();

    if (album) {
      const full = await invoke("sc_get_playlist_tracks", { playlistId: album.id }).catch(() => []);
      if (full.length && state.currentView === v) {
        tracks = full;
        renderRelease();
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
function seekToFraction(frac) {
  if (state.playbackMode === "youtube" && ytPlayer && typeof ytPlayer.seekTo === "function") {
    const dur = ytPlayer.getDuration() || trackDurSec(state.currentTrack);
    if (dur > 0) ytPlayer.seekTo(dur * frac, true);
    return;
  }
  const dur = Number.isFinite(audio.duration) ? audio.duration : trackDurSec(state.currentTrack);
  if (dur > 0) audio.currentTime = dur * frac;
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

function setAppVolume(frac, persist = false) {
  const v = Math.max(0, Math.min(1, frac));
  audio.volume = v;
  if (state.config) state.config.volume = v;
  if (state.playbackMode === "youtube" && ytPlayer) {
    try { ytPlayer.setVolume(Math.round(v * 100)); } catch {}
  }
  const fill = document.getElementById("volume-fill");
  if (fill) fill.style.transform = `scaleX(${v})`;
  if (persist && state.config) {
    invoke("save_config", { cfg: state.config }).catch(() => {});
  }
  broadcastMiniState();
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
  setScrubberVisual(frac, cur, dur);
  syncActiveLyric(cur);
  const now = performance.now();
  if (now - lastMiniTick > 250) {
    lastMiniTick = now;
    broadcastMiniState(frac);
  }
});
audio.addEventListener("play", updatePlayIcon);
audio.addEventListener("pause", updatePlayIcon);
audio.addEventListener("ended", playNext);

// Settings & EQ Modals
function openSettingsModal() {
  const c = state.config;
  document.getElementById("cfg-token").value = c.oauth_token || "";
  document.getElementById("cfg-proxy-enabled").checked = !!c.proxy_enabled;
  document.getElementById("cfg-proxy-type").value = c.proxy_type || "socks5";
  document.getElementById("cfg-proxy-host").value = c.proxy_host || "127.0.0.1";
  document.getElementById("cfg-proxy-port").value = c.proxy_port || 10808;
  document.getElementById("cfg-proxy-user").value = c.proxy_username || "";
  document.getElementById("cfg-proxy-pass").value = c.proxy_password || "";
  document.getElementById("cfg-theme").value = c.theme || "dark";
  document.getElementById("cfg-accent").value = c.accent_color || "#FA243C";
  document.getElementById("ping-status").textContent = "";
  document.getElementById("modal-settings").classList.add("open");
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

  // Window controls & native titlebar dragging (via direct Rust commands — zero ACL issues!)
  document.getElementById("win-min").addEventListener("click", () => invoke("win_minimize").catch(() => {}));
  document.getElementById("win-max").addEventListener("click", () => invoke("win_toggle_maximize").catch(() => {}));
  document.getElementById("win-close").addEventListener("click", () => invoke("win_close").catch(() => {}));
  document.getElementById("btn-refresh").addEventListener("click", () => bootstrapData());

  const bindDragRegion = (el) => {
    if (!el) return;
    el.addEventListener("mousedown", (e) => {
      if (e.button !== 0 || e.target.closest("button, input, select")) return;
      if (e.detail === 2) {
        invoke("win_toggle_maximize").catch(() => {});
      } else {
        invoke("win_start_drag").catch(() => {});
      }
    });
  };
  bindDragRegion(document.querySelector(".titlebar"));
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
      oauth_token: document.getElementById("cfg-token").value.trim(),
      proxy_enabled: document.getElementById("cfg-proxy-enabled").checked,
      proxy_type: document.getElementById("cfg-proxy-type").value,
      proxy_host: document.getElementById("cfg-proxy-host").value.trim(),
      proxy_port: Number(document.getElementById("cfg-proxy-port").value) || 10808,
      proxy_username: document.getElementById("cfg-proxy-user").value.trim(),
      proxy_password: document.getElementById("cfg-proxy-pass").value,
      theme: document.getElementById("cfg-theme").value,
      accent_color: document.getElementById("cfg-accent").value,
    };
    try {
      state.config = await invoke("save_config", { cfg: nextCfg });
      applyTheme();
      document.getElementById("modal-settings").classList.remove("open");
      showToast("Настройки сохранены");
      bootstrapData();
    } catch (err) {
      showToast(String(err));
    }
  });

  // Ping
  document.getElementById("btn-test-ping").addEventListener("click", async () => {
    const statusEl = document.getElementById("ping-status");
    statusEl.textContent = "Проверяем…";
    const tempCfg = {
      ...state.config,
      proxy_enabled: document.getElementById("cfg-proxy-enabled").checked,
      proxy_type: document.getElementById("cfg-proxy-type").value,
      proxy_host: document.getElementById("cfg-proxy-host").value.trim(),
      proxy_port: Number(document.getElementById("cfg-proxy-port").value) || 10808,
      proxy_username: document.getElementById("cfg-proxy-user").value.trim(),
      proxy_password: document.getElementById("cfg-proxy-pass").value,
    };
    await invoke("save_config", { cfg: tempCfg }).catch(() => {});
    const res = await invoke("check_ping");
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
    } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "f") {
      e.preventDefault();
      document.getElementById("sidebar-search-input").focus();
    }
  });

  navigate({ type: "home" });
  bootstrapData();
}

init();
