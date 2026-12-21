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
}

struct ResolvedAudioLink {
    let mp3URL: URL
    let pageURL: URL
    let initialTitle: String
    let initialArtist: String?
    let artworkURL: URL?
}

/// Native URLSession Downloader supporting:
/// 1) Parallel Song-Name Search across Albumaty (`search.php?q=...`) AND iTunes official catalog.
/// 2) One-tap direct download from Albumaty song results (with automatic iTunes/Deezer/Albumaty cover art).
/// 3) Direct Albumaty page URL or direct `.mp3`/`.m4a`/`.wav` URL fallback.
/// 4) Phonetic + strict match scoring so wrong song names or album covers are NEVER embedded.
@MainActor
final class AlbumatyDownloader: NSObject, ObservableObject {
    @Published var phase: DownloadPhase = .idle
    @Published var isBusy: Bool = false

    // Song-Name Search State
    @Published var searchResults: [SongSearchResult] = []
    @Published var albumatyResults: [AlbumatySongResult] = []
    @Published var isSearching: Bool = false
    @Published var searchStatusMessage: String?
    @Published var selectedSearchTrack: SongSearchResult?
    @Published var activeAlbumatyID: String?
    @Published var failedNeedsDirectLink: Bool = false

    private var lastSearchQuery: String = ""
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
        searchResults = []
        albumatyResults = []
        searchStatusMessage = nil
    }

    // MARK: - Parallel Song-Name Search (Albumaty + iTunes Official Catalog)

    func searchSongs(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearchResults()
            return
        }

        lastSearchQuery = trimmed
        isSearching = true
        searchStatusMessage = nil
        failedNeedsDirectLink = false

        Task { [weak self] in
            async let iTunesHits = iTunesMetadataService.searchTracks(query: trimmed)
            async let albumatyHits = Self.searchAlbumatyPages(query: trimmed)
            let (official, direct) = await (iTunesHits, albumatyHits)

            guard let self else { return }
            self.isSearching = false
            self.searchResults = official
            self.albumatyResults = direct

            if official.isEmpty && direct.isEmpty {
                self.searchStatusMessage = "No matches found. Try typing the Arabic song title (e.g. تملي معاك) or use Direct Link."
            } else if direct.isEmpty && !official.isEmpty {
                self.searchStatusMessage = "Tip: Albumaty indexes Arabic song titles. If a download isn't found, search the song name in Arabic (e.g. تملي معاك)."
            }

            // Enrich Albumaty results in parallel with real singer name & cover art
            if !direct.isEmpty {
                let enriched = await Self.enrichAlbumatyResults(direct)
                if self.lastSearchQuery == trimmed {
                    self.albumatyResults = enriched
                }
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

    // MARK: - Download from an Official iTunes Result (uses Arabic rawQuery too!)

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

    // MARK: - Albumaty Real Search Endpoint (`https://www.albumaty.com/search.php?q=...`)

    static func searchAlbumatyPages(query: String) async -> [AlbumatySongResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var comps = URLComponents(string: "https://www.albumaty.com/search.php")
        comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let searchURL = comps?.url else { return [] }

        var request = URLRequest(url: searchURL)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("ar,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }

        let lowerHTML = html.lowercased()
        if lowerHTML.contains("cf-challenge") || lowerHTML.contains("verify you are human") || lowerHTML.contains("captcha-delivery") {
            return []
        }

        // Exact Albumaty search result format: <a href="https://www.albumaty.com/song/<ID>.html">Title</a>
        let pattern = "<a[^>]+href=[\"'](https?://(?:www\\.)?albumaty\\.com/song/([0-9]+)\\.html)[\"'][^>]*>([^<]+)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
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
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !rawTitle.isEmpty else { continue }
            results.append(AlbumatySongResult(id: id, title: rawTitle, pageURL: pageURL))
        }

        return Array(results.prefix(15))
    }

    private static func searchAlbumatyForTrack(_ track: SongSearchResult, rawQuery: String?) async throws -> ResolvedAudioLink {
        // Build prioritized search terms:
        // Albumaty's search.php matches song titles in Arabic separately (NOT "artist + title" combined!).
        var queries: [String] = []
        if let raw = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            queries.append(raw)
        }
        if !track.title.isEmpty && !queries.contains(track.title) {
            queries.append(track.title)
        }
        if let album = track.album?.trimmingCharacters(in: .whitespacesAndNewlines),
           !album.isEmpty,
           album.lowercased() != track.title.lowercased(),
           !album.lowercased().contains("single"),
           !queries.contains(album) {
            queries.append(album)
        }

        // Collect unique candidate pages across queries
        var candidates: [AlbumatySongResult] = []
        var seen = Set<String>()
        for q in queries {
            let hits = await searchAlbumatyPages(query: q)
            for hit in hits where !seen.contains(hit.id) {
                seen.insert(hit.id)
                candidates.append(hit)
            }
            if !candidates.isEmpty && containsArabic(q) {
                break
            }
        }

        guard !candidates.isEmpty else {
            let tip = containsArabic(rawQuery ?? "")
                ? "Try searching with just the song title in the Search box above, or tap \"Use Direct Link\"."
                : "Albumaty indexes songs in Arabic. Search the song title in Arabic (e.g. تملي معاك) or tap \"Use Direct Link\"."
            throw NSError(
                domain: "SpinDeckDL",
                code: -404,
                userInfo: [NSLocalizedDescriptionKey: "Couldn't find \"\(track.artist) – \(track.title)\" on Albumaty. \(tip)"]
            )
        }

        // Score candidates by title overlap with rawQuery or track.title, preferring shorter exact title matches
        let rawTokens = iTunesMetadataService.normalizedTokens(rawQuery ?? "")
        let titleTokens = iTunesMetadataService.normalizedTokens(track.title)
        let artistTokens = iTunesMetadataService.normalizedTokens(track.artist)

        let ranked = candidates.sorted { a, b in
            let sa = candidateTitleScore(a.title, rawTokens: rawTokens, titleTokens: titleTokens)
            let sb = candidateTitleScore(b.title, rawTokens: rawTokens, titleTokens: titleTokens)
            if abs(sa - sb) > 0.05 { return sa > sb }
            return a.title.count < b.title.count
        }

        // Inspect top 8 candidate song pages concurrently and REQUIRE a verified artist match
        // so songs sharing the same title never silently download the wrong singer!
        let topCandidates = Array(ranked.prefix(8))
        let resolvedList: [ResolvedAudioLink] = await withTaskGroup(of: ResolvedAudioLink?.self) { group in
            for cand in topCandidates {
                group.addTask {
                    try? await Self.resolveAudioLink(from: cand.pageURL)
                }
            }
            var collected: [ResolvedAudioLink] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }

        // Score every resolved page strictly on artist similarity + title similarity
        var bestMatch: (resolved: ResolvedAudioLink, score: Double)?
        for resolved in resolvedList {
            let pageArtist = resolved.initialArtist ?? ""
            guard !pageArtist.isEmpty else { continue }

            let pageArtistTokens = iTunesMetadataService.normalizedTokens(pageArtist)
            let tokenArtistSim = (!artistTokens.isEmpty && !pageArtistTokens.isEmpty)
                ? iTunesMetadataService.tokenOverlap(artistTokens, pageArtistTokens)
                : 0.0
            let phoneticArtistSim = iTunesMetadataService.phoneticSimilarity(track.artist, pageArtist)
            let artistSim = max(tokenArtistSim, phoneticArtistSim)

            // Reject any page belonging to a different artist
            guard artistSim >= 0.62 else { continue }

            let titleSim = candidateTitleScore(resolved.initialTitle, rawTokens: rawTokens, titleTokens: titleTokens)
            let totalScore = artistSim * 0.65 + titleSim * 0.35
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
            userInfo: [NSLocalizedDescriptionKey: "Multiple songs match \"\(track.title)\", but none matched artist \"\(track.artist)\". Pick the exact singer directly from the green Albumaty list above!"]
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
        var request = URLRequest(url: url)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("ar,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 10

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return (nil, nil)
        }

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

    private static func candidateTitleScore(_ title: String, rawTokens: Set<String>, titleTokens: Set<String>) -> Double {
        let tTokens = iTunesMetadataService.normalizedTokens(title)
        let sRaw = rawTokens.isEmpty ? 0.0 : iTunesMetadataService.tokenOverlap(rawTokens, tTokens)
        let sTitle = titleTokens.isEmpty ? 0.0 : iTunesMetadataService.tokenOverlap(titleTokens, tTokens)
        return max(sRaw, sTitle)
    }

    private static func containsArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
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
        // If og:title is "تملي معاك - عمرو دياب" and og:audio:artist is "عمرو دياب", strip redundant artist suffix from title
        if let metaArtist, !metaArtist.isEmpty {
            cleaned.title = cleaned.title
                .replacingOccurrences(of: " - \(metaArtist)", with: "")
                .replacingOccurrences(of: "\(metaArtist) - ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—|"))
        }

        // Extract real album cover art URL (skipping generic site logos / empty placeholders)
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

        // Prefer og:audio and <audio src> first, then general MP3 URLs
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
