import Combine
import Foundation
import UIKit

enum DownloadPhase: Equatable {
    case idle
    case analyzing
    case downloading(progress: Double, receivedMB: Double, totalMB: Double)
    case fetchingMetadata
    case embeddingTags
    case completed(message: String, fileURL: URL)
    case failed(String)
}

struct AlbumatySongResult: Identifiable, Equatable {
    let id: String
    let title: String
    let pageURL: URL
    var artist: String? = nil
    var artworkURL: URL? = nil
    var durationSeconds: Int? = nil
    var isBestMatch: Bool = false
}

struct ResolvedAudioLink {
    let mp3URL: URL
    let pageURL: URL
    let initialTitle: String
    let initialArtist: String?
    let artworkURL: URL?
}

/// Native URLSession Downloader with Smart Fuzzy / AI-style Search:
/// 1) Runs typo-tolerant Deezer + iTunes search to fix misspellings, Franco-Arabic & English titles.
/// 2) Expands queries intelligently for Albumaty (`search.php?q=...`) AND scans matching singer pages
///    (`singer/<ID>.html`) using Levenshtein + phonetic matching so 1-2 letter typos still hit the exact song.
/// 3) Disables URLCache on downloadSession and cleans temp files so storage never balloons.
@MainActor
final class AlbumatyDownloader: NSObject, ObservableObject {
    @Published var phase: DownloadPhase = .idle
    @Published var isBusy: Bool = false

    // Smart Song-Name Search State
    @Published var searchResults: [SongSearchResult] = []
    @Published var albumatyResults: [AlbumatySongResult] = []
    @Published var isSearching: Bool = false
    @Published var searchStatusMessage: String?
    @Published var didYouMeanSuggestion: String?
    @Published var selectedSearchTrack: SongSearchResult?
    @Published var activeAlbumatyID: String?
    @Published var failedNeedsDirectLink: Bool = false

    private var lastSearchQuery: String = ""
    private var searchTask: Task<Void, Never>?
    private var downloadSession: URLSession?
    private var activeTask: URLSessionDownloadTask?
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var tempDestinationURL: URL?

    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 180
        // Disable HTTP disk cache so downloaded MP3s are NEVER duplicated inside Caches/
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "User-Agent": Self.mobileUserAgent,
            "Accept-Language": "ar,en-US;q=0.9,en;q=0.8"
        ]
        self.downloadSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func reset() {
        activeTask?.cancel()
        activeTask = nil
        activeAlbumatyID = nil
        phase = .idle
        isBusy = false
        failedNeedsDirectLink = false
    }

    func clearSelectedTrack() {
        selectedSearchTrack = nil
    }

    func clearSearchResults() {
        searchTask?.cancel()
        searchResults = []
        albumatyResults = []
        searchStatusMessage = nil
        didYouMeanSuggestion = nil
    }

    // MARK: - Smart Fuzzy Search Pipeline (Deezer + iTunes + Albumaty Expanded + Singer Pages)

    func searchSongs(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearchResults()
            return
        }

        // Cancel any previous in-flight search so stale results never overwrite newer input
        searchTask?.cancel()
        lastSearchQuery = trimmed
        isSearching = true
        searchStatusMessage = nil
        didYouMeanSuggestion = nil
        failedNeedsDirectLink = false

        searchTask = Task { [weak self] in
            // 1. Query typo-tolerant Deezer + iTunes first (instant spell-correction & artist discovery!)
            let official = await iTunesMetadataService.searchTracks(query: trimmed)
            guard !Task.isCancelled, let self, self.lastSearchQuery == trimmed else { return }
            self.searchResults = official

            // Compute smart "Did you mean?" suggestion when catalog corrected a typo
            if let top = official.first {
                let normUser = SmartSongSearch.normalize(trimmed)
                let normTopTitle = SmartSongSearch.normalize(SmartSongSearch.stripParentheticals(top.title))
                let sim = SmartSongSearch.fuzzyScore(query: trimmed, title: top.title, artist: top.artist)
                if !normUser.isEmpty && !normTopTitle.isEmpty && normUser != normTopTitle && !normTopTitle.contains(normUser) && sim >= 0.45 {
                    self.didYouMeanSuggestion = "\(SmartSongSearch.stripParentheticals(top.title)) — \(top.artist)"
                }
            }

            // 2. Build smart expanded queries for Albumaty's literal search.php
            let expandedQueries = SmartSongSearch.buildAlbumatyQueries(rawQuery: trimmed, catalogHits: official)

            // 3. Detect Arabic singer name (from user query OR top Deezer/iTunes artist!)
            let split = SmartSongSearch.splitArtistAndSong(from: trimmed)
            let detectedArabicArtist = split.arabicArtist
                ?? official.first.flatMap { SmartSongSearch.arabicArtistName(for: $0.artist) }

            let songPartForRank = !split.songPart.isEmpty
                ? split.songPart
                : (official.first.map { SmartSongSearch.stripParentheticals($0.title) } ?? trimmed)

            async let searchHitsTask = Self.searchAlbumatyMulti(queries: expandedQueries)
            async let singerHitsTask: [AlbumatySongResult] = {
                guard let artistAr = detectedArabicArtist else { return [] }
                return await Self.searchAlbumatyViaSingerPage(
                    arabicArtist: artistAr,
                    songQuery: songPartForRank,
                    rawQuery: trimmed,
                    catalogTitles: official.prefix(3).map { $0.title }
                )
            }()

            let (directHits, singerHits) = await (searchHitsTask, singerHitsTask)
            guard !Task.isCancelled, self.lastSearchQuery == trimmed else { return }

            // Merge & deduplicate Albumaty results, then fuzzy-rank them all!
            var merged: [AlbumatySongResult] = []
            var seenIDs = Set<String>()
            for item in singerHits + directHits where !seenIDs.contains(item.id) {
                seenIDs.insert(item.id)
                merged.append(item)
            }

            let ranked = Self.rankAlbumatyResults(
                merged,
                rawQuery: trimmed,
                songPart: songPartForRank,
                catalogHits: official
            )

            self.isSearching = false
            self.albumatyResults = ranked

            if official.isEmpty && ranked.isEmpty {
                self.searchStatusMessage = "No matches found. Try typing the artist name or fewer words."
            } else if ranked.isEmpty && !official.isEmpty {
                self.searchStatusMessage = "Smart suggestion ready below — tap a song or search its Arabic title."
            }

            // Enrich top Albumaty rows that don't yet have artist/cover art
            if !ranked.isEmpty {
                let enriched = await Self.enrichAlbumatyResults(ranked)
                guard !Task.isCancelled, self.lastSearchQuery == trimmed else { return }
                self.albumatyResults = enriched
            }
        }
    }

    // MARK: - Direct One-Tap Download from an Albumaty Search Result

    func startDownload(
        albumatySong: AlbumatySongResult,
        libraryStore: TrackLibraryStore
    ) {
        activeTask?.cancel()
        selectedSearchTrack = nil
        activeAlbumatyID = albumatySong.id
        failedNeedsDirectLink = false
        isBusy = true
        phase = .analyzing

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await Self.resolveAudioLink(from: albumatySong.pageURL)
                try await self.downloadAndProcess(
                    resolved: resolved,
                    referer: albumatySong.pageURL,
                    overrideTrack: nil,
                    libraryStore: libraryStore
                )
            } catch is CancellationError {
                self.isBusy = false
                self.activeAlbumatyID = nil
                self.phase = .idle
            } catch {
                self.isBusy = false
                self.activeAlbumatyID = nil
                self.failedNeedsDirectLink = true
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Download from an Official Catalog Result (Uses Smart Fuzzy + Singer Page Lookup!)

    func startDownload(
        for track: SongSearchResult,
        rawQuery: String? = nil,
        libraryStore: TrackLibraryStore
    ) {
        activeTask?.cancel()
        selectedSearchTrack = track
        activeAlbumatyID = nil
        failedNeedsDirectLink = false
        isBusy = true
        phase = .analyzing

        let effectiveQuery: String? = {
            if let q = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                return q
            }
            return lastSearchQuery.isEmpty ? nil : lastSearchQuery
        }()

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await Self.searchAlbumatyForTrack(track, rawQuery: effectiveQuery)
                try await self.downloadAndProcess(
                    resolved: resolved,
                    referer: resolved.pageURL,
                    overrideTrack: track,
                    libraryStore: libraryStore
                )
            } catch is CancellationError {
                self.isBusy = false
                self.phase = .idle
            } catch {
                self.isBusy = false
                self.failedNeedsDirectLink = true
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Direct URL / Albumaty Page Download

    func startDownload(
        from inputURLString: String,
        overrideTrack: SongSearchResult? = nil,
        libraryStore: TrackLibraryStore
    ) {
        let trimmed = inputURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            phase = .failed("Please enter a valid http/https song URL or direct .mp3 link.")
            return
        }

        activeTask?.cancel()
        activeAlbumatyID = nil
        failedNeedsDirectLink = false
        isBusy = true
        phase = .analyzing

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await Self.resolveAudioLink(from: url)
                try await self.downloadAndProcess(
                    resolved: resolved,
                    referer: resolved.pageURL,
                    overrideTrack: overrideTrack,
                    libraryStore: libraryStore
                )
            } catch is CancellationError {
                self.isBusy = false
                self.phase = .idle
            } catch {
                self.isBusy = false
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Shared Download + Strict Metadata / ID3v2.3 Post-Processing

    private func downloadAndProcess(
        resolved: ResolvedAudioLink,
        referer: URL,
        overrideTrack: SongSearchResult?,
        libraryStore: TrackLibraryStore
    ) async throws {
        let rawSavedURL = try await performDownload(
            from: resolved.mp3URL,
            suggestedName: overrideTrack?.title ?? resolved.initialTitle,
            referer: referer
        )

        guard Self.isLikelyAudioFile(at: rawSavedURL) else {
            try? FileManager.default.removeItem(at: rawSavedURL)
            throw NSError(
                domain: "SpinDeckDL",
                code: -20,
                userInfo: [NSLocalizedDescriptionKey: "The link returned a web page instead of an audio file. Paste a direct .mp3 link instead."]
            )
        }

        self.phase = .fetchingMetadata
        let finalTitle: String
        let finalArtist: String
        let finalAlbum: String?
        var coverJPEG: Data?
        let coverSource: String?

        if let overrideTrack {
            finalTitle = overrideTrack.title
            finalArtist = overrideTrack.artist
            finalAlbum = overrideTrack.album
            if let artURL = overrideTrack.artworkURL600 ?? overrideTrack.artworkURL100 {
                coverJPEG = try? await iTunesMetadataService.downloadJPEG(from: artURL)
            }
            if coverJPEG == nil, let fallbackArt = resolved.artworkURL {
                coverJPEG = try? await iTunesMetadataService.downloadJPEG(from: fallbackArt, referer: resolved.pageURL)
            }
            coverSource = coverJPEG != nil ? "official cover" : nil
        } else {
            let cleaned = iTunesMetadataService.cleanTitleAndArtist(
                rawTitle: resolved.initialTitle,
                rawArtist: resolved.initialArtist
            )
            let official = await iTunesMetadataService.fetchOfficialMetadata(
                title: cleaned.title,
                artist: cleaned.artist
            )
            finalTitle = official?.title ?? cleaned.title
            finalArtist = official?.artist ?? (cleaned.artist ?? "Unknown Artist")
            finalAlbum = official?.album
            coverJPEG = official?.artworkJPEG
            if coverJPEG != nil {
                coverSource = "official HD cover"
            } else if let fallbackArt = resolved.artworkURL {
                coverJPEG = try? await iTunesMetadataService.downloadJPEG(from: fallbackArt, referer: resolved.pageURL)
                coverSource = coverJPEG != nil ? "album cover" : nil
            } else {
                coverSource = nil
            }
        }

        self.phase = .embeddingTags
        let finalURL = Self.renameSafely(
            fileURL: rawSavedURL,
            artist: finalArtist,
            title: finalTitle
        )

        var tagMessage = "Saved to Library"
        do {
            let embedded = try AudioTagWriter.embedID3v23(
                into: finalURL,
                title: finalTitle,
                artist: finalArtist,
                album: finalAlbum,
                artworkJPEG: coverJPEG
            )
            if let coverSource, embedded {
                tagMessage = "Saved with \(coverSource): \(finalArtist) – \(finalTitle)"
            } else if coverSource != nil {
                tagMessage = "Saved with \(coverSource) in Library: \(finalArtist) – \(finalTitle)"
            } else {
                tagMessage = "Saved as \(finalArtist) – \(finalTitle) (edit cover anytime in Library)"
            }
        } catch {
            tagMessage = "Saved audio file (tag write skipped: \(error.localizedDescription))"
        }

        let coverImage = coverJPEG.flatMap { UIImage(data: $0) }
        libraryStore.saveMetadata(
            for: finalURL,
            title: finalTitle,
            artist: finalArtist,
            album: finalAlbum,
            newArtwork: coverImage,
            removeExistingArtwork: false,
            writeToAudioFile: false
        )

        self.isBusy = false
        self.activeAlbumatyID = nil
        self.failedNeedsDirectLink = false
        self.phase = .completed(message: tagMessage, fileURL: finalURL)
    }

    // MARK: - Albumaty Smart Multi-Query & Singer-Page Fuzzy Search

    private static func searchAlbumatyMulti(queries: [String]) async -> [AlbumatySongResult] {
        guard !queries.isEmpty else { return [] }
        return await withTaskGroup(of: [AlbumatySongResult].self) { group in
            for q in queries.prefix(5) {
                group.addTask {
                    await Self.searchAlbumatyPages(query: q)
                }
            }
            var merged: [AlbumatySongResult] = []
            var seen = Set<String>()
            for await batch in group {
                for item in batch where !seen.contains(item.id) {
                    seen.insert(item.id)
                    merged.append(item)
                }
            }
            return merged
        }
    }

    /// Searches Albumaty for the Arabic singer's page (`singer/<ID>.html`) and fuzzy-matches
    /// all of that artist's songs (with duration!) so typos & Franco-Arabic still find the exact MP3.
    private static func searchAlbumatyViaSingerPage(
        arabicArtist: String,
        songQuery: String,
        rawQuery: String,
        catalogTitles: [String]
    ) async -> [AlbumatySongResult] {
        guard let searchHTML = await fetchHTML(url: makeAlbumatySearchURL(query: arabicArtist), timeout: 12) else {
            return []
        }

        let singerPattern = "<a[^>]+href=[\"'](https?://(?:www\\.)?albumaty\\.com/singer/([0-9]+)\\.html)[\"'][^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: singerPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        let normTarget = SmartSongSearch.normalize(arabicArtist)
        var bestSingerURL: URL?
        var bestSingerScore: Double = 0.0
        let range = NSRange(searchHTML.startIndex..., in: searchHTML)

        for match in regex.matches(in: searchHTML, options: [], range: range) {
            guard match.numberOfRanges >= 4,
                  let urlRange = Range(match.range(at: 1), in: searchHTML),
                  let nameRange = Range(match.range(at: 3), in: searchHTML) else { continue }
            let name = String(searchHTML[nameRange])
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Skip generic category links that share /singer/ URL pattern
            if name.contains("حزين") || name.contains("مهرجان") || name.contains("أغاني") || name.contains("اغاني") {
                continue
            }
            let s = SmartSongSearch.levenshteinSimilarity(normTarget, SmartSongSearch.normalize(name))
            if s > bestSingerScore, let u = URL(string: String(searchHTML[urlRange])) {
                bestSingerScore = s
                bestSingerURL = u
            }
        }

        guard bestSingerScore >= 0.72, let singerURL = bestSingerURL,
              let pageHTML = await fetchHTML(url: singerURL, timeout: 14) else {
            return []
        }

        // Parse song links on singer page (supports multiline <a> tags and extracts duration `الوقت : MM:SS`)
        let blockPattern = "<a[^>]+href=[\"'](https?://(?:www\\.)?albumaty\\.com/song/([0-9]+)\\.html)[\"'][^>]*>(.*?)</a>(?:[\\s\\S]{0,220}?الوقت\\s*:\\s*([0-9]{1,2}:[0-9]{2}))?"
        guard let songRegex = try? NSRegularExpression(pattern: blockPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        let targetCandidates = ([songQuery, rawQuery] + catalogTitles)
            .map { SmartSongSearch.stripParentheticals($0) }
            .filter { !$0.isEmpty }

        var scored: [(item: AlbumatySongResult, score: Double)] = []
        var seen = Set<String>()
        let pRange = NSRange(pageHTML.startIndex..., in: pageHTML)

        for match in songRegex.matches(in: pageHTML, options: [], range: pRange) {
            guard match.numberOfRanges >= 4,
                  let urlRange = Range(match.range(at: 1), in: pageHTML),
                  let idRange = Range(match.range(at: 2), in: pageHTML),
                  let titleRange = Range(match.range(at: 3), in: pageHTML),
                  let songURL = URL(string: String(pageHTML[urlRange])) else { continue }

            let id = String(pageHTML[idRange])
            guard !seen.contains(id) else { continue }
            seen.insert(id)

            let cleanTitle = String(pageHTML[titleRange])
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }

            var durSec: Int?
            if match.numberOfRanges >= 5, match.range(at: 4).location != NSNotFound,
               let dRange = Range(match.range(at: 4), in: pageHTML) {
                let parts = String(pageHTML[dRange]).split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 { durSec = parts[0] * 60 + parts[1] }
            }

            var bestScore = 0.0
            for q in targetCandidates {
                let s = SmartSongSearch.fuzzyScore(query: q, title: cleanTitle, artist: arabicArtist)
                if s > bestScore { bestScore = s }
            }

            if bestScore >= 0.56 {
                scored.append((
                    AlbumatySongResult(
                        id: id,
                        title: cleanTitle,
                        pageURL: songURL,
                        artist: arabicArtist,
                        artworkURL: nil,
                        durationSeconds: durSec
                    ),
                    bestScore
                ))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .prefix(8)
            .map { $0.item }
    }

    static func searchAlbumatyPages(query: String) async -> [AlbumatySongResult] {
        guard let url = makeAlbumatySearchURL(query: query),
              let html = await fetchHTML(url: url, timeout: 14) else {
            return []
        }

        let pattern = "<a[^>]+href=[\"'](https?://(?:www\\.)?albumaty\\.com/song/([0-9]+)\\.html)[\"'][^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        var results: [AlbumatySongResult] = []
        var seenIDs = Set<String>()
        let range = NSRange(html.startIndex..., in: html)

        for match in regex.matches(in: html, options: [], range: range) {
            guard match.numberOfRanges >= 4,
                  let urlRange = Range(match.range(at: 1), in: html),
                  let idRange = Range(match.range(at: 2), in: html),
                  let titleRange = Range(match.range(at: 3), in: html),
                  let pageURL = URL(string: String(html[urlRange])) else {
                continue
            }
            let id = String(html[idRange])
            guard !seenIDs.contains(id) else { continue }
            seenIDs.insert(id)

            let rawTitle = String(html[titleRange])
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !rawTitle.isEmpty else { continue }
            results.append(AlbumatySongResult(id: id, title: rawTitle, pageURL: pageURL))
        }

        return Array(results.prefix(15))
    }

    private static func rankAlbumatyResults(
        _ items: [AlbumatySongResult],
        rawQuery: String,
        songPart: String,
        catalogHits: [SongSearchResult]
    ) -> [AlbumatySongResult] {
        guard !items.isEmpty else { return [] }
        let refQueries = [rawQuery, songPart] + catalogHits.prefix(3).map { SmartSongSearch.stripParentheticals($0.title) }

        var scored = items.map { item -> (AlbumatySongResult, Double) in
            var best = 0.0
            for q in refQueries where !q.isEmpty {
                let s = SmartSongSearch.fuzzyScore(query: q, title: item.title, artist: item.artist)
                if s > best { best = s }
            }
            // Prefer cleaner/shorter exact song titles over remixes/covers when tied
            let lower = item.title.lowercased()
            if lower.contains("cover") || lower.contains("حفل") || lower.contains("جلسات") || lower.contains("ريمكس") {
                best -= 0.14
            }
            // Slight boost when duration aligns with top official track
            if let itemDur = item.durationSeconds, let topDur = catalogHits.first?.durationSeconds {
                if abs(itemDur - topDur) <= 8 { best += 0.10 }
            }
            return (item, best)
        }

        scored.sort {
            if abs($0.1 - $1.1) > 0.03 { return $0.1 > $1.1 }
            return $0.0.title.count < $1.0.title.count
        }

        return Array(scored.prefix(14).enumerated().map { idx, pair in
            var item = pair.0
            item.isBestMatch = (idx == 0 && pair.1 >= 0.68)
            return item
        })
    }

    private static func makeAlbumatySearchURL(query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents(string: "https://www.albumaty.com/search.php")
        comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return comps?.url
    }

    private static func fetchHTML(url: URL?, timeout: TimeInterval) async -> String? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("ar,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let lower = html.lowercased()
        if lower.contains("cf-challenge") || lower.contains("verify you are human") || lower.contains("captcha-delivery") {
            return nil
        }
        return html
    }

    private static func searchAlbumatyForTrack(_ track: SongSearchResult, rawQuery: String?) async throws -> ResolvedAudioLink {
        let baseQuery = (rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? rawQuery!.trimmingCharacters(in: .whitespacesAndNewlines)
            : track.title

        let expandedQueries = SmartSongSearch.buildAlbumatyQueries(rawQuery: baseQuery, catalogHits: [track])
        let artistAr = SmartSongSearch.arabicArtistName(for: track.artist)
            ?? SmartSongSearch.splitArtistAndSong(from: baseQuery).arabicArtist

        async let searchBatch = searchAlbumatyMulti(queries: expandedQueries)
        async let singerBatch: [AlbumatySongResult] = {
            guard let artistAr else { return [] }
            return await searchAlbumatyViaSingerPage(
                arabicArtist: artistAr,
                songQuery: track.title,
                rawQuery: baseQuery,
                catalogTitles: [track.title]
            )
        }()

        let (directHits, singerHits) = await (searchBatch, singerBatch)
        var candidates: [AlbumatySongResult] = []
        var seen = Set<String>()
        for hit in singerHits + directHits where !seen.contains(hit.id) {
            seen.insert(hit.id)
            candidates.append(hit)
        }

        guard !candidates.isEmpty else {
            throw NSError(
                domain: "SpinDeckDL",
                code: -404,
                userInfo: [NSLocalizedDescriptionKey: "Couldn't find \"\(track.artist) – \(track.title)\" on Albumaty. Try searching the Arabic song title or tap \"Use Direct Link\"."]
            )
        }

        let ranked = rankAlbumatyResults(candidates, rawQuery: baseQuery, songPart: track.title, catalogHits: [track])
        let topCandidates = Array(ranked.prefix(8))

        // Fetch top 8 song pages concurrently and REQUIRE a verified artist match
        let resolvedList: [(cand: AlbumatySongResult, resolved: ResolvedAudioLink)] = await withTaskGroup(of: (AlbumatySongResult, ResolvedAudioLink)?.self) { group in
            for cand in topCandidates {
                group.addTask {
                    guard let res = try? await Self.resolveAudioLink(from: cand.pageURL) else { return nil }
                    return (cand, res)
                }
            }
            var collected: [(AlbumatySongResult, ResolvedAudioLink)] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }

        let artistTokens = iTunesMetadataService.normalizedTokens(track.artist)
        var bestMatch: (resolved: ResolvedAudioLink, score: Double)?

        for (cand, resolved) in resolvedList {
            let pageArtist = resolved.initialArtist ?? ""
            guard !pageArtist.isEmpty else { continue }

            let pageArtistTokens = iTunesMetadataService.normalizedTokens(pageArtist)
            let tokenSim = (!artistTokens.isEmpty && !pageArtistTokens.isEmpty)
                ? iTunesMetadataService.tokenOverlap(artistTokens, pageArtistTokens)
                : 0.0
            let phoneticSim = iTunesMetadataService.phoneticSimilarity(track.artist, pageArtist)
            let aliasMatch = (artistAr != nil && SmartSongSearch.levenshteinSimilarity(
                SmartSongSearch.normalize(artistAr!),
                SmartSongSearch.normalize(pageArtist)
            ) >= 0.72) ? 0.92 : 0.0
            let artistSim = max(tokenSim, max(phoneticSim, aliasMatch))

            guard artistSim >= 0.62 else { continue }

            let titleSim = max(
                SmartSongSearch.fuzzyScore(query: track.title, title: resolved.initialTitle),
                SmartSongSearch.fuzzyScore(query: baseQuery, title: resolved.initialTitle)
            )
            var totalScore = artistSim * 0.60 + titleSim * 0.40
            if let candDur = cand.durationSeconds, let trackDur = track.durationSeconds, abs(candDur - trackDur) <= 8 {
                totalScore += 0.12
            }
            if bestMatch == nil || totalScore > bestMatch!.score {
                bestMatch = (resolved, totalScore)
            }
        }

        if let bestMatch {
            return bestMatch.resolved
        }

        throw NSError(
            domain: "SpinDeckDL",
            code: -404,
            userInfo: [NSLocalizedDescriptionKey: "Found songs named \"\(track.title)\", but none matched artist \"\(track.artist)\". Pick the exact singer directly from the green Albumaty list above!"]
        )
    }

    /// Concurrently fetches singer name (`og:audio:artist`) and cover thumbnail (`og:image`)
    /// for each Albumaty search result so duplicate song titles are clearly separated.
    static func enrichAlbumatyResults(_ items: [AlbumatySongResult]) async -> [AlbumatySongResult] {
        let targets = Array(items.prefix(12))
        let enrichedMap: [String: (artist: String?, artworkURL: URL?)] = await withTaskGroup(of: (String, String?, URL?).self) { group in
            for item in targets {
                group.addTask {
                    let meta = await Self.fetchAlbumatyPreviewMeta(from: item.pageURL)
                    return (item.id, meta.artist, meta.artworkURL)
                }
            }
            var map: [String: (artist: String?, artworkURL: URL?)] = [:]
            for await (id, artist, art) in group {
                map[id] = (artist, art)
            }
            return map
        }

        return items.map { item in
            guard let extra = enrichedMap[item.id] else { return item }
            var copy = item
            if let a = extra.artist, !a.isEmpty { copy.artist = a }
            if let img = extra.artworkURL { copy.artworkURL = img }
            return copy
        }
    }

    private static func fetchAlbumatyPreviewMeta(from url: URL) async -> (artist: String?, artworkURL: URL?) {
        guard let html = await fetchHTML(url: url, timeout: 10) else { return (nil, nil) }

        let artist = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:audio:artist[\"'][^>]+content=[\"']([^\"']+)[\"']")?
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawImage = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']")
            ?? extractFirstMatch(in: html, pattern: "<meta[^>]+name=[\"']twitter:image[\"'][^>]+content=[\"']([^\"']+)[\"']")
        var artworkURL: URL?
        if let rawImage {
            let trimmedImg = rawImage.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerImg = trimmedImg.lowercased()
            if !lowerImg.contains("empty.png") && !lowerImg.contains("favicon") && !lowerImg.contains("logo") && !lowerImg.contains("placeholder") {
                artworkURL = URL(string: trimmedImg)?.scheme != nil
                    ? URL(string: trimmedImg)
                    : URL(string: trimmedImg, relativeTo: url)?.absoluteURL
            }
        }
        return (artist, artworkURL)
    }

    // MARK: - Link Resolution (Direct MP3 or Albumaty Song Page HTML Parser)

    private static func resolveAudioLink(from url: URL) async throws -> ResolvedAudioLink {
        let lowerExt = url.pathExtension.lowercased()
        let directExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac"]
        if directExtensions.contains(lowerExt) {
            let guess = url.deletingPathExtension().lastPathComponent
            let cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: guess)
            return ResolvedAudioLink(mp3URL: url, pageURL: url, initialTitle: cleaned.title, initialArtist: cleaned.artist, artworkURL: nil)
        }

        var request = URLRequest(url: url)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("ar,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "SpinDeckDL", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid server response."])
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("audio/") || contentType.contains("mpeg") {
            let guess = url.deletingPathExtension().lastPathComponent
            let cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: guess)
            return ResolvedAudioLink(mp3URL: url, pageURL: url, initialTitle: cleaned.title, initialArtist: cleaned.artist, artworkURL: nil)
        }

        if http.statusCode == 403 || http.statusCode == 503 {
            throw NSError(
                domain: "SpinDeckDL",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "This website blocked automated access (HTTP \(http.statusCode)). Paste the direct .mp3 download link instead."]
            )
        }

        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw NSError(domain: "SpinDeckDL", code: -2, userInfo: [NSLocalizedDescriptionKey: "Could not read web page content."])
        }

        let lowerHTML = html.lowercased()
        if lowerHTML.contains("cf-challenge") || lowerHTML.contains("verify you are human") || lowerHTML.contains("captcha-delivery") {
            throw NSError(
                domain: "SpinDeckDL",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "This page is protected by a human-verification check. Open it in Safari and copy the direct .mp3 link."]
            )
        }

        let metaArtist = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:audio:artist[\"'][^>]+content=[\"']([^\"']+)[\"']")?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawTitle = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"']")
            ?? extractFirstMatch(in: html, pattern: "<h1[^>]*>\\s*([^<]+)\\s*</h1>")
            ?? extractFirstMatch(in: html, pattern: "<title[^>]*>\\s*([^<]+)\\s*</title>")
            ?? url.lastPathComponent

        var cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: rawTitle, rawArtist: metaArtist)
        if let metaArtist, !metaArtist.isEmpty {
            cleaned.title = cleaned.title
                .replacingOccurrences(of: " - \(metaArtist)", with: "")
                .replacingOccurrences(of: "\(metaArtist) - ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—|"))
        }

        let rawImage = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']")
            ?? extractFirstMatch(in: html, pattern: "<meta[^>]+name=[\"']twitter:image[\"'][^>]+content=[\"']([^\"']+)[\"']")
        var fallbackArtworkURL: URL?
        if let rawImage {
            let trimmedImg = rawImage.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerImg = trimmedImg.lowercased()
            if !lowerImg.contains("empty.png") && !lowerImg.contains("favicon") && !lowerImg.contains("logo") && !lowerImg.contains("placeholder") {
                if let direct = URL(string: trimmedImg), direct.scheme != nil {
                    fallbackArtworkURL = direct
                } else {
                    fallbackArtworkURL = URL(string: trimmedImg, relativeTo: url)?.absoluteURL
                }
            }
        }

        let unescapedHTML = html.replacingOccurrences(of: "\\/", with: "/")
        var candidates: [String] = []

        let patterns = [
            "<meta[^>]+property=[\"']og:audio[\"'][^>]+content=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']",
            "<audio[^>]+src=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']",
            "https?://[^\"'\\s<>]+\\.mp3(?:\\?[^\"'\\s<>]*)?",
            "href=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']",
            "src=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']"
        ]

        for pat in patterns {
            for match in extractAllMatches(in: unescapedHTML, pattern: pat) {
                let normalized = match.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "&amp;", with: "&")
                if !normalized.isEmpty && !candidates.contains(normalized) {
                    candidates.append(normalized)
                }
            }
        }

        let resolvedURLs: [URL] = candidates.compactMap { raw in
            if let direct = URL(string: raw), direct.scheme != nil {
                return direct
            }
            return URL(string: raw, relativeTo: url)?.absoluteURL
        }

        guard let bestMP3 = resolvedURLs.sorted(by: { score(url: $0) > score(url: $1) }).first else {
            throw NSError(
                domain: "SpinDeckDL",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "No direct .mp3 link was found on this page. Copy the direct audio link (.mp3) and paste it here."]
            )
        }

        return ResolvedAudioLink(mp3URL: bestMP3, pageURL: url, initialTitle: cleaned.title, initialArtist: cleaned.artist, artworkURL: fallbackArtworkURL)
    }

    private static func score(url: URL) -> Int {
        let s = url.absoluteString.lowercased()
        var pts = 0
        if s.contains("_audio/") { pts += 4 }
        if s.contains("albumaty") || s.contains("albomaty") { pts += 2 }
        if s.contains("download") || s.contains("/dl/") || s.contains("cdn") || s.contains("serv") { pts += 3 }
        if s.contains("320") { pts += 2 }
        if s.contains("preview") || s.contains("ringtone") || s.contains("sample") { pts -= 4 }
        return pts
    }

    private static func extractFirstMatch(in text: String, pattern: String) -> String? {
        extractAllMatches(in: text, pattern: pattern).first
    }

    private static func extractAllMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            let targetIndex = match.numberOfRanges >= 2 ? 1 : 0
            guard let r = Range(match.range(at: targetIndex), in: text) else { return nil }
            return String(text[r])
        }
    }

    // MARK: - URLSession downloadTask Wrapper

    private func performDownload(from remoteURL: URL, suggestedName: String, referer: URL) async throws -> URL {
        let ext = remoteURL.pathExtension.lowercased()
        let finalExt = ["mp3", "m4a", "wav", "aac", "flac"].contains(ext) ? ext : "mp3"
        let safeName = Self.sanitizeFilename(suggestedName)
        let destURL = TrackLibraryStore.tracksDirectory
            .appendingPathComponent("\(safeName)_\(Int(Date().timeIntervalSince1970)).\(finalExt)")
        tempDestinationURL = destURL

        var request = URLRequest(url: remoteURL)
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        phase = .downloading(progress: 0, receivedMB: 0, totalMB: 0)

        return try await withCheckedThrowingContinuation { continuation in
            self.downloadContinuation = continuation
            guard let session = self.downloadSession else {
                continuation.resume(throwing: NSError(domain: "SpinDeckDL", code: -10, userInfo: [NSLocalizedDescriptionKey: "Download session unavailable."]))
                self.downloadContinuation = nil
                return
            }
            let task = session.downloadTask(with: request)
            self.activeTask = task
            task.resume()
        }
    }

    private static func renameSafely(fileURL: URL, artist: String, title: String) -> URL {
        let fm = FileManager.default
        let ext = fileURL.pathExtension.isEmpty ? "mp3" : fileURL.pathExtension
        let baseName: String
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanArtist.isEmpty && cleanArtist != "Unknown Artist" && cleanArtist != "SpinDeck Audio" {
            baseName = sanitizeFilename("\(cleanArtist) - \(cleanTitle)")
        } else {
            baseName = sanitizeFilename(cleanTitle)
        }

        let dir = fileURL.deletingLastPathComponent()
        var target = dir.appendingPathComponent("\(baseName).\(ext)")
        if target == fileURL { return fileURL }

        var counter = 2
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(baseName) (\(counter)).\(ext)")
            counter += 1
        }

        do {
            try fm.moveItem(at: fileURL, to: target)
            return target
        } catch {
            return fileURL
        }
    }

    static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = name.components(separatedBy: invalid).joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let trimmed = String(cleaned.prefix(90))
        return trimmed.isEmpty ? "Track" : trimmed
    }

    private static func isLikelyAudioFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), head.count >= 4 else { return false }

        if let prefix = String(data: head, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           prefix.hasPrefix("<!doc") || prefix.hasPrefix("<html") || prefix.hasPrefix("{") {
            return false
        }

        let b = [UInt8](head)
        if b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 { return true }
        if b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 { return true }
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 { return true }
        if b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43 { return true }
        if b.count >= 8 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 { return true }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return size > 50_000
    }
}

// MARK: - URLSessionDownloadDelegate

extension AlbumatyDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let receivedMB = Double(totalBytesWritten) / 1_048_576.0
        let totalMB = totalBytesExpectedToWrite > 0 ? Double(totalBytesExpectedToWrite) / 1_048_576.0 : 0
        let progress = totalBytesExpectedToWrite > 0
            ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : 0.0

        Task { @MainActor [weak self] in
            self?.phase = .downloading(progress: progress, receivedMB: receivedMB, totalMB: totalMB)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fm = FileManager.default
        let tempCopy = fm.temporaryDirectory.appendingPathComponent("dl_\(UUID().uuidString).audio")
        do {
            try? fm.removeItem(at: tempCopy)
            try fm.moveItem(at: location, to: tempCopy)
        } catch {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cont = self.downloadContinuation
                self.downloadContinuation = nil
                self.activeTask = nil
                cont?.resume(throwing: error)
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let cont = self.downloadContinuation
            self.downloadContinuation = nil
            self.activeTask = nil

            guard let dest = self.tempDestinationURL else {
                try? fm.removeItem(at: tempCopy)
                cont?.resume(throwing: NSError(domain: "SpinDeckDL", code: -11, userInfo: [NSLocalizedDescriptionKey: "Missing download destination."]))
                return
            }

            do {
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: tempCopy, to: dest)
                cont?.resume(returning: dest)
            } catch {
                try? fm.removeItem(at: tempCopy)
                cont?.resume(throwing: error)
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cont = self.downloadContinuation
            self.downloadContinuation = nil
            self.activeTask = nil
            cont?.resume(throwing: error)
        }
    }
}
