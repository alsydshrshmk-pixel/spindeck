const fs = require('fs');
const path = require('path');
const NodeID3 = require('node-id3');
const smart = require('./smartSearch');
const { sanitizeFilename } = require('./library');

const MOBILE_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';

async function fetchWithTimeout(url, options = {}, timeoutMs = 15000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, {
      ...options,
      signal: controller.signal,
      headers: {
        'User-Agent': MOBILE_UA,
        'Accept-Language': 'ar,en-US;q=0.9,en;q=0.8',
        ...(options.headers || {})
      }
    });
  } finally {
    clearTimeout(timer);
  }
}

async function fetchHTML(url, timeoutMs = 14000) {
  try {
    const res = await fetchWithTimeout(url, { headers: { Accept: 'text/html,application/xhtml+xml,*/*;q=0.8' } }, timeoutMs);
    if (!res.ok) return null;
    return await res.text();
  } catch {
    return null;
  }
}

function decodeHtmlEntities(str = '') {
  return String(str)
    .replace(/&amp;/g, '&')
    .replace(/&#039;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&#(\d+);/g, (_, code) => String.fromCharCode(Number(code)));
}

function extractFirst(html, regex) {
  const m = html.match(regex);
  return m && m[1] ? decodeHtmlEntities(m[1]).trim() : null;
}

function extractAll(html, regex) {
  const flags = regex.flags.includes('g') ? regex.flags : `${regex.flags}g`;
  const re = new RegExp(regex.source, flags);
  const out = [];
  let m;
  while ((m = re.exec(html)) !== null) {
    out.push(decodeHtmlEntities(m[1] || m[0]).trim());
  }
  return out;
}

// --- Deezer + iTunes Official Catalog Search ---

async function searchDeezer(query) {
  try {
    const url = `https://api.deezer.com/search?q=${encodeURIComponent(query)}&limit=8`;
    const res = await fetchWithTimeout(url, {}, 10000);
    if (!res.ok) return [];
    const data = await res.json();
    if (!Array.isArray(data.data)) return [];
    return data.data.map((item) => ({
      id: `dz_${item.id}`,
      source: 'deezer',
      title: item.title || '',
      artist: item.artist?.name || '',
      album: item.album?.title || '',
      artworkUrl: item.album?.cover_big || item.album?.cover_medium || item.album?.cover || null,
      durationSeconds: item.duration || null
    })).filter((x) => x.title);
  } catch {
    return [];
  }
}

async function searchItunes(query) {
  try {
    const url = `https://itunes.apple.com/search?term=${encodeURIComponent(query)}&entity=song&limit=8&country=EG`;
    const res = await fetchWithTimeout(url, {}, 10000);
    if (!res.ok) return [];
    const data = await res.json();
    if (!Array.isArray(data.results)) return [];
    return data.results.map((item) => ({
      id: `it_${item.trackId}`,
      source: 'itunes',
      title: item.trackName || '',
      artist: item.artistName || '',
      album: item.collectionName || '',
      artworkUrl: item.artworkUrl100 ? item.artworkUrl100.replace('100x100bb', '600x600bb') : null,
      durationSeconds: item.trackTimeMillis ? Math.round(item.trackTimeMillis / 1000) : null
    })).filter((x) => x.title);
  } catch {
    return [];
  }
}

async function searchOfficialCatalog(query) {
  const [dz, it] = await Promise.all([searchDeezer(query), searchItunes(query)]);
  const merged = [];
  const seen = new Set();
  for (const item of [...dz, ...it]) {
    const key = `${smart.normalize(item.artist)}|${smart.normalize(smart.stripParentheticals(item.title))}`;
    if (!seen.has(key)) {
      seen.add(key);
      merged.push(item);
    }
  }
  merged.sort((a, b) => {
    const sa = smart.fuzzyScore(query, a.title, a.artist);
    const sb = smart.fuzzyScore(query, b.title, b.artist);
    return sb - sa;
  });
  return merged.slice(0, 10);
}

// --- Albumaty Search & Singer Page Scanning ---

function albumatySearchUrl(query) {
  return `https://www.albumaty.com/search.php?q=${encodeURIComponent(query)}`;
}

async function searchAlbumatyPages(query) {
  const html = await fetchHTML(albumatySearchUrl(query), 14000);
  if (!html) return [];
  const regex = /<a[^>]+href=["'](https?:\/\/(?:www\.)?albumaty\.com\/song\/([0-9]+)\.html)["'][^>]*>([\s\S]*?)<\/a>/gi;
  const results = [];
  const seen = new Set();
  let m;
  while ((m = regex.exec(html)) !== null) {
    const pageUrl = m[1];
    const id = m[2];
    if (seen.has(id)) continue;
    seen.add(id);
    const title = decodeHtmlEntities(m[3].replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim();
    if (!title) continue;
    results.push({ id, title, pageUrl, artist: null, artworkUrl: null, durationSeconds: null, isBestMatch: false });
  }
  return results.slice(0, 15);
}

async function searchAlbumatyViaSingerPage(arabicArtist, songQuery, rawQuery, catalogTitles = []) {
  const searchHtml = await fetchHTML(albumatySearchUrl(arabicArtist), 12000);
  if (!searchHtml) return [];

  const singerRegex = /<a[^>]+href=["'](https?:\/\/(?:www\.)?albumaty\.com\/singer\/([0-9]+)\.html)["'][^>]*>([\s\S]*?)<\/a>/gi;
  const normTarget = smart.normalize(arabicArtist);
  let bestUrl = null;
  let bestScore = 0;
  let m;
  while ((m = singerRegex.exec(searchHtml)) !== null) {
    const name = decodeHtmlEntities(m[3].replace(/<[^>]+>/g, '')).trim();
    if (/حزين|مهرجان|أغاني|اغاني/.test(name)) continue;
    const score = smart.levenshteinSimilarity(normTarget, smart.normalize(name));
    if (score > bestScore) {
      bestScore = score;
      bestUrl = m[1];
    }
  }
  if (bestScore < 0.72 || !bestUrl) return [];

  const pageHtml = await fetchHTML(bestUrl, 14000);
  if (!pageHtml) return [];

  const blockRegex = /<a[^>]+href=["'](https?:\/\/(?:www\.)?albumaty\.com\/song\/([0-9]+)\.html)["'][^>]*>([\s\S]*?)<\/a>(?:[\s\S]{0,220}?الوقت\s*:\s*([0-9]{1,2}:[0-9]{2}))?/gi;
  const targets = [songQuery, rawQuery, ...catalogTitles].map((t) => smart.stripParentheticals(t)).filter(Boolean);
  const scored = [];
  const seen = new Set();

  while ((m = blockRegex.exec(pageHtml)) !== null) {
    const pageUrl = m[1];
    const id = m[2];
    if (seen.has(id)) continue;
    seen.add(id);
    const title = decodeHtmlEntities(m[3].replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim();
    if (!title) continue;
    let durationSeconds = null;
    if (m[4]) {
      const parts = m[4].split(':').map(Number);
      if (parts.length === 2 && !Number.isNaN(parts[0]) && !Number.isNaN(parts[1])) {
        durationSeconds = parts[0] * 60 + parts[1];
      }
    }
    let s = 0;
    for (const q of targets) {
      s = Math.max(s, smart.fuzzyScore(q, title, arabicArtist));
    }
    if (s >= 0.56) {
      scored.push({
        item: { id, title, pageUrl, artist: arabicArtist, artworkUrl: null, durationSeconds, isBestMatch: false },
        score: s
      });
    }
  }

  return scored.sort((a, b) => b.score - a.score).slice(0, 8).map((x) => x.item);
}

function rankAlbumatyResults(items, rawQuery, songPart, catalogHits = []) {
  if (!items.length) return [];
  const targets = [songPart, rawQuery, ...catalogHits.slice(0, 3).map((h) => smart.stripParentheticals(h.title))].filter(Boolean);
  const scored = items.map((item) => {
    let best = 0;
    for (const q of targets) {
      best = Math.max(best, smart.fuzzyScore(q, item.title, item.artist || ''));
    }
    return { item, score: best };
  });
  scored.sort((a, b) => b.score - a.score);
  return scored.map((x, idx) => ({
    ...x.item,
    isBestMatch: idx === 0 && x.score >= 0.65
  }));
}

async function fetchAlbumatyPreviewMeta(url) {
  const html = await fetchHTML(url, 10000);
  if (!html) return { artist: null, artworkUrl: null };
  const artist = extractFirst(html, /<meta[^>]+property=["']og:audio:artist["'][^>]+content=["']([^"']+)["']/i);
  const rawImg = extractFirst(html, /<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']/i)
    || extractFirst(html, /<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']/i);
  let artworkUrl = null;
  if (rawImg) {
    const lower = rawImg.toLowerCase();
    if (!/empty\.png|favicon|logo|placeholder/.test(lower)) {
      try {
        artworkUrl = new URL(rawImg, url).toString();
      } catch {
        artworkUrl = null;
      }
    }
  }
  return { artist, artworkUrl };
}

async function enrichAlbumatyResults(items) {
  const targets = items.slice(0, 10);
  const enriched = await Promise.all(
    targets.map(async (item) => {
      const meta = await fetchAlbumatyPreviewMeta(item.pageUrl);
      return {
        ...item,
        artist: meta.artist || item.artist,
        artworkUrl: meta.artworkUrl || item.artworkUrl
      };
    })
  );
  return [...enriched, ...items.slice(10)];
}

async function smartSearch(rawQuery) {
  const query = String(rawQuery || '').trim();
  if (!query) return { official: [], albumaty: [], didYouMean: null };

  const official = await searchOfficialCatalog(query);

  let didYouMean = null;
  if (official.length) {
    const top = official[0];
    const normUser = smart.normalize(query);
    const normTop = smart.normalize(smart.stripParentheticals(top.title));
    const sim = smart.fuzzyScore(query, top.title, top.artist);
    if (normUser && normTop && normUser !== normTop && !normTop.includes(normUser) && sim >= 0.45) {
      didYouMean = `${smart.stripParentheticals(top.title)} — ${top.artist}`;
    }
  }

  const expandedQueries = smart.buildAlbumatyQueries(query, official);
  const split = smart.splitArtistAndSong(query);
  const detectedArabicArtist = split.arabicArtist || (official[0] ? smart.arabicArtistName(official[0].artist) : null);
  const songPart = split.songPart || (official[0] ? smart.stripParentheticals(official[0].title) : query);

  const [directBatches, singerHits] = await Promise.all([
    Promise.all(expandedQueries.slice(0, 5).map((q) => searchAlbumatyPages(q))),
    detectedArabicArtist
      ? searchAlbumatyViaSingerPage(detectedArabicArtist, songPart, query, official.slice(0, 3).map((t) => t.title))
      : Promise.resolve([])
  ]);

  const seen = new Set();
  const merged = [];
  for (const item of [...singerHits, ...directBatches.flat()]) {
    if (!seen.has(item.id)) {
      seen.add(item.id);
      merged.push(item);
    }
  }

  const ranked = rankAlbumatyResults(merged, query, songPart, official);
  const albumaty = ranked.length ? await enrichAlbumatyResults(ranked) : [];
  return { official, albumaty, didYouMean };
}

// --- Link Resolution & Streaming Download ---

async function resolveAudioLink(pageUrl) {
  const urlObj = new URL(pageUrl);
  const lowerExt = path.extname(urlObj.pathname).toLowerCase();
  if (['.mp3', '.m4a', '.wav', '.aac', '.flac'].includes(lowerExt)) {
    const guess = decodeURIComponent(path.basename(urlObj.pathname, lowerExt));
    const cleaned = smart.cleanTitleAndArtist(guess);
    return { mp3Url: pageUrl, pageUrl, initialTitle: cleaned.title, initialArtist: cleaned.artist, artworkUrl: null };
  }

  const res = await fetchWithTimeout(pageUrl, { headers: { Accept: 'text/html,application/xhtml+xml,*/*;q=0.8' } }, 20000);
  if (!res.ok) throw new Error(`Server returned HTTP ${res.status}. Try pasting a direct .mp3 link.`);

  const contentType = (res.headers.get('content-type') || '').toLowerCase();
  if (contentType.includes('audio/') || contentType.includes('mpeg')) {
    const guess = decodeURIComponent(path.basename(urlObj.pathname, lowerExt));
    const cleaned = smart.cleanTitleAndArtist(guess);
    return { mp3Url: pageUrl, pageUrl, initialTitle: cleaned.title, initialArtist: cleaned.artist, artworkUrl: null };
  }

  const html = await res.text();
  if (/cf-challenge|verify you are human|captcha-delivery/i.test(html)) {
    throw new Error('This page requires human verification. Paste a direct .mp3 link instead.');
  }

  const metaArtist = extractFirst(html, /<meta[^>]+property=["']og:audio:artist["'][^>]+content=["']([^"']+)["']/i);
  const rawTitle = extractFirst(html, /<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']/i)
    || extractFirst(html, /<h1[^>]*>\s*([^<]+)\s*<\/h1>/i)
    || extractFirst(html, /<title[^>]*>\s*([^<]+)\s*<\/title>/i)
    || 'Track';

  const cleaned = smart.cleanTitleAndArtist(rawTitle, metaArtist || '');
  if (metaArtist) {
    cleaned.title = cleaned.title
      .replace(` - ${metaArtist}`, '')
      .replace(`${metaArtist} - `, '')
      .replace(/^[\s\-–—|]+|[\s\-–—|]+$/g, '');
  }

  const rawImg = extractFirst(html, /<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']/i)
    || extractFirst(html, /<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']/i);
  let artworkUrl = null;
  if (rawImg && !/empty\.png|favicon|logo|placeholder/i.test(rawImg)) {
    try { artworkUrl = new URL(rawImg, pageUrl).toString(); } catch { artworkUrl = null; }
  }

  const unescaped = html.replace(/\\\//g, '/');
  const patterns = [
    /<meta[^>]+property=["']og:audio["'][^>]+content=["']([^"']+\.mp3(?:\?[^"']*)?)["']/i,
    /<audio[^>]+src=["']([^"']+\.mp3(?:\?[^"']*)?)["']/i,
    /(https?:\/\/[^"'\s<>]+\.mp3(?:\?[^"'\s<>]*)?)/i,
    /href=["']([^"']+\.mp3(?:\?[^"']*)?)["']/i,
    /src=["']([^"']+\.mp3(?:\?[^"']*)?)["']/i
  ];

  const candidates = [];
  for (const pat of patterns) {
    for (const match of extractAll(unescaped, pat)) {
      if (match && !candidates.includes(match)) candidates.push(match);
    }
  }
  if (!candidates.length) {
    throw new Error('Could not find a downloadable MP3 link on this page.');
  }

  const mp3Url = new URL(candidates[0], pageUrl).toString();
  return { mp3Url, pageUrl, initialTitle: cleaned.title, initialArtist: cleaned.artist || metaArtist || '', artworkUrl };
}

async function resolveTrackFromAlbumaty(track, rawQuery = '') {
  const artistAr = smart.arabicArtistName(track.artist);
  const queries = smart.buildAlbumatyQueries(rawQuery || `${track.artist} ${track.title}`, [track]);

  const [directBatches, singerHits] = await Promise.all([
    Promise.all(queries.slice(0, 5).map((q) => searchAlbumatyPages(q))),
    artistAr
      ? searchAlbumatyViaSingerPage(artistAr, track.title, rawQuery || track.title, [track.title])
      : Promise.resolve([])
  ]);

  const seen = new Set();
  const candidates = [];
  for (const item of [...singerHits, ...directBatches.flat()]) {
    if (!seen.has(item.id)) {
      seen.add(item.id);
      candidates.push(item);
    }
  }
  if (!candidates.length) {
    throw new Error(`Couldn't find "${track.artist} – ${track.title}" on Albumaty. Try the Arabic title or a direct MP3 link.`);
  }

  const ranked = rankAlbumatyResults(candidates, rawQuery || track.title, track.title, [track]).slice(0, 8);
  const resolvedList = (await Promise.all(
    ranked.map(async (cand) => {
      try {
        const res = await resolveAudioLink(cand.pageUrl);
        return { cand, res };
      } catch {
        return null;
      }
    })
  )).filter(Boolean);

  const artistTokens = smart.normalizedTokens(track.artist);
  let best = null;
  for (const { cand, res } of resolvedList) {
    const pageArtist = res.initialArtist || '';
    if (!pageArtist) continue;
    const pageTokens = smart.normalizedTokens(pageArtist);
    const tokenSim = smart.tokenOverlap(artistTokens, pageTokens);
    const phonSim = smart.phoneticSimilarity(track.artist, pageArtist);
    const aliasSim = artistAr && smart.levenshteinSimilarity(smart.normalize(artistAr), smart.normalize(pageArtist)) >= 0.72 ? 0.92 : 0;
    const artistSim = Math.max(tokenSim, phonSim, aliasSim);
    if (artistSim < 0.62) continue;

    const titleSim = Math.max(
      smart.fuzzyScore(track.title, res.initialTitle),
      smart.fuzzyScore(rawQuery || track.title, res.initialTitle)
    );
    let total = artistSim * 0.6 + titleSim * 0.4;
    if (cand.durationSeconds && track.durationSeconds && Math.abs(cand.durationSeconds - track.durationSeconds) <= 8) {
      total += 0.12;
    }
    if (!best || total > best.score) best = { res, score: total };
  }

  if (!best) {
    throw new Error(`Found songs named "${track.title}", but none matched artist "${track.artist}". Pick directly from the Albumaty list.`);
  }
  return best.res;
}

async function fetchArtworkBuffer(url) {
  if (!url) return null;
  try {
    const res = await fetchWithTimeout(url, {}, 12000);
    if (!res.ok) return null;
    const mime = (res.headers.get('content-type') || 'image/jpeg').split(';')[0];
    const buf = Buffer.from(await res.arrayBuffer());
    return buf.length > 500 ? { buffer: buf, mime } : null;
  } catch {
    return null;
  }
}

async function downloadAndEmbed({ resolved, overrideTrack, libraryStore, onProgress }) {
  onProgress({ phase: 'downloading', progress: 0, receivedMB: 0, totalMB: 0, message: 'Starting download...' });

  const res = await fetchWithTimeout(
    resolved.mp3Url,
    { headers: { Referer: resolved.pageUrl } },
    180000
  );
  if (!res.ok) throw new Error(`Download failed (HTTP ${res.status})`);

  const totalBytes = Number(res.headers.get('content-length') || 0);
  const titleGuess = overrideTrack?.title || resolved.initialTitle || 'Track';
  const artistGuess = overrideTrack?.artist || resolved.initialArtist || '';
  const safeBase = artistGuess ? `${sanitizeFilename(artistGuess)} - ${sanitizeFilename(titleGuess)}` : sanitizeFilename(titleGuess);

  let targetPath = path.join(libraryStore.musicDir, `${safeBase}.mp3`);
  let counter = 1;
  while (fs.existsSync(targetPath)) {
    targetPath = path.join(libraryStore.musicDir, `${safeBase} (${counter++}).mp3`);
  }

  const tmpPath = `${targetPath}.part`;
  const writer = fs.createWriteStream(tmpPath);
  let received = 0;

  try {
    const reader = res.body.getReader();
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      writer.write(Buffer.from(value));
      received += value.length;
      const prog = totalBytes > 0 ? Math.min(1, received / totalBytes) : 0;
      onProgress({
        phase: 'downloading',
        progress: prog,
        receivedMB: received / 1048576,
        totalMB: totalBytes / 1048576,
        message: 'Downloading MP3...'
      });
    }
    await new Promise((resolve, reject) => {
      writer.end((err) => (err ? reject(err) : resolve()));
    });
    fs.renameSync(tmpPath, targetPath);
  } catch (err) {
    writer.destroy();
    if (fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath);
    throw err;
  }

  onProgress({ phase: 'metadata', progress: 1, message: 'Fetching cover art & tags...' });

  let finalTitle = titleGuess;
  let finalArtist = artistGuess;
  let finalAlbum = overrideTrack?.album || '';
  let artUrl = overrideTrack?.artworkUrl || resolved.artworkUrl || null;

  if (!overrideTrack) {
    const searchKey = `${artistGuess} ${titleGuess}`.trim();
    const hits = await searchOfficialCatalog(searchKey);
    const best = hits.find((h) => smart.fuzzyScore(titleGuess, h.title, h.artist) >= 0.62);
    if (best) {
      finalTitle = best.title;
      finalArtist = best.artist || finalArtist;
      finalAlbum = best.album || finalAlbum;
      artUrl = best.artworkUrl || artUrl;
    }
  }

  let artworkPath = null;
  const artData = await fetchArtworkBuffer(artUrl);
  if (artData) {
    const ext = artData.mime.includes('png') ? 'png' : 'jpg';
    artworkPath = libraryStore.saveArtworkBuffer(artData.buffer, ext);
  }

  onProgress({ phase: 'embedding', progress: 1, message: 'Writing ID3 tags...' });

  const tags = {
    title: finalTitle,
    artist: finalArtist || 'Unknown Artist',
    album: finalAlbum || 'SpinDeck'
  };
  if (artData) {
    tags.image = {
      mime: artData.mime,
      type: { id: 3, name: 'front cover' },
      description: 'Cover',
      imageBuffer: artData.buffer
    };
  }
  try {
    NodeID3.update(tags, targetPath);
  } catch {
    // non-fatal — keep file even if tagging fails
  }

  const track = libraryStore.registerFile(targetPath, {
    title: finalTitle,
    artist: finalArtist || 'Unknown Artist',
    album: finalAlbum,
    artworkPath,
    duration: overrideTrack?.durationSeconds || 0
  });

  onProgress({ phase: 'completed', progress: 1, message: `Saved "${track.title}"`, track });
  return track;
}

module.exports = {
  smartSearch,
  resolveAudioLink,
  resolveTrackFromAlbumaty,
  downloadAndEmbed
};
