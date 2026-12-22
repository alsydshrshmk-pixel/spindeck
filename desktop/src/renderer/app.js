(() => {
  const engine = new window.SpinDeckAudioEngine();
  // Mirror iOS architecture: PlayerView drives Deck A directly so audio persists seamlessly across all tabs!
  const mainDeck = engine.deckA;
  const FALLBACK_ART = '../../assets/icon.png';

  const state = {
    library: { tracks: [], playlists: [], favorites: [] },
    activeTab: 'player',
    libFilter: 'all',
    activePlaylistId: null,
    queue: [],
    queueIndex: -1,
    shuffle: false,
    repeat: false,
    editingTrackId: null,
    editingArtPath: null,
    lastSearchQuery: '',
    jogAngle: { A: 0, B: 0 },
    bpmBase: { A: 120, B: 120 },
    libraryTargetDeck: 'A'
  };

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const artSrc = (track) => (track && track.artworkPath ? `file://${track.artworkPath.replace(/\\/g, '/')}` : FALLBACK_ART);

  function fmtTime(sec) {
    const s = Math.max(0, Math.floor(sec || 0));
    return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
  }

  function fmtMB(bytes) {
    return `${((bytes || 0) / 1048576).toFixed(1)} MB`;
  }

  let toastTimer = null;
  function showToast(msg) {
    const el = $('toast');
    el.textContent = msg;
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove('show'), 2500);
  }

  // --- Sheet / Modal Helpers ---
  function openSheet(id) { $(id).classList.add('open'); }
  function closeSheet(id) { $(id).classList.remove('open'); }

  document.querySelectorAll('[data-close]').forEach((btn) => {
    btn.addEventListener('click', () => closeSheet(btn.dataset.close));
  });
  document.querySelectorAll('.sheet-backdrop').forEach((bd) => {
    bd.addEventListener('click', (e) => {
      if (e.target === bd) bd.classList.remove('open');
    });
  });

  // --- 3-Tab Floating Pill Navigation (Exact iOS behavior) ---
  function switchTab(tab) {
    state.activeTab = tab;
    document.querySelectorAll('.tab-pill').forEach((b) => b.classList.toggle('active', b.dataset.tab === tab));
    document.querySelectorAll('.tab-view').forEach((v) => v.classList.toggle('active', v.id === `view-${tab}`));
    // Mini-player bar shows cleanly above the tab pill ONLY on Library tab (matches ContentView.swift!)
    $('mini-player').classList.toggle('visible', tab === 'library');
    if (tab === 'library') refreshStorage();
  }

  document.querySelectorAll('.tab-pill').forEach((btn) => {
    btn.addEventListener('click', () => switchTab(btn.dataset.tab));
  });
  $('player-go-dj').onclick = () => switchTab('dj');
  $('mini-player').addEventListener('click', (e) => {
    if (e.target.closest('button')) return;
    switchTab('player');
  });

  // Open Downloader modal from any tab
  $('btn-open-downloader-player').onclick = () => openSheet('downloader-sheet');
  $('btn-open-downloader-dj').onclick = () => openSheet('downloader-sheet');
  $('btn-open-downloader-lib').onclick = () => openSheet('downloader-sheet');

  // --- Library ---
  async function loadLibrary() {
    state.library = await window.spinDeck.getLibrary();
    renderPlaylists();
    renderLibrary();
    refreshStorage();
  }

  async function refreshStorage() {
    const st = await window.spinDeck.getStorageStats();
    $('storage-summary').textContent = `Music: ${fmtMB(st.musicBytes)} · Artwork: ${fmtMB(st.artworkBytes)} · Cache: ${fmtMB(st.cacheBytes)}`;
  }

  function getFilteredTracks() {
    const q = ($('library-search').value || '').trim().toLowerCase();
    let list = [...state.library.tracks];
    if (state.activePlaylistId) {
      const pl = state.library.playlists.find((p) => p.id === state.activePlaylistId);
      const set = new Set(pl ? pl.trackIds : []);
      list = list.filter((t) => set.has(t.id));
    } else if (state.libFilter === 'favorites') {
      const favs = new Set(state.library.favorites);
      list = list.filter((t) => favs.has(t.id));
    }
    if (q) {
      list = list.filter((t) => `${t.title} ${t.artist} ${t.album}`.toLowerCase().includes(q));
    }
    return list;
  }

  function renderPlaylists() {
    const wrap = $('playlist-chips');
    wrap.innerHTML = '';
    for (const pl of state.library.playlists) {
      const b = document.createElement('button');
      b.className = `pill-btn ${state.activePlaylistId === pl.id ? 'pill-cyan' : ''}`;
      b.textContent = `${pl.name} (${pl.trackIds.length})`;
      b.onclick = () => {
        state.activePlaylistId = pl.id;
        $('library-heading').textContent = pl.name;
        document.querySelectorAll('[data-lib-filter]').forEach((x) => x.classList.remove('pill-cyan'));
        renderPlaylists();
        renderLibrary();
      };
      wrap.appendChild(b);
    }
  }

  function renderLibrary() {
    const wrap = $('library-list');
    const tracks = getFilteredTracks();
    wrap.innerHTML = '';

    if (!tracks.length) {
      wrap.innerHTML = `<div class="empty-state"><h3>No tracks yet</h3><p>Tap <strong>Download</strong> or <strong>Files</strong> to add songs to SpinDeck.</p></div>`;
      return;
    }

    const favs = new Set(state.library.favorites);
    for (const track of tracks) {
      const row = document.createElement('div');
      row.className = 'track-row';
      row.innerHTML = `
        <img class="track-thumb" src="${esc(artSrc(track))}" alt="" onerror="this.src='${FALLBACK_ART}'" />
        <div class="track-meta">
          <div class="title">${esc(track.title)}</div>
          <div class="sub">${esc(track.artist || 'Unknown Artist')}${track.album ? ` • ${esc(track.album)}` : ''}${track.duration ? ` • ${fmtTime(track.duration)}` : ''}</div>
        </div>
        <div class="row-btns">
          <button class="pill-btn pill-cyan" data-act="play" style="padding:5px 11px">Play</button>
          <button class="pill-btn" data-act="deckA" style="padding:5px 9px;color:var(--deck-a)">A</button>
          <button class="pill-btn" data-act="deckB" style="padding:5px 9px;color:var(--deck-b)">B</button>
          <button class="circle-btn" data-act="fav" title="Favorite" style="width:30px;height:30px">${favs.has(track.id) ? '♥' : '♡'}</button>
          <button class="circle-btn" data-act="edit" title="Edit" style="width:30px;height:30px">✎</button>
          <button class="circle-btn" data-act="del" title="Remove" style="width:30px;height:30px;color:var(--red)">×</button>
        </div>
      `;
      row.querySelector('.track-meta').onclick = () => playTrack(track, tracks);
      row.querySelector('[data-act="play"]').onclick = () => {
        playTrack(track, tracks);
        switchTab('player');
      };
      row.querySelector('[data-act="deckA"]').onclick = () => { loadToDeck('A', track); switchTab('dj'); };
      row.querySelector('[data-act="deckB"]').onclick = () => { loadToDeck('B', track); switchTab('dj'); };
      row.querySelector('[data-act="fav"]').onclick = async () => {
        state.library.favorites = await window.spinDeck.toggleFavorite(track.id);
        renderLibrary();
        updateFavUI();
      };
      row.querySelector('[data-act="edit"]').onclick = () => openEditModal(track);
      row.querySelector('[data-act="del"]').onclick = async () => {
        await window.spinDeck.deleteTrack(track.id, false);
        showToast(`Removed "${track.title}"`);
        loadLibrary();
      };
      wrap.appendChild(row);
    }
  }

  // --- Shared Deck / Player Playback ---
  async function loadToDeck(id, track) {
    const deck = id === 'A' ? engine.deckA : engine.deckB;
    const p = id === 'A' ? 'deck-a' : 'deck-b';
    await deck.loadTrack(track);
    $(`${p}-title`).textContent = track.title;
    $(`${p}-art`).src = artSrc(track);
    if (id === 'A') {
      updatePlayerUI(track);
      updateMediaSession(track);
    }
    showToast(`Loaded into Deck ${id}`);
  }

  async function playTrack(track, queueList = null) {
    if (queueList) state.queue = [...queueList];
    else if (!state.queue.some((t) => t.id === track.id)) state.queue = [track, ...state.queue];
    state.queueIndex = state.queue.findIndex((t) => t.id === track.id);

    // Move crossfader smoothly to Deck A when launching from Player/Library
    $('crossfader').value = -100;
    engine.setCrossfader(-1);

    await loadToDeck('A', track);
    await mainDeck.play().catch((err) => showToast(`Playback error: ${err.message}`));
  }

  function updatePlayerUI(track) {
    const src = artSrc(track);
    $('player-title').textContent = track ? track.title : 'Select a Track';
    $('player-artist').textContent = track ? (track.artist || 'Unknown Artist') : 'SpinDeck Music';
    $('player-album').textContent = track?.album || 'SpinDeck Music';
    $('player-art').src = src;
    $('player-backdrop').style.backgroundImage = track && track.artworkPath ? `url("${src}")` : '';
    $('mini-title').textContent = track ? track.title : 'Not Playing';
    $('mini-artist').textContent = track ? (track.artist || 'SpinDeck Music') : 'SpinDeck Music';
    $('mini-art').src = src;
    updateFavUI();
  }

  function updateFavUI() {
    const t = mainDeck.track;
    const fav = t && state.library.favorites.includes(t.id);
    const svg = $('player-fav-btn').querySelector('svg');
    svg.setAttribute('fill', fav ? 'var(--deck-b)' : 'none');
    svg.setAttribute('stroke', fav ? 'var(--deck-b)' : 'currentColor');
  }

  function setPlayingIcons(playing) {
    const pauseSvg = '<rect x="6" y="4" width="4" height="16" rx="1"/><rect x="14" y="4" width="4" height="16" rx="1"/>';
    const playSvg = '<polygon points="6 4 20 12 6 20"/>';
    $('icon-play-main').innerHTML = playing ? pauseSvg : playSvg;
    $('icon-play-mini').innerHTML = playing ? pauseSvg : playSvg;
    $('hero-art-wrap').classList.toggle('playing', playing);
    $('deck-a-play').textContent = playing ? 'PAUSE' : 'PLAY';
  }

  function togglePlay() {
    if (!mainDeck.track) {
      if (state.library.tracks.length) playTrack(state.library.tracks[0], state.library.tracks);
      return;
    }
    if (mainDeck.audio.paused) mainDeck.play();
    else mainDeck.pause();
  }

  function playPrev() {
    if (!mainDeck.track) return;
    if (mainDeck.audio.currentTime > 3) { mainDeck.seek(0); return; }
    if (!state.queue.length) return;
    const idx = (state.queueIndex - 1 + state.queue.length) % state.queue.length;
    playTrack(state.queue[idx]);
  }

  function playNext() {
    if (!state.queue.length) return;
    let idx = state.queueIndex + 1;
    if (state.shuffle && state.queue.length > 1) {
      idx = Math.floor(Math.random() * state.queue.length);
    } else if (idx >= state.queue.length) {
      if (state.repeat) idx = 0;
      else return;
    }
    playTrack(state.queue[idx]);
  }

  function updateMediaSession(track) {
    if (!('mediaSession' in navigator) || !track) return;
    navigator.mediaSession.metadata = new MediaMetadata({
      title: track.title,
      artist: track.artist || 'SpinDeck',
      album: track.album || 'SpinDeck',
      artwork: track.artworkPath ? [{ src: artSrc(track), sizes: '512x512', type: 'image/jpeg' }] : []
    });
    navigator.mediaSession.setActionHandler('play', () => mainDeck.play());
    navigator.mediaSession.setActionHandler('pause', () => mainDeck.pause());
    navigator.mediaSession.setActionHandler('previoustrack', playPrev);
    navigator.mediaSession.setActionHandler('nexttrack', playNext);
  }

  mainDeck.audio.addEventListener('play', () => setPlayingIcons(true));
  mainDeck.audio.addEventListener('pause', () => setPlayingIcons(false));
  mainDeck.audio.addEventListener('ended', () => {
    if (state.repeat && state.queue.length === 1) {
      mainDeck.seek(0);
      mainDeck.play();
    } else playNext();
  });

  $('hero-art-wrap').onclick = togglePlay;
  $('btn-play').onclick = togglePlay;
  $('mini-play').onclick = (e) => { e.stopPropagation(); togglePlay(); };
  $('btn-prev').onclick = playPrev;
  $('btn-next').onclick = playNext;
  $('mini-next').onclick = (e) => { e.stopPropagation(); playNext(); };

  $('btn-shuffle').onclick = () => {
    state.shuffle = !state.shuffle;
    $('btn-shuffle').classList.toggle('active', state.shuffle);
  };
  $('btn-repeat').onclick = () => {
    state.repeat = !state.repeat;
    $('btn-repeat').classList.toggle('active', state.repeat);
  };

  $('player-seek').oninput = (e) => {
    const dur = mainDeck.audio.duration || 0;
    mainDeck.seek((Number(e.target.value) / 1000) * dur);
  };

  $('player-fav-btn').onclick = async () => {
    if (!mainDeck.track) return;
    state.library.favorites = await window.spinDeck.toggleFavorite(mainDeck.track.id);
    updateFavUI();
    renderLibrary();
  };

  $('player-edit-btn').onclick = () => {
    if (mainDeck.track) openEditModal(mainDeck.track);
  };

  // FX & AI Sheet (drives Deck A directly!)
  $('btn-open-fx').onclick = () => openSheet('fx-sheet');
  $('player-reverb').oninput = (e) => {
    $('player-reverb-val').textContent = `${e.target.value}%`;
    $('deck-a-reverb').value = e.target.value;
    $('deck-a-reverb-val').textContent = `${e.target.value}%`;
    mainDeck.setReverb(Number(e.target.value) / 100);
  };
  $('player-bass').oninput = (e) => {
    $('player-bass-val').textContent = `${e.target.value} dB`;
    $('eq-a-low').value = e.target.value;
    mainDeck.setEQ('low', Number(e.target.value));
  };
  $('player-ai-toggle').onclick = () => {
    const next = !mainDeck.aiEnabled;
    mainDeck.setAI(next);
    $('player-ai-toggle').textContent = next ? 'ON' : 'OFF';
    $('player-ai-toggle').classList.toggle('pill-green', next);
    $('deck-a-ai').classList.toggle('pill-green', next);
  };
  document.querySelectorAll('[data-player-stem]').forEach((btn) => {
    btn.onclick = () => {
      const mode = btn.dataset.playerStem;
      document.querySelectorAll('[data-player-stem]').forEach((b) => b.classList.toggle('active', b === btn));
      document.querySelectorAll('[data-deck-stem^="A:"]').forEach((b) => b.classList.toggle('active', b.dataset.deckStem === `A:${mode}`));
      mainDeck.setStemMode(mode);
    };
  });

  // Queue Sheet
  $('btn-open-queue').onclick = () => {
    const list = $('queue-list');
    list.innerHTML = '';
    if (!state.queue.length) {
      list.innerHTML = `<div class="empty-state"><p>Queue is empty. Play a song from Library.</p></div>`;
    } else {
      state.queue.forEach((t, idx) => {
        const row = document.createElement('div');
        row.className = 'track-row';
        row.style.borderColor = idx === state.queueIndex ? 'rgba(0,214,255,0.45)' : '';
        row.innerHTML = `
          <img class="track-thumb" src="${esc(artSrc(t))}" alt="" onerror="this.src='${FALLBACK_ART}'" />
          <div class="track-meta">
            <div class="title">${esc(t.title)}</div>
            <div class="sub">${esc(t.artist || 'Unknown Artist')}</div>
          </div>
        `;
        row.onclick = () => { playTrack(t); closeSheet('queue-sheet'); };
        list.appendChild(row);
      });
    }
    openSheet('queue-sheet');
  };

  // --- DJ Deck Wiring ---
  function updateSyncBadge() {
    const bpmA = state.bpmBase.A * engine.deckA.audio.playbackRate;
    const bpmB = state.bpmBase.B * engine.deckB.audio.playbackRate;
    $('deck-a-bpm').textContent = `${Math.round(bpmA)} BPM`;
    $('deck-b-bpm').textContent = `${Math.round(bpmB)} BPM`;
    $('dj-sync-badge').classList.toggle('on', Math.abs(bpmA - bpmB) < 0.35 && (engine.deckA.track || engine.deckB.track));
  }

  function wireDeck(id) {
    const deck = id === 'A' ? engine.deckA : engine.deckB;
    const other = id === 'A' ? engine.deckB : engine.deckA;
    const otherId = id === 'A' ? 'B' : 'A';
    const p = id === 'A' ? 'deck-a' : 'deck-b';
    const lo = id.toLowerCase();

    $(`${p}-files`).onclick = async () => {
      const added = await window.spinDeck.importFilesDialog();
      if (added.length) {
        await loadLibrary();
        await loadToDeck(id, added[0]);
      }
    };
    $(`${p}-lib`).onclick = () => { state.libraryTargetDeck = id; switchTab('library'); };
    $(`${p}-play`).onclick = () => {
      if (!deck.track) return showToast(`Load a track into Deck ${id}`);
      if (deck.audio.paused) deck.play(); else deck.pause();
    };
    if (id === 'B') {
      deck.audio.addEventListener('play', () => { $('deck-b-play').textContent = 'PAUSE'; });
      deck.audio.addEventListener('pause', () => { $('deck-b-play').textContent = 'PLAY'; });
    }
    $(`${p}-cue`).onclick = () => {
      if (!deck.track) return;
      if (deck.audio.paused) {
        deck.cueTime = deck.audio.currentTime;
        showToast(`Deck ${id} CUE set at ${fmtTime(deck.cueTime)}`);
      } else {
        deck.seek(deck.cueTime);
      }
    };
    $(`${p}-sync`).onclick = () => {
      const targetRate = (state.bpmBase[otherId] * other.audio.playbackRate) / state.bpmBase[id];
      const clamped = Math.max(0.8, Math.min(1.2, targetRate));
      deck.setRate(clamped);
      $(`${p}-rate`).value = Math.round(clamped * 100);
      $(`${p}-rate-val`).textContent = `${((clamped - 1) * 100 >= 0 ? '+' : '')}${((clamped - 1) * 100).toFixed(1)}%`;
      updateSyncBadge();
      showToast(`Deck ${id} synced`);
    };
    $(`${p}-fx-toggle`).onclick = () => $(`${p}-drawer`).classList.toggle('open');
    $(`${p}-ai`).onclick = () => {
      const next = !deck.aiEnabled;
      deck.setAI(next);
      $(`${p}-ai`).classList.toggle('pill-green', next);
      if (id === 'A') {
        $('player-ai-toggle').textContent = next ? 'ON' : 'OFF';
        $('player-ai-toggle').classList.toggle('pill-green', next);
      }
    };
    $(`${p}-rate`).oninput = (e) => {
      const r = Number(e.target.value) / 100;
      deck.setRate(r);
      const pct = (r - 1) * 100;
      $(`${p}-rate-val`).textContent = `${pct >= 0 ? '+' : ''}${pct.toFixed(1)}%`;
      updateSyncBadge();
    };
    $(`${p}-reset-rate`).onclick = () => {
      deck.setRate(1);
      $(`${p}-rate`).value = 100;
      $(`${p}-rate-val`).textContent = '+0.0%';
      updateSyncBadge();
    };
    $(`${p}-back4`).onclick = () => deck.seek(deck.audio.currentTime - 2.0);
    $(`${p}-fwd4`).onclick = () => deck.seek(deck.audio.currentTime + 2.0);

    $(`${p}-reverb`).oninput = (e) => {
      $(`${p}-reverb-val`).textContent = `${e.target.value}%`;
      deck.setReverb(Number(e.target.value) / 100);
      if (id === 'A') {
        $('player-reverb').value = e.target.value;
        $('player-reverb-val').textContent = `${e.target.value}%`;
      }
    };
    $(`${p}-filter`).oninput = (e) => {
      const v = Number(e.target.value) / 100;
      deck.setFilter(v);
      $(`${p}-filter-val`).textContent = Math.abs(v) < 0.05 ? 'Off' : (v < 0 ? 'LPF' : 'HPF');
    };
    $(`eq-${lo}-low`).oninput = (e) => { deck.setEQ('low', e.target.value); if (id === 'A') { $('player-bass').value = e.target.value; $('player-bass-val').textContent = `${e.target.value} dB`; } };
    $(`eq-${lo}-mid`).oninput = (e) => deck.setEQ('mid', e.target.value);
    $(`eq-${lo}-high`).oninput = (e) => deck.setEQ('high', e.target.value);
    $(`vol-${lo}`).oninput = (e) => deck.setVolume(Number(e.target.value) / 100);

    $(`wave-${lo}`).addEventListener('click', (e) => {
      if (!deck.audio.duration) return;
      const r = e.target.getBoundingClientRect();
      deck.seek(((e.clientX - r.left) / r.width) * deck.audio.duration);
    });

    const jog = $(`jog-${lo}`);
    let drag = false, lastX = 0;
    jog.addEventListener('pointerdown', (e) => { drag = true; lastX = e.clientX; jog.setPointerCapture(e.pointerId); });
    jog.addEventListener('pointermove', (e) => {
      if (!drag || !deck.audio.duration) return;
      const dx = e.clientX - lastX;
      lastX = e.clientX;
      state.jogAngle[id] += dx * 0.04;
      deck.seek(deck.audio.currentTime + dx * 0.06);
    });
    jog.addEventListener('pointerup', () => { drag = false; });
  }
  wireDeck('A');
  wireDeck('B');

  $('dj-load-btn').onclick = () => switchTab('library');
  $('crossfader').oninput = (e) => engine.setCrossfader(Number(e.target.value) / 100);
  $('dj-master-vol').oninput = (e) => {
    engine.masterGain.gain.value = Number(e.target.value) / 100;
    $('dj-master-val').textContent = `${e.target.value}%`;
  };

  document.querySelectorAll('[data-deck-stem]').forEach((btn) => {
    btn.onclick = () => {
      const [id, mode] = btn.dataset.deckStem.split(':');
      document.querySelectorAll(`[data-deck-stem^="${id}:"]`).forEach((b) => b.classList.toggle('active', b === btn));
      if (id === 'A') {
        document.querySelectorAll('[data-player-stem]').forEach((b) => b.classList.toggle('active', b.dataset.playerStem === mode));
      }
      (id === 'A' ? engine.deckA : engine.deckB).setStemMode(mode);
    };
  });

  // --- Real-time Render Loop ---
  function drawWaveform(id, deck, color) {
    const c = $(id);
    const ctx = c.getContext('2d');
    const w = c.width, h = c.height;
    ctx.clearRect(0, 0, w, h);
    const peaks = deck.peaks;
    const prog = deck.track && deck.audio.duration ? deck.audio.currentTime / deck.audio.duration : 0;
    if (!peaks.length) {
      ctx.fillStyle = 'rgba(255,255,255,0.12)';
      ctx.fillRect(0, h / 2 - 1, w, 2);
      return;
    }
    const bw = w / peaks.length;
    for (let i = 0; i < peaks.length; i++) {
      const amp = Math.max(3, peaks[i] * (h - 8));
      ctx.fillStyle = i / peaks.length <= prog ? color : 'rgba(255,255,255,0.20)';
      ctx.fillRect(i * bw, (h - amp) / 2, Math.max(1.5, bw - 1), amp);
    }
    ctx.fillStyle = '#fff';
    ctx.fillRect(prog * w - 1, 0, 2, h);
  }

  function drawJog(id, angle, color) {
    const c = $(id);
    const ctx = c.getContext('2d');
    const cx = c.width / 2, cy = c.height / 2, r = cx - 8;
    ctx.clearRect(0, 0, c.width, c.height);
    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, Math.PI * 2);
    ctx.fillStyle = '#0d1018';
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = color;
    ctx.stroke();

    ctx.strokeStyle = 'rgba(255,255,255,0.07)';
    ctx.lineWidth = 1;
    for (let gr = r - 10; gr > 30; gr -= 10) {
      ctx.beginPath(); ctx.arc(cx, cy, gr, 0, Math.PI * 2); ctx.stroke();
    }

    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(angle);
    ctx.beginPath(); ctx.moveTo(0, -18); ctx.lineTo(0, -r + 6);
    ctx.strokeStyle = '#fff'; ctx.lineWidth = 3; ctx.stroke();
    ctx.restore();

    ctx.beginPath(); ctx.arc(cx, cy, 19, 0, Math.PI * 2);
    ctx.fillStyle = '#181c2a'; ctx.fill();
    ctx.strokeStyle = 'rgba(255,255,255,0.2)'; ctx.lineWidth = 1.5; ctx.stroke();
  }

  function tick() {
    const pa = mainDeck.audio;
    if (mainDeck.track && pa.duration) {
      const ratio = pa.currentTime / pa.duration;
      $('player-seek').value = Math.round(ratio * 1000);
      $('player-current-time').textContent = fmtTime(pa.currentTime);
      $('player-duration').textContent = fmtTime(pa.duration);
      $('mini-progress-line').style.width = `${(ratio * 100).toFixed(2)}%`;
    }
    if (state.activeTab === 'dj') {
      if (!engine.deckA.audio.paused) state.jogAngle.A += 0.045 * engine.deckA.audio.playbackRate;
      if (!engine.deckB.audio.paused) state.jogAngle.B += 0.045 * engine.deckB.audio.playbackRate;
      $('deck-a-time').textContent = `${fmtTime(engine.deckA.audio.currentTime)}/${fmtTime(engine.deckA.audio.duration)}`;
      $('deck-b-time').textContent = `${fmtTime(engine.deckB.audio.currentTime)}/${fmtTime(engine.deckB.audio.duration)}`;
      drawWaveform('wave-a', engine.deckA, '#00d6ff');
      drawWaveform('wave-b', engine.deckB, '#ff4d73');
      drawJog('jog-a', state.jogAngle.A, '#00d6ff');
      drawJog('jog-b', state.jogAngle.B, '#ff4d73');
      $('vu-a').style.width = `${Math.max(4, Math.min(100, engine.deckA.getLevel() * 150))}%`;
      $('vu-b').style.width = `${Math.max(4, Math.min(100, engine.deckB.getLevel() * 150))}%`;
      $('vu-master').style.width = `${Math.max(4, Math.min(100, engine.getMasterLevel() * 150))}%`;
    }
    requestAnimationFrame(tick);
  }
  requestAnimationFrame(tick);

  // --- Imports & Filters ---
  const importFiles = async () => {
    const added = await window.spinDeck.importFilesDialog();
    if (added.length) { showToast(`Imported ${added.length} track(s)`); loadLibrary(); }
  };
  $('player-import-btn').onclick = importFiles;
  $('btn-import-files').onclick = importFiles;
  $('btn-import-folder').onclick = async () => {
    const added = await window.spinDeck.importFolderDialog();
    if (added.length) { showToast(`Imported ${added.length} track(s)`); loadLibrary(); }
  };
  $('btn-open-music-folder').onclick = () => window.spinDeck.openMusicFolder();
  $('btn-clear-cache').onclick = async () => {
    await window.spinDeck.clearCache();
    refreshStorage();
    showToast('Caches cleared safely');
  };
  $('library-search').oninput = renderLibrary;

  document.querySelectorAll('[data-lib-filter]').forEach((btn) => {
    btn.onclick = () => {
      state.activePlaylistId = null;
      state.libFilter = btn.dataset.libFilter;
      $('library-heading').textContent = state.libFilter === 'favorites' ? 'Favorites' : 'Library';
      document.querySelectorAll('[data-lib-filter]').forEach((b) => b.classList.toggle('pill-cyan', b === btn));
      renderPlaylists();
      renderLibrary();
    };
  });

  // Drag & drop audio anywhere
  $('drop-zone').addEventListener('dragover', (e) => e.preventDefault());
  $('drop-zone').addEventListener('drop', async (e) => {
    e.preventDefault();
    const paths = [...e.dataTransfer.files].map((f) => f.path).filter(Boolean);
    if (!paths.length) return;
    const added = await window.spinDeck.importPaths(paths);
    if (added.length) { showToast(`Added ${added.length} track(s)`); loadLibrary(); }
  });

  // --- Metadata Edit Modal ---
  function openEditModal(track) {
    state.editingTrackId = track.id;
    state.editingArtPath = null;
    $('edit-title').value = track.title || '';
    $('edit-artist').value = track.artist || '';
    $('edit-album').value = track.album || '';
    $('edit-art-preview').src = artSrc(track);
    openSheet('edit-modal');
  }
  $('btn-edit-pick-art').onclick = async () => {
    const p = await window.spinDeck.pickImageDialog();
    if (p) { state.editingArtPath = p; $('edit-art-preview').src = `file://${p.replace(/\\/g, '/')}`; }
  };
  $('btn-edit-save').onclick = async () => {
    if (!state.editingTrackId) return;
    const updated = await window.spinDeck.updateMetadata(state.editingTrackId, {
      title: $('edit-title').value,
      artist: $('edit-artist').value,
      album: $('edit-album').value,
      artworkSourcePath: state.editingArtPath
    });
    closeSheet('edit-modal');
    if (mainDeck.track?.id === updated.id) { mainDeck.track = updated; updatePlayerUI(updated); }
    showToast('Saved & updated ID3 tags');
    loadLibrary();
  };

  // --- Playlist Modal ---
  $('btn-new-playlist').onclick = () => { $('playlist-name-input').value = ''; openSheet('playlist-modal'); };
  $('btn-pl-save').onclick = async () => {
    const name = $('playlist-name-input').value.trim();
    if (!name) return;
    await window.spinDeck.createPlaylist(name);
    closeSheet('playlist-modal');
    loadLibrary();
  };

  // --- Downloader Sheet ---
  document.querySelectorAll('[data-dl-mode]').forEach((btn) => {
    btn.onclick = () => {
      const m = btn.dataset.dlMode;
      document.querySelectorAll('[data-dl-mode]').forEach((b) => b.classList.toggle('pill-cyan', b === btn));
      $('dl-mode-search').style.display = m === 'search' ? 'flex' : 'none';
      $('dl-mode-url').style.display = m === 'url' ? 'flex' : 'none';
    };
  });

  window.spinDeck.onDownloadProgress((p) => {
    $('dl-progress-box').style.display = 'flex';
    $('dl-progress-label').textContent = p.message || p.phase;
    const pct = Math.round((p.progress || 0) * 100);
    $('dl-progress-fill').style.width = `${pct}%`;
    $('dl-progress-stats').textContent = p.totalMB > 0
      ? `${p.receivedMB.toFixed(1)} / ${p.totalMB.toFixed(1)} MB (${pct}%)`
      : `${pct}%`;
    if (p.phase === 'completed') {
      showToast(p.message || 'Download complete!');
      loadLibrary();
      setTimeout(() => { $('dl-progress-box').style.display = 'none'; }, 2600);
    }
  });

  async function runSmartSearch(override) {
    const q = (override ?? $('dl-search-input').value).trim();
    if (!q) return;
    state.lastSearchQuery = q;
    $('dl-search-input').value = q;
    $('dl-results-container').innerHTML = `<div class="empty-state"><p>Searching Deezer, iTunes & Albumaty...</p></div>`;
    $('dl-did-you-mean').style.display = 'none';
    try {
      const res = await window.spinDeck.smartSearch(q);
      if (res.didYouMean) {
        $('dl-dym-text').textContent = res.didYouMean;
        $('dl-did-you-mean').style.display = 'flex';
        $('btn-dym-apply').onclick = () => runSmartSearch(res.didYouMean.split('—')[0].trim());
      }
      renderSearchResults(res);
    } catch (err) {
      $('dl-results-container').innerHTML = `<div class="empty-state"><p>Search failed: ${esc(err.message)}</p></div>`;
    }
  }

  function renderSearchResults({ albumaty = [], official = [] }) {
    const wrap = $('dl-results-container');
    wrap.innerHTML = '';
    const addHeader = (txt) => {
      const d = document.createElement('div');
      d.style.cssText = 'font-size:11px;font-weight:800;letter-spacing:0.08em;color:rgba(255,255,255,0.5);margin-top:6px;text-transform:uppercase';
      d.textContent = txt;
      wrap.appendChild(d);
    };
    if (albumaty.length) {
      addHeader(`Direct Downloads (Albumaty — ${albumaty.length})`);
      for (const item of albumaty) {
        const card = document.createElement('div');
        card.className = 'dl-card';
        card.innerHTML = `
          <div style="display:flex;align-items:center;gap:10px;min-width:0">
            <img class="track-thumb" src="${esc(item.artworkUrl || FALLBACK_ART)}" alt="" onerror="this.src='${FALLBACK_ART}'" />
            <div style="min-width:0">
              <div style="font-size:13.5px;font-weight:700">${esc(item.title)}${item.isBestMatch ? '<span class="badge-best">BEST</span>' : ''}</div>
              <div style="font-size:11.5px;color:var(--text-dim)">${esc(item.artist || 'Albumaty MP3')}${item.durationSeconds ? ` · ${fmtTime(item.durationSeconds)}` : ''}</div>
            </div>
          </div>
          <button class="pill-btn pill-green" style="padding:5px 12px">Download</button>
        `;
        card.querySelector('button').onclick = async () => {
          try { await window.spinDeck.downloadAlbumaty(item); }
          catch (err) { showToast(err.message); $('dl-progress-box').style.display = 'none'; }
        };
        wrap.appendChild(card);
      }
    }
    if (official.length) {
      addHeader(`Official Matches (Deezer / iTunes — ${official.length})`);
      for (const track of official) {
        const card = document.createElement('div');
        card.className = 'dl-card';
        card.innerHTML = `
          <div style="display:flex;align-items:center;gap:10px;min-width:0">
            <img class="track-thumb" src="${esc(track.artworkUrl || FALLBACK_ART)}" alt="" onerror="this.src='${FALLBACK_ART}'" />
            <div style="min-width:0">
              <div style="font-size:13.5px;font-weight:700">${esc(track.title)}</div>
              <div style="font-size:11.5px;color:var(--text-dim)">${esc(track.artist)}${track.durationSeconds ? ` · ${fmtTime(track.durationSeconds)}` : ''}</div>
            </div>
          </div>
          <button class="pill-btn pill-cyan" style="padding:5px 12px">Download</button>
        `;
        card.querySelector('button').onclick = async () => {
          try { await window.spinDeck.downloadOfficial(track, state.lastSearchQuery); }
          catch (err) { showToast(err.message); $('dl-progress-box').style.display = 'none'; }
        };
        wrap.appendChild(card);
      }
    }
    if (!albumaty.length && !official.length) {
      wrap.innerHTML = `<div class="empty-state"><p>No matches found. Try fewer words or the artist name.</p></div>`;
    }
  }

  $('btn-dl-search').onclick = () => runSmartSearch();
  $('dl-search-input').addEventListener('keydown', (e) => { if (e.key === 'Enter') runSmartSearch(); });
  $('btn-dl-url').onclick = async () => {
    const url = $('dl-url-input').value.trim();
    if (!url) return;
    try { await window.spinDeck.downloadUrl(url); }
    catch (err) { showToast(err.message); $('dl-progress-box').style.display = 'none'; }
  };

  // Keyboard shortcuts
  document.addEventListener('keydown', (e) => {
    if (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA') return;
    if (e.code === 'Space') { e.preventDefault(); togglePlay(); }
    if (e.ctrlKey && e.code === 'ArrowRight') { e.preventDefault(); playNext(); }
    if (e.ctrlKey && e.code === 'ArrowLeft') { e.preventDefault(); playPrev(); }
  });

  // Boot
  loadLibrary();
})();
