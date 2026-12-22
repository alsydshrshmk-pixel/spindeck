const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const NodeID3 = require('node-id3');

const AUDIO_EXTENSIONS = new Set(['.mp3', '.m4a', '.wav', '.aac', '.flac', '.ogg', '.webm']);

function sanitizeFilename(name) {
  return String(name || 'track')
    .replace(/[<>:"/\\|?*\x00-\x1F]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 120) || 'track';
}

class LibraryStore {
  constructor(userDataPath, musicDir) {
    this.userDataPath = userDataPath;
    this.musicDir = musicDir;
    this.artworkDir = path.join(userDataPath, 'artwork');
    this.cacheDir = path.join(userDataPath, 'cache');
    this.dbPath = path.join(userDataPath, 'library.json');

    fs.mkdirSync(this.musicDir, { recursive: true });
    fs.mkdirSync(this.artworkDir, { recursive: true });
    fs.mkdirSync(this.cacheDir, { recursive: true });

    this.state = {
      tracks: [],
      playlists: [],
      favorites: []
    };
    this.load();
    this.scanMissingOrNew();
  }

  load() {
    try {
      if (fs.existsSync(this.dbPath)) {
        const raw = JSON.parse(fs.readFileSync(this.dbPath, 'utf8'));
        this.state = {
          tracks: Array.isArray(raw.tracks) ? raw.tracks : [],
          playlists: Array.isArray(raw.playlists) ? raw.playlists : [],
          favorites: Array.isArray(raw.favorites) ? raw.favorites : []
        };
      }
    } catch {
      this.state = { tracks: [], playlists: [], favorites: [] };
    }
  }

  save() {
    const tmp = `${this.dbPath}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(this.state, null, 2), 'utf8');
    fs.renameSync(tmp, this.dbPath);
  }

  getAll() {
    this.state.tracks = this.state.tracks.filter((t) => t.filePath && fs.existsSync(t.filePath));
    return this.state;
  }

  scanMissingOrNew() {
    const existingPaths = new Set(this.state.tracks.map((t) => path.resolve(t.filePath)));
    this.state.tracks = this.state.tracks.filter((t) => t.filePath && fs.existsSync(t.filePath));

    try {
      const entries = fs.readdirSync(this.musicDir);
      for (const file of entries) {
        const full = path.resolve(this.musicDir, file);
        const ext = path.extname(file).toLowerCase();
        if (!AUDIO_EXTENSIONS.has(ext) || existingPaths.has(full)) continue;
        this.registerFile(full, {});
      }
    } catch {
      // ignore scan errors
    }
    this.cleanupOrphanArtwork();
    this.save();
  }

  saveArtworkBuffer(buffer, ext = 'jpg') {
    if (!buffer || !buffer.length) return null;
    const hash = crypto.createHash('sha1').update(buffer).digest('hex').slice(0, 16);
    const outPath = path.join(this.artworkDir, `${hash}.${ext}`);
    if (!fs.existsSync(outPath)) {
      fs.writeFileSync(outPath, buffer);
    }
    return outPath;
  }

  readId3Meta(filePath) {
    if (path.extname(filePath).toLowerCase() !== '.mp3') return {};
    try {
      const tags = NodeID3.read(filePath);
      if (!tags) return {};
      let artworkPath = null;
      if (tags.image && tags.image.imageBuffer && tags.image.imageBuffer.length) {
        const mime = (tags.image.mime || '').toLowerCase();
        const ext = mime.includes('png') ? 'png' : 'jpg';
        artworkPath = this.saveArtworkBuffer(tags.image.imageBuffer, ext);
      }
      return {
        title: tags.title || '',
        artist: tags.artist || '',
        album: tags.album || '',
        artworkPath
      };
    } catch {
      return {};
    }
  }

  registerFile(filePath, overrides = {}) {
    const absPath = path.resolve(filePath);
    const existing = this.state.tracks.find((t) => path.resolve(t.filePath) === absPath);
    const id3 = this.readId3Meta(absPath);
    const baseName = path.basename(absPath, path.extname(absPath));
    const stat = fs.existsSync(absPath) ? fs.statSync(absPath) : null;

    if (existing) {
      if (overrides.title) existing.title = overrides.title;
      if (overrides.artist !== undefined) existing.artist = overrides.artist;
      if (overrides.album !== undefined) existing.album = overrides.album;
      if (overrides.artworkPath) existing.artworkPath = overrides.artworkPath;
      if (overrides.duration) existing.duration = overrides.duration;
      this.save();
      return existing;
    }

    const track = {
      id: crypto.randomUUID(),
      title: overrides.title || id3.title || baseName,
      artist: overrides.artist || id3.artist || 'Unknown Artist',
      album: overrides.album || id3.album || '',
      artworkPath: overrides.artworkPath || id3.artworkPath || null,
      filePath: absPath,
      duration: overrides.duration || 0,
      sizeBytes: stat ? stat.size : 0,
      dateAdded: Date.now()
    };

    this.state.tracks.unshift(track);
    this.save();
    return track;
  }

  importFiles(filePaths = []) {
    const imported = [];
    for (const src of filePaths) {
      if (!src || !fs.existsSync(src)) continue;
      const ext = path.extname(src).toLowerCase();
      if (!AUDIO_EXTENSIONS.has(ext)) continue;
      imported.push(this.registerFile(src));
    }
    return imported;
  }

  importFolder(folderPath) {
    if (!folderPath || !fs.existsSync(folderPath)) return [];
    const results = [];
    const walk = (dir) => {
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) {
          walk(full);
        } else if (AUDIO_EXTENSIONS.has(path.extname(entry.name).toLowerCase())) {
          results.push(full);
        }
      }
    };
    walk(folderPath);
    return this.importFiles(results);
  }

  updateMetadata(trackId, { title, artist, album, artworkSourcePath, artworkDataUrl }) {
    const track = this.state.tracks.find((t) => t.id === trackId);
    if (!track) throw new Error('Track not found');

    if (typeof title === 'string' && title.trim()) track.title = title.trim();
    if (typeof artist === 'string') track.artist = artist.trim();
    if (typeof album === 'string') track.album = album.trim();

    let newArtworkBuffer = null;
    let newArtworkMime = 'image/jpeg';

    if (artworkSourcePath && fs.existsSync(artworkSourcePath)) {
      newArtworkBuffer = fs.readFileSync(artworkSourcePath);
      const ext = path.extname(artworkSourcePath).toLowerCase() === '.png' ? 'png' : 'jpg';
      newArtworkMime = ext === 'png' ? 'image/png' : 'image/jpeg';
      track.artworkPath = this.saveArtworkBuffer(newArtworkBuffer, ext);
    } else if (artworkDataUrl && artworkDataUrl.startsWith('data:image/')) {
      const m = artworkDataUrl.match(/^data:(image\/[a-zA-Z+]+);base64,(.+)$/);
      if (m) {
        newArtworkMime = m[1];
        const ext = newArtworkMime.includes('png') ? 'png' : 'jpg';
        newArtworkBuffer = Buffer.from(m[2], 'base64');
        track.artworkPath = this.saveArtworkBuffer(newArtworkBuffer, ext);
      }
    }

    // Write real ID3v2.3 tags into MP3 files so Windows Explorer & other players see changes!
    if (path.extname(track.filePath).toLowerCase() === '.mp3' && fs.existsSync(track.filePath)) {
      const tags = {
        title: track.title,
        artist: track.artist || '',
        album: track.album || ''
      };
      if (!newArtworkBuffer && track.artworkPath && fs.existsSync(track.artworkPath)) {
        newArtworkBuffer = fs.readFileSync(track.artworkPath);
        newArtworkMime = path.extname(track.artworkPath).toLowerCase() === '.png' ? 'image/png' : 'image/jpeg';
      }
      if (newArtworkBuffer) {
        tags.image = {
          mime: newArtworkMime,
          type: { id: 3, name: 'front cover' },
          description: 'Cover',
          imageBuffer: newArtworkBuffer
        };
      }
      try {
        NodeID3.update(tags, track.filePath);
      } catch {
        // non-fatal
      }

      // Rename file inside SpinDeck music folder to match "Artist - Title.mp3"
      if (path.resolve(path.dirname(track.filePath)) === path.resolve(this.musicDir)) {
        const cleanName = track.artist && track.artist !== 'Unknown Artist'
          ? `${sanitizeFilename(track.artist)} - ${sanitizeFilename(track.title)}.mp3`
          : `${sanitizeFilename(track.title)}.mp3`;
        const target = path.join(this.musicDir, cleanName);
        if (path.resolve(target) !== path.resolve(track.filePath) && !fs.existsSync(target)) {
          try {
            fs.renameSync(track.filePath, target);
            track.filePath = target;
          } catch {
            // keep original path if locked
          }
        }
      }
    }

    this.save();
    return track;
  }

  deleteTrack(trackId, deleteFile = false) {
    const idx = this.state.tracks.findIndex((t) => t.id === trackId);
    if (idx === -1) return false;
    const [track] = this.state.tracks.splice(idx, 1);
    this.state.favorites = this.state.favorites.filter((id) => id !== trackId);
    for (const pl of this.state.playlists) {
      pl.trackIds = pl.trackIds.filter((id) => id !== trackId);
    }
    if (deleteFile && track.filePath && fs.existsSync(track.filePath)) {
      try {
        fs.unlinkSync(track.filePath);
      } catch {
        // ignore if playing
      }
    }
    this.cleanupOrphanArtwork();
    this.save();
    return true;
  }

  toggleFavorite(trackId) {
    const idx = this.state.favorites.indexOf(trackId);
    if (idx === -1) this.state.favorites.push(trackId);
    else this.state.favorites.splice(idx, 1);
    this.save();
    return this.state.favorites;
  }

  createPlaylist(name) {
    const clean = String(name || '').trim();
    if (!clean) throw new Error('Playlist name required');
    const pl = { id: crypto.randomUUID(), name: clean, trackIds: [], createdAt: Date.now() };
    this.state.playlists.push(pl);
    this.save();
    return pl;
  }

  deletePlaylist(playlistId) {
    this.state.playlists = this.state.playlists.filter((p) => p.id !== playlistId);
    this.save();
    return this.state.playlists;
  }

  addTrackToPlaylist(playlistId, trackId) {
    const pl = this.state.playlists.find((p) => p.id === playlistId);
    if (pl && !pl.trackIds.includes(trackId)) {
      pl.trackIds.push(trackId);
      this.save();
    }
    return this.state.playlists;
  }

  removeTrackFromPlaylist(playlistId, trackId) {
    const pl = this.state.playlists.find((p) => p.id === playlistId);
    if (pl) {
      pl.trackIds = pl.trackIds.filter((id) => id !== trackId);
      this.save();
    }
    return this.state.playlists;
  }

  cleanupOrphanArtwork() {
    const used = new Set(this.state.tracks.map((t) => t.artworkPath && path.resolve(t.artworkPath)).filter(Boolean));
    try {
      for (const file of fs.readdirSync(this.artworkDir)) {
        const full = path.resolve(this.artworkDir, file);
        if (!used.has(full)) fs.unlinkSync(full);
      }
    } catch {
      // ignore
    }
  }

  getStorageStats() {
    const dirSize = (dir) => {
      if (!fs.existsSync(dir)) return 0;
      let total = 0;
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) total += dirSize(full);
        else {
          try { total += fs.statSync(full).size; } catch { /* ignore */ }
        }
      }
      return total;
    };
    return {
      musicBytes: dirSize(this.musicDir),
      artworkBytes: dirSize(this.artworkDir),
      cacheBytes: dirSize(this.cacheDir),
      musicDir: this.musicDir
    };
  }

  clearCache() {
    try {
      for (const file of fs.readdirSync(this.cacheDir)) {
        fs.rmSync(path.join(this.cacheDir, file), { recursive: true, force: true });
      }
    } catch {
      // ignore
    }
    this.cleanupOrphanArtwork();
    return this.getStorageStats();
  }
}

module.exports = { LibraryStore, sanitizeFilename };
