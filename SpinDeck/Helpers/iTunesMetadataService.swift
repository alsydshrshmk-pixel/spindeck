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

    /// Searches public iTunes catalog by song name/artist so users can pick the EXACT track before downloading.
    static func searchTracks(query: String) async -> [SongSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var collected: [SongSearchResult] = []
        var seenIDs = Set<String>()

        for country in ["EG", "US"] {
            let hits = await fetchRawResults(term: trimmed, country: country, limit: 12)
            for item in hits {
                guard let title = item.trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      let artist = item.artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty else {
                    continue
                }
                let uniqueID = item.trackId.map(String.init) ?? "\(artist.lowercased())|\(title.lowercased())"
                guard !seenIDs.contains(uniqueID) else { continue }
                seenIDs.insert(uniqueID)

                let url100 = item.artworkUrl100.flatMap { URL(string: $0) }
                let url600 = item.artworkUrl100
                    .map { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }
                    .flatMap { URL(string: $0) }

                collected.append(
                    SongSearchResult(
                        id: uniqueID,
                        title: title,
                        artist: artist,
                        album: item.collectionName,
                        artworkURL600: url600 ?? url100,
                        artworkURL100: url100,
                        durationSeconds: item.trackTimeMillis.map { max(1, $0 / 1000) }
                    )
                )
            }
            if collected.count >= 10 { break }
        }

        return Array(collected.prefix(15))
    }

    /// Searches iTunes Search API (EG storefront first for Arabic catalog accuracy, then US/global fallback).
    static func fetchOfficialMetadata(title: String, artist: String?) async -> OfficialTrackMetadata? {
        let queryParts = [artist, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let query = queryParts.joined(separator: " ")
        guard !query.isEmpty else { return nil }

        // Try EG store first (great for Amr Diab, Cairokee, Wegz, Tamer Hosny, etc.), then global
        for country in ["EG", "US"] {
            if let hit = await queryStore(term: query, targetTitle: title, targetArtist: artist, country: country) {
                var artworkData: Data?
                if let url100 = hit.artworkUrl100 {
                    // Upgrade 100x100bb -> 600x600bb high-res artwork
                    let hiResString = url100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
                    if let hiResURL = URL(string: hiResString) {
                        artworkData = try? await downloadJPEG(from: hiResURL)
                    }
                    if artworkData == nil, let fallbackURL = URL(string: url100) {
                        artworkData = try? await downloadJPEG(from: fallbackURL)
                    }
                }

                return OfficialTrackMetadata(
                    title: hit.trackName ?? title,
                    artist: hit.artistName ?? (artist ?? "Unknown Artist"),
                    album: hit.collectionName,
                    artworkJPEG: artworkData
                )
            }
        }
        return nil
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
            var s = matchScore(item: item, targetTitle: targetTitle, targetArtist: targetArtist)
            if let artist = targetArtist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let swapped = matchScore(item: item, targetTitle: artist, targetArtist: targetTitle)
                s = max(s, swapped)
            }
            if s > bestScore {
                bestScore = s
                bestItem = item
            }
        }

        // Reject weak guesses so the original filename/cover stays untouched
        guard bestScore >= 0.58 else {
            return nil
        }
        return bestItem
    }

    /// Computes a 0...1 similarity score between query title/artist and an iTunes candidate.
    private static func matchScore(item: iTunesTrackItem, targetTitle: String, targetArtist: String?) -> Double {
        let qTitle = normalizedTokens(targetTitle)
        let rTitle = normalizedTokens(item.trackName ?? "")
        guard !qTitle.isEmpty, !rTitle.isEmpty else { return 0.0 }

        let titleOverlap = tokenOverlap(qTitle, rTitle)
        let exactTitleBonus = (qTitle == rTitle) ? 0.25 : 0.0

        var score: Double
        if let targetArtist, !targetArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let qArtist = normalizedTokens(targetArtist)
            let rArtist = normalizedTokens(item.artistName ?? "")
            let artistOverlap = qArtist.isEmpty || rArtist.isEmpty ? 0.0 : tokenOverlap(qArtist, rArtist)
            score = titleOverlap * 0.65 + artistOverlap * 0.35 + exactTitleBonus
            if titleOverlap < 0.40 { score *= 0.35 }
            if !qArtist.isEmpty && !rArtist.isEmpty && artistOverlap < 0.25 { score *= 0.55 }
        } else {
            score = titleOverlap * 0.90 + exactTitleBonus
        }

        if item.artworkUrl100 != nil {
            score += 0.02
        }
        return min(1.0, score)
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

    static func downloadJPEG(from url: URL) async throws -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        // Re-encode via UIImage to guarantee standard JPEG bytes for ID3v2.3 APIC
        if let img = UIImage(data: data) {
            return img.jpegData(compressionQuality: 0.88)
        }
        return data
    }
}
