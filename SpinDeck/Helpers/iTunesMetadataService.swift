import Foundation
import UIKit

struct SongSearchResult: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let artworkURL600: URL?
    let artworkURL100: URL?
    let durationSeconds: Int?
}

struct OfficialTrackMetadata {
    let title: String
    let artist: String
    let album: String?
    let artworkJPEG: Data?
}

private struct iTunesSearchResponse: Decodable {
    let resultCount: Int
    let results: [iTunesTrackItem]
}

private struct iTunesTrackItem: Decodable {
    let trackId: Int?
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let artworkUrl100: String?
    let trackTimeMillis: Int?
}

/// Fetches official track metadata and high-resolution (600×600) cover art
/// from the public iTunes Search API (no login or API key required).
enum iTunesMetadataService {
    /// Cleans messy site titles / filenames (e.g. "عمرو دياب - تملي معاك | ألبوماتي Albumaty MP3")
    static func cleanTitleAndArtist(rawTitle: String, rawArtist: String? = nil) -> (title: String, artist: String?) {
        var text = rawTitle
            .removingPercentEncoding ?? rawTitle

        // Decode common HTML entities
        text = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")

        // Remove common music site noise (Arabic & English)
        let noisePatterns = [
            "(?i)\\b(albumaty|albomaty|sm3na|dandnha|nogomi|matb3aa|melody4arab|aghanina|arabseed|mazika2day)(\\.com|\\.net|\\.org)?\\b",
            "(?i)\\b(official\\s*(audio|video|music\\s*video|lyric\\s*video)|lyrics?|hq|hd|320\\s*kbps|128\\s*kbps|mp3|download|full\\s*song|audio)\\b",
            "ألبوماتي|البوماتي|تحميل\\s*أغنية|تحميل\\s*اغنية|اغنية|أغنية|استماع|كلمات|سمعنا|دندنها|مطبعة|نجومي|ماي\\s*ايجي|نغمات|سماع"
        ]
        for pattern in noisePatterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }

        // Replace separators and brackets containing noise
        text = text
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "•", with: " ")
            .replacingOccurrences(of: ".mp3", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".m4a", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—_•|()[]"))

        if let explicitArtist = rawArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitArtist.isEmpty {
            return (text.isEmpty ? rawTitle : text, explicitArtist)
        }

        // Split "Artist - Title" if present
        for sep in [" - ", " – ", " — "] {
            let parts = text.components(separatedBy: sep)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                return (title: parts[1], artist: parts[0])
            }
        }

        return (title: text.isEmpty ? rawTitle : text, artist: nil)
    }

    /// Smart catalog search: queries typo-tolerant Deezer AND iTunes (EG + US) concurrently,
    /// deduplicates results, and ranks them using SmartSongSearch fuzzy + phonetic scoring.
    static func searchTracks(query: String) async -> [SongSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let deezerHits = searchDeezerTracks(query: trimmed)
        async let iTunesEG = fetchRawResults(term: trimmed, country: "EG", limit: 12)
        async let iTunesUS = fetchRawResults(term: trimmed, country: "US", limit: 8)
        let (dz, eg, us) = await (deezerHits, iTunesEG, iTunesUS)

        var collected: [SongSearchResult] = []
        var seenKeys = Set<String>()

        func addIfNew(_ item: SongSearchResult) {
            let dedupKey = "\(SmartSongSearch.normalize(item.artist))|\(SmartSongSearch.normalize(item.title))"
            guard !dedupKey.isEmpty, !seenKeys.contains(dedupKey) else { return }
            seenKeys.insert(dedupKey)
            collected.append(item)
        }

        // Prefer iTunes 600x600 artwork entries, enriched with typo-tolerant Deezer hits
        for item in eg + us {
            guard let title = item.trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let artist = item.artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty else {
                continue
            }
            let uniqueID = item.trackId.map(String.init) ?? "\(artist.lowercased())|\(title.lowercased())"
            let url100 = item.artworkUrl100.flatMap { URL(string: $0) }
            let url600 = item.artworkUrl100
                .map { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }
                .flatMap { URL(string: $0) }
            addIfNew(
                SongSearchResult(
                    id: "it_\(uniqueID)",
                    title: title,
                    artist: artist,
                    album: item.collectionName,
                    artworkURL600: url600 ?? url100,
                    artworkURL100: url100,
                    durationSeconds: item.trackTimeMillis.map { max(1, $0 / 1000) }
                )
            )
        }

        for dzItem in dz {
            addIfNew(dzItem)
        }

        // Smart fuzzy + phonetic ranking so typos still bubble the exact song to #1
        let ranked = collected.sorted { a, b in
            let sa = SmartSongSearch.fuzzyScore(query: trimmed, title: a.title, artist: a.artist)
            let sb = SmartSongSearch.fuzzyScore(query: trimmed, title: b.title, artist: b.artist)
            if abs(sa - sb) > 0.04 { return sa > sb }
            return (a.artworkURL600 != nil) && (b.artworkURL600 == nil)
        }

        return Array(ranked.prefix(15))
    }

    static func searchDeezerTracks(query: String) async -> [SongSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var comps = URLComponents(string: "https://api.deezer.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: "12")
        ]
        guard let url = comps?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        struct DZResp: Decodable {
            struct DZTrack: Decodable {
                struct DZArtist: Decodable { let name: String? }
                struct DZAlbum: Decodable { let title: String?; let cover_big: String?; let cover_xl: String?; let cover_medium: String? }
                let id: Int?
                let title: String?
                let duration: Int?
                let artist: DZArtist?
                let album: DZAlbum?
            }
            let data: [DZTrack]?
        }

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(DZResp.self, from: data),
              let list = decoded.data else {
            return []
        }

        return list.compactMap { tr in
            guard let title = tr.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let artist = tr.artist?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty else {
                return nil
            }
            let hi = (tr.album?.cover_xl ?? tr.album?.cover_big ?? tr.album?.cover_medium).flatMap { URL(string: $0) }
            let med = (tr.album?.cover_medium ?? tr.album?.cover_big).flatMap { URL(string: $0) }
            return SongSearchResult(
                id: "dz_\(tr.id ?? title.hashValue)",
                title: title,
                artist: artist,
                album: tr.album?.title,
                artworkURL600: hi,
                artworkURL100: med ?? hi,
                durationSeconds: tr.duration
            )
        }
    }

    /// Searches iTunes Search API (EG then US) with strict + cross-script-safe matching,
    /// then falls back to Deezer's public API (no login) for high-res official covers.
    static func fetchOfficialMetadata(title: String, artist: String?) async -> OfficialTrackMetadata? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        var queries: [String] = []
        if let cleanArtist, !cleanArtist.isEmpty {
            queries.append("\(cleanArtist) \(cleanTitle)")
        }
        queries.append(cleanTitle)

        // 1. iTunes Search API (600x600 high-res cover art)
        for query in queries {
            for country in ["EG", "US"] {
                if let hit = await queryStore(term: query, targetTitle: cleanTitle, targetArtist: cleanArtist, country: country) {
                    var artworkData: Data?
                    if let url100 = hit.artworkUrl100 {
                        let hiResString = url100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
                        if let hiResURL = URL(string: hiResString) {
                            artworkData = try? await downloadJPEG(from: hiResURL)
                        }
                        if artworkData == nil, let fallbackURL = URL(string: url100) {
                            artworkData = try? await downloadJPEG(from: fallbackURL)
                        }
                    }

                    return OfficialTrackMetadata(
                        title: hit.trackName ?? cleanTitle,
                        artist: hit.artistName ?? (cleanArtist ?? "Unknown Artist"),
                        album: hit.collectionName,
                        artworkJPEG: artworkData
                    )
                }
            }
        }

        // 2. Deezer public Search API fallback (500x500 official cover art, zero auth)
        if let deezerHit = await fetchDeezerMetadata(title: cleanTitle, artist: cleanArtist) {
            return deezerHit
        }

        return nil
    }

    private struct DeezerSearchResponse: Decodable {
        let data: [DeezerTrack]?
    }

    private struct DeezerTrack: Decodable {
        let title: String?
        let artist: DeezerArtist?
        let album: DeezerAlbum?
    }

    private struct DeezerArtist: Decodable {
        let name: String?
    }

    private struct DeezerAlbum: Decodable {
        let title: String?
        let cover_big: String?
        let cover_xl: String?
    }

    static func fetchDeezerMetadata(title: String, artist: String?) async -> OfficialTrackMetadata? {
        let term = [artist, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !term.isEmpty else { return nil }

        var comps = URLComponents(string: "https://api.deezer.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "10")
        ]
        guard let url = comps?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(DeezerSearchResponse.self, from: data),
              let tracks = decoded.data, !tracks.isEmpty else {
            return nil
        }

        var bestTrack: DeezerTrack?
        var bestScore: Double = 0.0

        for tr in tracks {
            let s = computeMatchScore(
                candidateTitle: tr.title ?? "",
                candidateArtist: tr.artist?.name ?? "",
                hasArtwork: (tr.album?.cover_big ?? tr.album?.cover_xl) != nil,
                targetTitle: title,
                targetArtist: artist
            )
            if s > bestScore {
                bestScore = s
                bestTrack = tr
            }
        }

        guard bestScore >= 0.62, let chosen = bestTrack else {
            return nil
        }

        let coverURLString = chosen.album?.cover_xl ?? chosen.album?.cover_big
        var jpeg: Data?
        if let s = coverURLString, let artURL = URL(string: s) {
            jpeg = try? await downloadJPEG(from: artURL)
        }
        guard jpeg != nil else { return nil }

        return OfficialTrackMetadata(
            title: chosen.title ?? title,
            artist: chosen.artist?.name ?? (artist ?? "Unknown Artist"),
            album: chosen.album?.title,
            artworkJPEG: jpeg
        )
    }

    private static func fetchRawResults(term: String, country: String, limit: Int) async -> [iTunesTrackItem] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = comps?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(iTunesSearchResponse.self, from: data) else {
            return []
        }
        return decoded.results
    }

    private static func queryStore(term: String, targetTitle: String, targetArtist: String?, country: String) async -> iTunesTrackItem? {
        let results = await fetchRawResults(term: term, country: country, limit: 10)
        guard !results.isEmpty else { return nil }

        // Strict match scoring prevents replacing a song's name & cover with an unrelated track.
        // Also tests swapped (title, artist) because Arabic pages sometimes flip "Song - Artist".
        var bestItem: iTunesTrackItem?
        var bestScore: Double = 0.0

        for item in results {
            var s = computeMatchScore(
                candidateTitle: item.trackName ?? "",
                candidateArtist: item.artistName ?? "",
                hasArtwork: item.artworkUrl100 != nil,
                targetTitle: targetTitle,
                targetArtist: targetArtist
            )
            if let artist = targetArtist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let swapped = computeMatchScore(
                    candidateTitle: item.trackName ?? "",
                    candidateArtist: item.artistName ?? "",
                    hasArtwork: item.artworkUrl100 != nil,
                    targetTitle: artist,
                    targetArtist: targetTitle
                )
                s = max(s, swapped)
            }
            if s > bestScore {
                bestScore = s
                bestItem = item
            }
        }

        // Reject weak guesses so unrelated tracks & covers are never applied
        guard bestScore >= 0.62 else {
            return nil
        }
        return bestItem
    }

    /// Computes a 0...1 similarity score between query title/artist and a catalog candidate.
    /// Supports Arabic <-> English transliteration via consonant-skeleton phonetic similarity
    /// (e.g. "عمرو دياب - تملي معاك" matches "Amr Diab - Tamly Maak" at ~0.93,
    /// while "Father Joseph John" or "Melo'Dine" are rejected at < 0.45).
    static func computeMatchScore(
        candidateTitle: String,
        candidateArtist: String,
        hasArtwork: Bool,
        targetTitle: String,
        targetArtist: String?
    ) -> Double {
        let qTitle = normalizedTokens(targetTitle)
        let rTitle = normalizedTokens(candidateTitle)
        guard !qTitle.isEmpty, !rTitle.isEmpty else { return 0.0 }

        let titleTokenScore = tokenOverlap(qTitle, rTitle)
        let titlePhonetic = phoneticSimilarity(targetTitle, candidateTitle)
        let titleSim = max(titleTokenScore, containsArabic(targetTitle) != containsArabic(candidateTitle) ? titlePhonetic : 0.0)

        var score: Double
        if let targetArtist, !targetArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let qArtist = normalizedTokens(targetArtist)
            let rArtist = normalizedTokens(candidateArtist)
            let artistTokenScore = (qArtist.isEmpty || rArtist.isEmpty) ? 0.0 : tokenOverlap(qArtist, rArtist)
            let artistPhonetic = phoneticSimilarity(targetArtist, candidateArtist)
            let artistSim = max(artistTokenScore, containsArabic(targetArtist) != containsArabic(candidateArtist) ? artistPhonetic : 0.0)

            // Both title AND artist must genuinely agree (prevents covers/tributes/wrong artists!)
            if titleSim < 0.55 || artistSim < 0.60 {
                return 0.0
            }
            score = titleSim * 0.60 + artistSim * 0.40
        } else {
            if titleSim < 0.65 {
                return 0.0
            }
            score = titleSim * 0.92
        }

        // Small penalty for obvious remixes/covers if query didn't ask for them
        let lowerCand = "\(candidateTitle) \(candidateArtist)".lowercased()
        let lowerQuery = "\(targetTitle) \(targetArtist ?? "")".lowercased()
        if (lowerCand.contains("remix") && !lowerQuery.contains("remix")) ||
           (lowerCand.contains("karaoke") && !lowerQuery.contains("karaoke")) ||
           (lowerCand.contains("cover") && !lowerQuery.contains("cover")) {
            score -= 0.18
        }

        if hasArtwork {
            score += 0.02
        }
        return min(1.0, max(0.0, score))
    }

    static func phoneticSkeleton(_ text: String) -> String {
        let map: [Character: String] = [
            "ا": "a", "أ": "a", "إ": "a", "آ": "a", "ى": "a", "ء": "", "ؤ": "w", "ئ": "y",
            "ب": "b", "ت": "t", "ث": "s", "ج": "g", "ح": "h", "خ": "kh", "د": "d", "ذ": "z",
            "ر": "r", "ز": "z", "س": "s", "ش": "sh", "ص": "s", "ض": "d", "ط": "t", "ظ": "z",
            "ع": "a", "غ": "gh", "ف": "f", "ق": "k", "ك": "k", "ل": "l", "م": "m", "ن": "n",
            "ه": "h", "ة": "h", "و": "w", "ي": "y"
        ]
        let lower = text.lowercased()
        var mapped = ""
        mapped.reserveCapacity(lower.count)
        for scalar in lower.unicodeScalars {
            if (0x064B...0x065F).contains(scalar.value) { continue } // strip tashkeel
            let ch = Character(scalar)
            if let rep = map[ch] {
                mapped.append(rep)
            } else if scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar) {
                mapped.append(ch)
            }
        }
        mapped = mapped
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "kh", with: "x")
            .replacingOccurrences(of: "gh", with: "q")
            .replacingOccurrences(of: "sh", with: "$")
            .replacingOccurrences(of: "oo", with: "w")
            .replacingOccurrences(of: "ou", with: "w")
            .replacingOccurrences(of: "ee", with: "y")
            .replacingOccurrences(of: "ie", with: "y")
            .replacingOccurrences(of: "j", with: "g")
            .replacingOccurrences(of: "q", with: "k")
            .replacingOccurrences(of: "c", with: "k")
            .replacingOccurrences(of: "z", with: "s")

        // Strip vowels/h and collapse repeated consonants
        var result = ""
        var last: Character?
        for ch in mapped {
            if ch == "a" || ch == "e" || ch == "i" || ch == "o" || ch == "u" || ch == "h" { continue }
            if ch != last {
                result.append(ch)
                last = ch
            }
        }
        return result
    }

    static func phoneticSimilarity(_ a: String, _ b: String) -> Double {
        let sa = Array(phoneticSkeleton(a))
        let sb = Array(phoneticSkeleton(b))
        guard !sa.isEmpty, !sb.isEmpty else { return 0.0 }
        if sa == sb { return 1.0 }
        let m = sa.count
        let n = sb.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0..<m {
            for j in 0..<n {
                if sa[i] == sb[j] {
                    dp[i + 1][j + 1] = dp[i][j] + 1
                } else {
                    dp[i + 1][j + 1] = max(dp[i][j + 1], dp[i + 1][j])
                }
            }
        }
        return (2.0 * Double(dp[m][n])) / Double(m + n)
    }

    static func containsArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }

    static func normalizedTokens(_ text: String) -> Set<String> {
        var s = text.lowercased()
            .replacingOccurrences(of: "أ", with: "ا")
            .replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ى", with: "ي")
        // Remove Arabic diacritics (tashkeel)
        let scalars = s.unicodeScalars.filter { !($0.value >= 0x064B && $0.value <= 0x065F) }
        s = String(String.UnicodeScalarView(scalars))
        let parts = s.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        return Set(parts)
    }

    static func tokenOverlap(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0.0 }
        let inter = a.intersection(b).count
        let denom = max(a.count, b.count)
        return Double(inter) / Double(denom)
    }

    static func downloadJPEG(from url: URL, referer: URL? = nil) async throws -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if let referer {
            request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            return nil
        }
        // Re-encode via UIImage (converts WebP/PNG/JPEG -> standard JPEG bytes for ID3v2.3 APIC)
        if let img = UIImage(data: data) {
            return img.jpegData(compressionQuality: 0.90)
        }
        return nil
    }
}
