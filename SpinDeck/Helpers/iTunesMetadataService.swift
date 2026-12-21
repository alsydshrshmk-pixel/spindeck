import Foundation
import UIKit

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
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let artworkUrl100: String?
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

    /// Searches iTunes Search API (EG storefront first for Arabic catalog accuracy, then US/global fallback).
    static func fetchOfficialMetadata(title: String, artist: String?) async -> OfficialTrackMetadata? {
        let queryParts = [artist, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let query = queryParts.joined(separator: " ")
        guard !query.isEmpty else { return nil }

        // Try EG store first (great for Amr Diab, Cairokee, Wegz, Tamer Hosny, etc.), then global
        for country in ["EG", "US"] {
            if let hit = await queryStore(term: query, country: country) {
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

    private static func queryStore(term: String, country: String) async -> iTunesTrackItem? {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = comps?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(iTunesSearchResponse.self, from: data),
              !decoded.results.isEmpty else {
            return nil
        }

        // Prefer first item with artwork
        return decoded.results.first(where: { $0.artworkUrl100 != nil }) ?? decoded.results.first
    }

    private static func downloadJPEG(from url: URL) async throws -> Data? {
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
