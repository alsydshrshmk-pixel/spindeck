// Port of SmartSongSearch.swift — Arabic + Franco-Arabic + English fuzzy search assistant.

const ARTIST_ALIASES = [
  ['عمرو دياب', ['amr diab', 'amro diab', 'amr dyab', 'amrdiab']],
  ['ويجز', ['wegz', 'wigz', 'wegez']],
  ['تامر حسني', ['tamer hosny', 'tamer hosni', 'tamerhusny']],
  ['شيرين', ['sherine', 'shereen', 'shirin', 'sherine abdel wahab']],
  ['كايروكي', ['cairokee', 'cairoki', 'kairoki']],
  ['حماقي', ['hamaki', 'mohamed hamaki', 'hamaky']],
  ['أحمد سعد', ['ahmed saad', 'ahmad saad', 'ahmed sa3d']],
  ['مروان بابلو', ['marwan pablo', 'pablo']],
  ['عفروتو', ['afroto', 'afrotto']],
  ['توليت', ['tul8te', 'toul8te', 'toolete', 'tul8t']],
  ['تامر عاشور', ['tamer ashour', 'tamer ashor']],
  ['رامي صبري', ['ramy sabry', 'rami sabri']],
  ['بهاء سلطان', ['bahaa sultan', 'baha sultan']],
  ['محمد رمضان', ['mohamed ramadan', 'muhammad ramadan']],
  ['إليسا', ['elissa', 'elisa']],
  ['نانسي عجرم', ['nancy ajram', 'nancy']],
  ['حسين الجسمي', ['hussain al jassmi', 'hussein el gassmy', 'al jassmi', 'el gasmy']],
  ['أنغام', ['angham']],
  ['أصالة', ['assala', 'asala']],
  ['محمد منير', ['mohamed mounir', 'mounir', 'munir']],
  ['فيروز', ['fairouz', 'fayrouz', 'fairuz']],
  ['ام كلثوم', ['umm kulthum', 'om kalthoum', 'om kolthoum']],
  ['عبد الحليم حافظ', ['abdel halim', 'abdel halim hafez']],
  ['حسن شاكوش', ['hassan shakosh', 'shakosh']],
  ['عمر كمال', ['omar kamal']],
  ['عصام صاصا', ['essam sasa', 'esam sasa']],
  ['مسلم', ['muslim', 'moslem']],
  ['أحمد كامل', ['ahmed kamel', 'ahmad kamel']],
  ['محمود العسيلي', ['mahmoud el esseily', 'el esseily', 'esseily']],
  ['رامي جمال', ['ramy gamal', 'rami jamal']],
  ['روبي', ['ruby', 'roby']],
  ['شارموفرز', ['sharmoofers']],
  ['ليجي سي', ['legy-cy', 'legy cy', 'lege cy']],
  ['رضا البحراوي', ['reda el bahrawy', 'redha el bahrawy']],
  ['حمو بيكا', ['hamo bika', 'hama beka']],
  ['دنيا سمير غانم', ['donia samir ghanem', 'dunia samir']],
  ['حمادة هلال', ['hamada helal', 'hamada hilal']],
  ['سميرة سعيد', ['samira said', 'samira saeed']],
  ['راغب علامة', ['ragheb alama']],
  ['وائل كفوري', ['wael kfoury']],
  ['جورج وسوف', ['george wassouf']],
  ['مصطفى قمر', ['mostafa amar', 'mustafa amar']],
  ['هشام عباس', ['hisham abbas']],
  ['حكيم', ['hakim']],
  ['أوكا', ['oka']],
  ['أورتيجا', ['ortega']],
  ['زاب ثروت', ['zap tharwat']],
  ['مروان موسى', ['marwan moussa', 'marwan mosa']],
  ['أبيوسف', ['abyusif', 'abiyusuf']],
  ['شاهين', ['shaheen']],
  ['الشامي', ['al shami', 'el shami', 'shami']],
  ['بيسان إسماعيل', ['bessan ismail']],
  ['سيلاوي', ['siilawy', 'silawy']],
  ['سانت ليفانت', ['saint levant']],
  ['فريد', ['farid']],
  ['عزيز مرقة', ['aziz maraka']],
  ['حمزة نمرة', ['hamza namira']],
  ['وائل جسار', ['wael jassar']],
  ['فضل شاكر', ['fadl shaker', 'fadel chaker']],
  ['إيهاب توفيق', ['ehab tawfik']],
  ['كارمن سليمان', ['carmen soliman']],
  ['بوسي', ['bousi', 'bosi']],
  ['أحمد شيبة', ['ahmed sheba', 'ahmed shaiba']],
  ['كاظم الساهر', ['kadim al sahir', 'kazem el saher']],
  ['ماجد المهندس', ['majid al mohandis', 'majed el mohandes']],
  ['دياب', ['diab', 'dyab']]
];

function containsArabic(text = '') {
  return /[\u0600-\u06FF]/.test(text);
}

function normalize(raw = '') {
  let s = String(raw)
    .toLowerCase()
    .replace(/ـ/g, '')
    .replace(/[أإآٱ]/g, 'ا')
    .replace(/ة/g, 'ه')
    .replace(/[ىئ]/g, 'ي')
    .replace(/ؤ/g, 'و')
    .replace(/[\u064B-\u065F]/g, '');

  s = s.replace(/\b(song|audio|official|video|lyrics?|mp3|download|full|hd|hq|by|feat|ft)\b/gi, ' ');
  s = s.replace(/(?:^|\s)(اغنيه|أغنية|اغاني|أغاني|تحميل|مهرجان|عايز|شغل|هات|بتاعه|بتاعت|بتاع|لي|ل)(?=\s|$)/g, ' ');
  s = s.replace(/(.)\1{2,}/g, '$1');
  s = s.replace(/[^\p{L}\p{N}\s]+/gu, ' ').replace(/\s+/g, ' ').trim();
  return s;
}

function stripParentheticals(text = '') {
  return String(text)
    .replace(/\([^)]*\)/g, ' ')
    .replace(/\[[^\]]*\]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function cleanTitleAndArtist(rawTitle = '', rawArtist = '') {
  let title = String(rawTitle)
    .replace(/&amp;/g, '&')
    .replace(/&#039;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/تحميل|استماع|أغنية|اغنية|كلمات|مهرجان|البوم|ألبوم|MP3|mp3|HQ|HD|البوماتي|ألبوماتي|albumaty\.com|Albumaty/gi, ' ')
    .replace(/\|.*$/g, '')
    .replace(/\s+/g, ' ')
    .trim();

  let artist = String(rawArtist || '')
    .replace(/&amp;/g, '&')
    .replace(/البوماتي|ألبوماتي/gi, '')
    .trim();

  if (!artist && title.includes(' - ')) {
    const parts = title.split(' - ').map((p) => p.trim()).filter(Boolean);
    if (parts.length >= 2) {
      artist = parts[0];
      title = parts.slice(1).join(' - ');
    }
  }

  title = title.replace(/^[\s\-–—|]+|[\s\-–—|]+$/g, '');
  return { title: title || rawTitle, artist };
}

function normalizedTokens(text = '') {
  return normalize(text)
    .split(' ')
    .filter((t) => t.length >= 2);
}

function tokenOverlap(a = [], b = []) {
  if (!a.length || !b.length) return 0;
  const setB = new Set(b);
  let matches = 0;
  for (const tok of a) {
    if (setB.has(tok)) matches++;
  }
  return matches / Math.max(a.length, b.length);
}

function phoneticSkeleton(text = '') {
  let s = normalize(text);
  const arMap = {
    ا: 'a', ب: 'b', ت: 't', ث: 't', ج: 'g', ح: 'h', خ: 'kh',
    د: 'd', ذ: 'z', ر: 'r', ز: 'z', س: 's', ش: 'sh', ص: 's',
    ض: 'd', ط: 't', ظ: 'z', ع: 'a', غ: 'gh', ف: 'f', ق: 'k',
    ك: 'k', ل: 'l', م: 'm', ن: 'n', ه: 'h', و: 'w', ي: 'y'
  };
  let out = '';
  for (const ch of s) {
    out += arMap[ch] || ch;
  }
  return out
    .replace(/[aeiouyw\s]/g, '')
    .replace(/ph/g, 'f')
    .replace(/c/g, 'k')
    .replace(/q/g, 'k')
    .replace(/j/g, 'g')
    .replace(/(.)\1+/g, '$1');
}

function levenshteinDistance(a, b) {
  if (a === b) return 0;
  if (!a.length) return b.length;
  if (!b.length) return a.length;
  const dp = Array.from({ length: a.length + 1 }, (_, i) => i);
  for (let j = 1; j <= b.length; j++) {
    let prev = dp[0];
    dp[0] = j;
    for (let i = 1; i <= a.length; i++) {
      const temp = dp[i];
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      dp[i] = Math.min(dp[i] + 1, dp[i - 1] + 1, prev + cost);
      prev = temp;
    }
  }
  return dp[a.length];
}

function levenshteinSimilarity(a, b) {
  const na = normalize(a);
  const nb = normalize(b);
  if (!na || !nb) return 0;
  if (na === nb) return 1;
  const maxLen = Math.max(na.length, nb.length);
  return 1 - levenshteinDistance(na, nb) / maxLen;
}

function phoneticSimilarity(a, b) {
  const pa = phoneticSkeleton(a);
  const pb = phoneticSkeleton(b);
  if (!pa || !pb) return 0;
  if (pa === pb) return 1;
  const maxLen = Math.max(pa.length, pb.length);
  return 1 - levenshteinDistance(pa, pb) / maxLen;
}

function arabicArtistName(text = '') {
  const norm = normalize(text);
  if (!norm) return null;
  for (const [arabic, latins] of ARTIST_ALIASES) {
    const arNorm = normalize(arabic);
    if (norm.includes(arNorm)) return arabic;
    for (const alias of latins) {
      const latNorm = normalize(alias);
      if (norm === latNorm || norm.includes(latNorm) || levenshteinSimilarity(norm, latNorm) >= 0.8) {
        return arabic;
      }
    }
  }
  return null;
}

function splitArtistAndSong(query = '') {
  const norm = normalize(query);
  if (!norm) return { arabicArtist: null, songPart: '' };
  for (const [arabic, latins] of ARTIST_ALIASES) {
    const arNorm = normalize(arabic);
    if (norm.includes(arNorm)) {
      const rest = norm.replace(arNorm, ' ').replace(/\s+/g, ' ').trim();
      return { arabicArtist: arabic, songPart: rest };
    }
    for (const alias of latins) {
      const latNorm = normalize(alias);
      if (norm.includes(latNorm)) {
        const rest = norm.replace(latNorm, ' ').replace(/\s+/g, ' ').trim();
        return { arabicArtist: arabic, songPart: rest };
      }
    }
  }
  return { arabicArtist: null, songPart: norm };
}

function fuzzyScore(query, title, artist = '') {
  const nq = normalize(query);
  const nt = normalize(stripParentheticals(title));
  const na = normalize(artist);
  if (!nq || !nt) return 0;
  if (nt === nq) return 1.0;

  let score = 0;
  if (nt.includes(nq)) score = Math.max(score, 0.9);
  if (nq.includes(nt) && nt.length >= 3) score = Math.max(score, 0.82);

  score = Math.max(score, levenshteinSimilarity(nq, nt));
  score = Math.max(score, phoneticSimilarity(nq, nt) * 0.92);

  const qTokens = nq.split(' ').filter((t) => t.length >= 2);
  const tTokens = `${nt} ${na}`.split(' ').filter((t) => t.length >= 2);
  if (qTokens.length && tTokens.length) {
    let hit = 0;
    for (const qt of qTokens) {
      let best = 0;
      for (const tt of tTokens) {
        best = Math.max(best, levenshteinSimilarity(qt, tt), phoneticSimilarity(qt, tt) * 0.9);
      }
      if (best >= 0.72) hit += best;
    }
    score = Math.max(score, hit / qTokens.length);
  }
  return Math.min(1, score);
}

function buildAlbumatyQueries(rawQuery, catalogHits = []) {
  const queries = [];
  const add = (q) => {
    const clean = String(q || '').trim();
    if (clean.length >= 2 && !queries.includes(clean)) queries.push(clean);
  };

  const norm = normalize(rawQuery);
  const split = splitArtistAndSong(rawQuery);

  add(rawQuery);
  add(norm);
  if (split.arabicArtist && split.songPart) {
    add(split.songPart);
  }
  for (const hit of catalogHits.slice(0, 6)) {
    if (containsArabic(hit.title)) {
      const stripped = stripParentheticals(hit.title);
      const cleaned = cleanTitleAndArtist(stripped).title;
      add(cleaned);
      add(normalize(cleaned));
    }
  }
  const tokenSource = split.songPart || norm;
  const tokens = tokenSource.split(' ').filter((t) => t.length >= 3);
  for (const tok of tokens.slice(0, 2)) add(tok);

  return queries;
}

module.exports = {
  containsArabic,
  normalize,
  stripParentheticals,
  cleanTitleAndArtist,
  normalizedTokens,
  tokenOverlap,
  phoneticSkeleton,
  levenshteinDistance,
  levenshteinSimilarity,
  phoneticSimilarity,
  arabicArtistName,
  splitArtistAndSong,
  fuzzyScore,
  buildAlbumatyQueries
};
