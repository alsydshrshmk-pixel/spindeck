(() => {
  const engine = new window.SpinDeckAudioEngine();
  const FALLBACK_ART = '../../assets/icon.png';

  const state = {
    library: { tracks: [], playlists: [], favorites: [] },
    activeView: 'player',
    libFilter: 'all',
    activePlaylistId: null,
    queue: [],
    queueIndex: -1,
    shuffle: false,
    repeat: false,
    editingTrackId: null,
    editingArtPath: null,
    lastSearchQuery: '',
    jogAngle: { A: 0, B: 0 }
  };

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const artSrc = (track) => (track && track.artworkPath ? `file://${track.artworkPath.replace(/\\/g, '/')}` : FALLBACK_ART);

  function fmtTime(sec) {
    const s = Math.max(0, Math.floor(sec || 0));
    const m = Math.floor(s / 60);
    return `${m}:${String(s % 60).padStart(2, '0')}`;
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
    toastTimer = setTimeout(() => el.classList.remove('show'), 2600);
  }

  // --- Navigation ---
  function switchView(name) {
    state.activeView = name;
    document.querySelectorAll('.nav-btn[data-view]').forEach((b) => b.classList.toggle('active', b.dataset.view === name));
    document.querySelectorAll('.view').forEach((v) => v.classList.toggle('active', v.id === `view-${name}`));
    if (name === 'library') refreshStorage();
  }

  document.querySelectorAll('.nav-btn[data-view]').forEach((btn) => {
    btn.addEventListener('click', () => switchView(btn.dataset.view));
  });
  $('mini-open-player').addEventListener('click', () => switchView('player'));

  // --- Library Loading & Rendering ---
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
    const wrap = $('sidebar-playlist-list');
    wrap.innerHTML = '';
    for (const pl of state.library.playlists) {
      const btn = document.createElement('button');
      btn.className = `nav-btn ${state.activePlaylistId === pl.id ? 'active' : ''}`;
      btn.style.fontSize = '12.5px';
      btn.style.padding = '7px 10px';
      btn.innerHTML = `<span style="flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(pl.name)}</span><span style="font-size:11px;color:var(--text-muted)">${pl.trackIds.length}</span>`;
      btn.onclick = () => {
        state.activePlaylistId = pl.id;
        $('library-heading').textContent = pl.name;
        switchView('library');
        renderPlaylists();
        renderLibrary();
      };
      wrap.appendChild(btn);
    }
  }

  function renderLibrary() {
    const tbody = $('library-tbody');
    const tracks = getFilteredTracks();
    tbody.innerHTML = '';

    if (!tracks.length) {
      tbody.innerHTML = `<tr><td colspan="4"><div class="empty-state"><h3>No tracks yet</h3><p>Import audio files or download songs from the Smart Downloader tab.</p></div></td></tr>`;
      return;
    }

    const favSet = new Set(state.library.favorites);
    for (const track of tracks) {
      const tr = document.createElement('tr');
      tr.className = 'track-row';
      tr.innerHTML = `
        <td>
          <div class="track-cell-main">
            <img class="track-thumb" src="${esc(artSrc(track))}" alt="" onerror="this.src='${FALLBACK_ART}'" />
            <div>
              <div class="track-title-txt">${esc(track.title)}</div>
              <div class="track-sub-txt">${esc(track.artist || 'Unknown Artist')}</div>
            </div>
          </div>
        </td>
        <td style="color:var(--text-secondary)">${esc(track.album || '—')}</td>
        <td style="color:var(--text-secondary);font-variant-numeric:tabular-nums">${track.duration ? fmtTime(track.duration) : '—'}</td>
        <td>
          <div class="row-actions">
            <button class="btn btn-sm btn-primary" data-act="play">Play</button>
            <button class="btn btn-sm" data-act="deckA" style="color:var(--deck-a)">A</button>
            <button class="btn btn-sm" data-act="deckB" style="color:var(--deck-b)">B</button>
            <button class="btn btn-sm" data-act="fav">${favSet.has(track.id) ? '★' : '☆'}</button>
            <button class="btn btn-sm" data-act="edit">Edit</button>
            <button class="btn btn-sm" data-act="reveal" title="Show in Explorer">Folder</button>
            <button class="btn btn-sm btn-danger" data-act="del">×</button>
          </div>
        </td>
      `;
      tr.querySelector('[data-act="play"]').onclick = () => playTrack(track, tracks);
      tr.querySelector('[data-act="deckA"]').onclick = () => loadToDeck('A', track);
      tr.querySelector('[data-act="deckB"]').onclick = () => loadToDeck('B', track);
      tr.querySelector('[data-act="fav"]').onclick = async () => {
        state.library.favorites = await window.spinDeck.toggleFavorite(track.id);
        renderLibrary();
        updateFavButton();
      };
      tr.querySelector('[data-act="edit"]').onclick = () => openEditModal(track);
      tr.querySelector('[data-act="reveal"]').onclick = () => window.spinDeck.revealInFolder(track.filePath);
      tr.querySelector('[data-act="del"]').onclick = async () => {
        await window.spinDeck.deleteTrack(track.id, false);
        showToast(`Removed "${track.title}"`);
        loadLibrary();
      };
      tbody.appendChild(tr);
    }
  }

  // --- Player Logic ---
  async function playTrack(track, queueList = null) {
    if (queueList) state.queue = [...queueList];
    else if (!state.queue.some((t) => t.id === track.id)) state.queue = [track, ...state.queue];
    state.queueIndex = state.queue.findIndex((t) => t.id === track.id);

    await engine.player.loadTrack(track);
    await engine.player.play().catch((err) => showToast(`Playback error: ${err.message}`));

    updatePlayerUI(track);
    updateMediaSession(track);
  }

  function updatePlayerUI(track) {
    const src = artSrc(track);
    $('player-title').textContent = track ? track.title : 'Select a track';
    $('player-artist').textContent = track ? (track.artist || 'Unknown Artist') : 'SpinDeck Library';
    $('player-art').src = src;
    $('player-backdrop').style.backgroundImage = track ? `url("${src}")` : 'none';
    $('mini-title').textContent = track ? track.title : 'Not Playing';
    $('mini-artist').textContent = track ? (track.artist || 'Unknown Artist') : 'Select a song to start';
    $('mini-art').src = src;
    updateFavButton();
  }

  function updateFavButton() {
    const t = engine.player.track;
    const isFav = t && state.library.favorites.includes(t.id);
    $('player-fav-btn').classList.toggle('on', !!isFav);
    $('player-fav-btn').textContent = isFav ? '★ Favorited' : 'Favorite';
  }

  function updatePlayIcons(playing) {
    const pauseSvg = '<rect x="6" y="4" width="4" height="16"/><rect x="14" y="4" width="4" height="16"/>';
    const playSvg = '<polygon points="6 4 20 12 6 20"/>';
    $('icon-play-main').innerHTML = playing ? pauseSvg : playSvg;
    $('icon-play-mini').innerHTML = playing ? pauseSvg : playSvg;
  }

  function togglePlay() {
    if (!engine.player.track) {
      if (state.library.tracks.length) playTrack(state.library.tracks[0], state.library.tracks);
      return;
    }
    if (engine.player.audio.paused) engine.player.play();
    else engine.player.pause();
  }

  function playPrev() {
    if (!engine.player.track) return;
    if (engine.player.audio.currentTime > 3) {
      engine.player.seek(0);
      return;
    }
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
    navigator.mediaSession.setActionHandler('play', () => engine.player.play());
    navigator.mediaSession.setActionHandler('pause', () => engine.player.pause());
    navigator.mediaSession.setActionHandler('previoustrack', playPrev);
    navigator.mediaSession.setActionHandler('nexttrack', playNext);
  }

  engine.player.audio.addEventListener('play', () => updatePlayIcons(true));
  engine.player.audio.addEventListener('pause', () => updatePlayIcons(false));
  engine.player.audio.addEventListener('ended', () => {
    if (state.repeat && state.queue.length === 1) {
      engine.player.seek(0);
      engine.player.play();
    } else playNext();
  });

  $('btn-play').onclick = togglePlay;
  $('mini-play').onclick = togglePlay;
  $('btn-prev').onclick = playPrev;
  $('mini-prev').onclick = playPrev;
  $('btn-next').onclick = playNext;
  $('mini-next').onclick = playNext;

  $('btn-shuffle').onclick = () => {
    state.shuffle = !state.shuffle;
    $('btn-shuffle').classList.toggle('active', state.shuffle);
  };
  $('btn-repeat').onclick = () => {
    state.repeat = !state.repeat;
    $('btn-repeat').classList.toggle('active', state.repeat);
  };
  $('player-seek').oninput = (e) => {
    const dur = engine.player.audio.duration || 0;
    engine.player.seek((Number(e.target.value) / 1000) * dur);
  };
  $('mini-vol').oninput = (e) => {
    const v = Number(e.target.value) / 100;
    engine.player.setVolume(v);
    engine.masterGain.gain.value = v;
    $('dj-master-vol').value = e.target.value;
  };
  $('player-reverb').oninput = (e) => {
    $('player-reverb-val').textContent = `${e.target.value}%`;
    engine.player.setReverb(Number(e.target.value) / 100);
  };
  $('player-bass').oninput = (e) => {
    $('player-bass-val').textContent = `${e.target.value} dB`;
    engine.player.setEQ('low', Number(e.target.value));
  };
  $('player-ai-toggle').onclick = () => {
    const next = !engine.player.aiEnabled;
    engine.player.setAI(next);
    $('player-ai-toggle').classList.toggle('on', next);
  };
  $('player-fav-btn').onclick = async () => {
    if (!engine.player.track) return;
    state.library.favorites = await window.spinDeck.toggleFavorite(engine.player.track.id);
    updateFavButton();
    renderLibrary();
  };
  document.querySelectorAll('[data-player-stem]').forEach((btn) => {
    btn.onclick = () => {
      document.querySelectorAll('[data-player-stem]').forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      engine.player.setStemMode(btn.dataset.playerStem);
    };
  });

  // --- DJ Booth Controls ---
  async function loadToDeck(id, track) {
    const deck = id === 'A' ? engine.deckA : engine.deckB;
    const p = id === 'A' ? 'deck-a' : 'deck-b';
    await deck.loadTrack(track);
    $(`${p}-title`).textContent = track.title;
    $(`${p}-artist`).textContent = track.artist || 'Unknown Artist';
    showToast(`Loaded "${track.title}" to Deck ${id}`);
    switchView('dj');
  }

  function wireDeck(id) {
    const deck = id === 'A' ? engine.deckA : engine.deckB;
    const p = id === 'A' ? 'deck-a' : 'deck-b';
    const lo = id.toLowerCase();

    $(`${p}-load-btn`).onclick = () => {
      switchView('library');
      showToast(`Pick any track and click "${id}" to load it to Deck ${id}`);
    };
    $(`${p}-play`).onclick = () => {
      if (!deck.track) return showToast(`Load a track into Deck ${id} first`);
      if (deck.audio.paused) deck.play();
      else deck.pause();
    };
    deck.audio.addEventListener('play', () => { $(`${p}-play`).textContent = 'PAUSE'; });
    deck.audio.addEventListener('pause', () => { $(`${p}-play`).textContent = 'PLAY'; });

    $(`${p}-cue`).onclick = () => {
      if (!deck.track) return;
      if (deck.audio.paused) {
        deck.cueTime = deck.audio.currentTime;
        showToast(`Deck ${id} CUE set at ${fmtTime(deck.cueTime)}`);
      } else {
        deck.seek(deck.cueTime);
      }
    };
    $(`${p}-ai`).onclick = () => {
      const next = !deck.aiEnabled;
      deck.setAI(next);
      $(`${p}-ai`).classList.toggle('btn-emerald', next);
    };
    $(`${p}-rate`).oninput = (e) => {
      const r = Number(e.target.value) / 100;
      deck.setRate(r);
      $(`${p}-rate-val`).textContent = `${r.toFixed(2)}x`;
    };
    $(`${p}-reverb`).oninput = (e) => {
      $(`${p}-reverb-val`).textContent = `${e.target.value}%`;
      deck.setReverb(Number(e.target.value) / 100);
    };
    $(`${p}-filter`).oninput = (e) => {
      const v = Number(e.target.value) / 100;
      deck.setFilter(v);
      $(`${p}-filter-val`).textContent = Math.abs(v) < 0.05 ? 'Off' : (v < 0 ? 'LPF' : 'HPF');
    };
    $(`eq-${lo}-high`).oninput = (e) => deck.setEQ('high', e.target.value);
    $(`eq-${lo}-mid`).oninput = (e) => deck.setEQ('mid', e.target.value);
    $(`eq-${lo}-low`).oninput = (e) => deck.setEQ('low', e.target.value);
    $(`vol-${lo}`).oninput = (e) => deck.setVolume(Number(e.target.value) / 100);

    // Waveform scrub
    $(`wave-${lo}`).addEventListener('click', (e) => {
      if (!deck.audio.duration) return;
      const rect = e.target.getBoundingClientRect();
      deck.seek(((e.clientX - rect.left) / rect.width) * deck.audio.duration);
    });

    // Jog wheel scratch/nudge
    const jog = $(`jog-${lo}`);
    let dragging = false;
    let lastX = 0;
    jog.addEventListener('pointerdown', (e) => { dragging = true; lastX = e.clientX; jog.setPointerCapture(e.pointerId); });
    jog.addEventListener('pointermove', (e) => {
      if (!dragging || !deck.audio.duration) return;
      const dx = e.clientX - lastX;
      lastX = e.clientX;
      state.jogAngle[id] += dx * 0.04;
      deck.seek(deck.audio.currentTime + dx * 0.06);
    });
    jog.addEventListener('pointerup', () => { dragging = false; });
  }
  wireDeck('A');
  wireDeck('B');

  document.querySelectorAll('[data-deck-stem]').forEach((btn) => {
    btn.onclick = () => {
      const [id, mode] = btn.dataset.deckStem.split(':');
      document.querySelectorAll(`[data-deck-stem^="${id}:"]`).forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      (id === 'A' ? engine.deckA : engine.deckB).setStemMode(mode);
    };
  });

  $('crossfader').oninput = (e) => engine.setCrossfader(Number(e.target.value) / 100);
  $('dj-master-vol').oninput = (e) => {
    const v = Number(e.target.value) / 100;
    engine.masterGain.gain.value = v;
    $('mini-vol').value = e.target.value;
  };

  // --- Animation Loop (Real-time Player Scrubber + Waveforms + Jog Wheels + VU) ---
  function drawWaveform(canvasId, deck, color) {
    const c = $(canvasId);
    const ctx = c.getContext('2d');
    const w = c.width;
    const h = c.height;
    ctx.clearRect(0, 0, w, h);
    const peaks = deck.peaks;
    const dur = deck.audio.duration || 1;
    const progress = deck.track ? deck.audio.currentTime / dur : 0;

    if (!peaks.length) {
      ctx.fillStyle = 'rgba(255,255,255,0.12)';
      ctx.fillRect(0, h / 2 - 1, w, 2);
      return;
    }
    const barW = w / peaks.length;
    for (let i = 0; i < peaks.length; i++) {
      const x = i * barW;
      const amp = Math.max(3, peaks[i] * (h - 10));
      ctx.fillStyle = i / peaks.length <= progress ? color : 'rgba(255,255,255,0.2)';
      ctx.fillRect(x, (h - amp) / 2, Math.max(1.5, barW - 1), amp);
    }
    const px = progress * w;
    ctx.fillStyle = '#fff';
    ctx.fillRect(px - 1, 0, 2, h);
  }

  function drawJog(canvasId, angle, color) {
    const c = $(canvasId);
    const ctx = c.getContext('2d');
    const cx = c.width / 2;
    const cy = c.height / 2;
    const r = cx - 8;
    ctx.clearRect(0, 0, c.width, c.height);

    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, Math.PI * 2);
    ctx.fillStyle = '#12121a';
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = color;
    ctx.stroke();

    // Grooves
    ctx.strokeStyle = 'rgba(255,255,255,0.06)';
    ctx.lineWidth = 1;
    for (let gr = r - 10; gr > 32; gr -= 10) {
      ctx.beginPath();
      ctx.arc(cx, cy, gr, 0, Math.PI * 2);
      ctx.stroke();
    }

    // Rotating marker
    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(angle);
    ctx.beginPath();
    ctx.moveTo(0, -18);
    ctx.lineTo(0, -r + 6);
    ctx.strokeStyle = '#fff';
    ctx.lineWidth = 3;
    ctx.stroke();
    ctx.restore();

    ctx.beginPath();
    ctx.arc(cx, cy, 20, 0, Math.PI * 2);
    ctx.fillStyle = '#1d1d29';
    ctx.fill();
    ctx.lineWidth = 1.5;
    ctx.strokeStyle = 'rgba(255,255,255,0.18)';
    ctx.stroke();
  }

  function tick() {
    // Player progress (always real-time!)
    const pAudio = engine.player.audio;
    if (engine.player.track && pAudio.duration) {
      const ratio = pAudio.currentTime / pAudio.duration;
      $('player-seek').value = Math.round(ratio * 1000);
      $('player-current-time').textContent = fmtTime(pAudio.currentTime);
      $('player-duration').textContent = fmtTime(pAudio.duration);
      $('mini-time').textContent = `${fmtTime(pAudio.currentTime)} / ${fmtTime(pAudio.duration)}`;
      $('mini-progress-line').style.width = `${(ratio * 100).toFixed(2)}%`;
    }

    // DJ visuals when visible
    if (state.activeView === 'dj') {
      if (!engine.deckA.audio.paused) state.jogAngle.A += 0.045 * engine.deckA.audio.playbackRate;
      if (!engine.deckB.audio.paused) state.jogAngle.B += 0.045 * engine.deckB.audio.playbackRate;
      drawWaveform('wave-a', engine.deckA, '#38bdf8');
      drawWaveform('wave-b', engine.deckB, '#fb923c');
      drawJog('jog-a', state.jogAngle.A, '#38bdf8');
      drawJog('jog-b', state.jogAngle.B, '#fb923c');
      $('vu-a').style.height = `${Math.max(4, Math.min(100, engine.deckA.getLevel() * 140))}%`;
      $('vu-b').style.height = `${Math.max(4, Math.min(100, engine.deckB.getLevel() * 140))}%`;
      $('vu-master').style.height = `${Math.max(4, Math.min(100, engine.getMasterLevel() * 140))}%`;
    }
    requestAnimationFrame(tick);
  }
  requestAnimationFrame(tick);

  // --- Library Actions ---
  $('btn-import-files').onclick = async () => {
    const added = await window.spinDeck.importFilesDialog();
    if (added.length) { showToast(`Imported ${added.length} track(s)`); loadLibrary(); }
  };
  $('btn-sidebar-import').onclick = $('btn-import-files').onclick;
  $('btn-import-folder').onclick = async () => {
    const added = await window.spinDeck.importFolderDialog();
    if (added.length) { showToast(`Imported ${added.length} track(s)`); loadLibrary(); }
  };
  $('btn-open-music-folder').onclick = () => window.spinDeck.openMusicFolder();
  $('btn-clear-cache').onclick = async () => {
    await window.spinDeck.clearCache();
    refreshStorage();
    showToast('Cache cleared');
  };
  $('library-search').oninput = renderLibrary;

  document.querySelectorAll('[data-lib-filter]').forEach((btn) => {
    btn.onclick = () => {
      state.activePlaylistId = null;
      state.libFilter = btn.dataset.libFilter;
      $('library-heading').textContent = state.libFilter === 'favorites' ? 'Favorites' : 'Library';
      document.querySelectorAll('[data-lib-filter]').forEach((b) => b.classList.toggle('btn-primary', b === btn));
      renderPlaylists();
      renderLibrary();
    };
  });

  // Drag & Drop audio files anywhere on app
  const dropZone = $('drop-zone');
  dropZone.addEventListener('dragover', (e) => { e.preventDefault(); });
  dropZone.addEventListener('drop', async (e) => {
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
    $('edit-modal').classList.add('open');
  }
  $('btn-edit-pick-art').onclick = async () => {
    const imgPath = await window.spinDeck.pickImageDialog();
    if (imgPath) {
      state.editingArtPath = imgPath;
      $('edit-art-preview').src = `file://${imgPath.replace(/\\/g, '/')}`;
    }
  };
  $('btn-edit-cancel').onclick = () => $('edit-modal').classList.remove('open');
  $('btn-edit-save').onclick = async () => {
    if (!state.editingTrackId) return;
    const updated = await window.spinDeck.updateMetadata(state.editingTrackId, {
      title: $('edit-title').value,
      artist: $('edit-artist').value,
      album: $('edit-album').value,
      artworkSourcePath: state.editingArtPath
    });
    $('edit-modal').classList.remove('open');
    if (engine.player.track?.id === updated.id) {
      engine.player.track = updated;
      updatePlayerUI(updated);
    }
    showToast('Updated metadata & ID3 tags');
    loadLibrary();
  };

  // --- Playlist Modal ---
  $('btn-new-playlist').onclick = () => {
    $('playlist-name-input').value = '';
    $('playlist-modal').classList.add('open');
  };
  $('btn-pl-cancel').onclick = () => $('playlist-modal').classList.remove('open');
  $('btn-pl-save').onclick = async () => {
    const name = $('playlist-name-input').value.trim();
    if (!name) return;
    await window.spinDeck.createPlaylist(name);
    $('playlist-modal').classList.remove('open');
    loadLibrary();
  };

  // --- Downloader ---
  document.querySelectorAll('[data-dl-mode]').forEach((btn) => {
    btn.onclick = () => {
      const mode = btn.dataset.dlMode;
      document.querySelectorAll('[data-dl-mode]').forEach((b) => b.classList.toggle('btn-primary', b === btn));
      $('dl-mode-search').style.display = mode === 'search' ? 'block' : 'none';
      $('dl-mode-url').style.display = mode === 'url' ? 'block' : 'none';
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
      setTimeout(() => { $('dl-progress-box').style.display = 'none'; }, 3200);
    }
  });

  async function runSmartSearch(queryOverride) {
    const q = (queryOverride ?? $('dl-search-input').value).trim();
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

    if (albumaty.length) {
      const hdr = document.createElement('div');
      hdr.className = 'dl-section-title';
      hdr.textContent = `Direct Downloads (Albumaty — ${albumaty.length})`;
      wrap.appendChild(hdr);

      const grid = document.createElement('div');
      grid.className = 'dl-grid';
      for (const item of albumaty) {
        const card = document.createElement('div');
        card.className = 'dl-card';
        card.innerHTML = `
          <div class="dl-card-left">
            <img class="track-thumb" src="${esc(item.artworkUrl || FALLBACK_ART)}" alt="" onerror="this.src='${FALLBACK_ART}'" />
            <div>
              <div class="track-title-txt">${esc(item.title)}${item.isBestMatch ? '<span class="badge-best">BEST</span>' : ''}</div>
              <div class="track-sub-txt">${esc(item.artist || 'Albumaty MP3')}${item.durationSeconds ? ` · ${fmtTime(item.durationSeconds)}` : ''}</div>
            </div>
          </div>
          <button class="btn btn-sm btn-emerald">Download</button>
        `;
        card.querySelector('button').onclick = async () => {
          try {
            await window.spinDeck.downloadAlbumaty(item);
          } catch (err) {
            showToast(`Download failed: ${err.message}`);
            $('dl-progress-box').style.display = 'none';
          }
        };
        grid.appendChild(card);
      }
      wrap.appendChild(grid);
    }

    if (official.length) {
      const hdr = document.createElement('div');
      hdr.className = 'dl-section-title';
      hdr.textContent = `Official Catalog Matches (Deezer / iTunes — ${official.length})`;
      wrap.appendChild(hdr);

      const grid = document.createElement('div');
      grid.className = 'dl-grid';
      for (const track of official) {
        const card = document.createElement('div');
        card.className = 'dl-card';
        card.innerHTML = `
          <div class="dl-card-left">
            <img class="track-thumb" src="${esc(track.artworkUrl || FALLBACK_ART)}" alt="" onerror="this.src='${FALLBACK_ART}'" />
            <div>
              <div class="track-title-txt">${esc(track.title)}</div>
              <div class="track-sub-txt">${esc(track.artist)}${track.durationSeconds ? ` · ${fmtTime(track.durationSeconds)}` : ''}</div>
            </div>
          </div>
          <button class="btn btn-sm btn-primary">Find & Download</button>
        `;
        card.querySelector('button').onclick = async () => {
          try {
            await window.spinDeck.downloadOfficial(track, state.lastSearchQuery);
          } catch (err) {
            showToast(err.message);
            $('dl-progress-box').style.display = 'none';
          }
        };
        grid.appendChild(card);
      }
      wrap.appendChild(grid);
    }

    if (!albumaty.length && !official.length) {
      wrap.innerHTML = `<div class="empty-state"><h3>No matches found</h3><p>Try typing the artist name or fewer words.</p></div>`;
    }
  }

  $('btn-dl-search').onclick = () => runSmartSearch();
  $('dl-search-input').addEventListener('keydown', (e) => { if (e.key === 'Enter') runSmartSearch(); });
  $('btn-dl-url').onclick = async () => {
    const url = $('dl-url-input').value.trim();
    if (!url) return;
    try {
      await window.spinDeck.downloadUrl(url);
    } catch (err) {
      showToast(`Download failed: ${err.message}`);
      $('dl-progress-box').style.display = 'none';
    }
  };

  // --- Keyboard Shortcuts ---
  document.addEventListener('keydown', (e) => {
    if (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA') return;
    if (e.code === 'Space') { e.preventDefault(); togglePlay(); }
    if (e.ctrlKey && e.code === 'ArrowRight') { e.preventDefault(); playNext(); }
    if (e.ctrlKey && e.code === 'ArrowLeft') { e.preventDefault(); playPrev(); }
  });

  // --- Boot ---
  window.spinDeck.getVersion().then((v) => { $('app-version').textContent = `Desktop v${v}`; });
  loadLibrary();
})();
