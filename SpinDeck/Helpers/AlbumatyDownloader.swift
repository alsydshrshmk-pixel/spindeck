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

struct ResolvedAudioLink {
    let mp3URL: URL
    let initialTitle: String
    let initialArtist: String?
}

/// Native URLSession Downloader supporting:
/// 1) Song-Name Search (iTunes official catalog for exact title/artist/cover -> matching Albumaty MP3 page).
/// 2) Direct Albumaty page URL or direct `.mp3`/`.m4a`/`.wav` URL.
/// 3) Strict match scoring so wrong song names or album covers are NEVER embedded.
@MainActor
final class AlbumatyDownloader: NSObject, ObservableObject {
    @Published var phase: DownloadPhase = .idle
    @Published var isBusy: Bool = false

    // Song-Name Search State
    @Published var searchResults: [SongSearchResult] = []
    @Published var isSearching: Bool = false
    @Published var searchStatusMessage: String?
    @Published var selectedSearchTrack: SongSearchResult?
    @Published var failedNeedsDirectLink: Bool = false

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
        phase = .idle
        isBusy = false
        failedNeedsDirectLink = false
    }

    func clearSelectedTrack() {
        selectedSearchTrack = nil
    }

    // MARK: - Song-Name Search (iTunes Official Catalog)

    func searchSongs(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            searchStatusMessage = nil
            return
        }

        isSearching = true
        searchStatusMessage = nil
        failedNeedsDirectLink = false

        Task { [weak self] in
            let hits = await iTunesMetadataService.searchTracks(query: trimmed)
            guard let self else { return }
            self.isSearching = false
            self.searchResults = hits
            if hits.isEmpty {
                self.searchStatusMessage = "No exact matches found. Try adding the artist name or switch to Direct Link."
            }
        }
    }

    /// Searches Albumaty for the exact track chosen by the user, downloads the MP3,
    /// and embeds the exact official title, artist, album, and 600×600 cover art.
    func startDownload(
        for track: SongSearchResult,
        libraryStore: TrackLibraryStore
    ) {
        activeTask?.cancel()
        selectedSearchTrack = track
        failedNeedsDirectLink = false
        isBusy = true
        phase = .analyzing

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await Self.searchAlbumatyForTrack(track)
                try await self.downloadAndProcess(
                    resolved: resolved,
                    referer: resolved.mp3URL,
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
        failedNeedsDirectLink = false
        isBusy = true
        phase = .analyzing

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await Self.resolveAudioLink(from: url)
                try await self.downloadAndProcess(
                    resolved: resolved,
                    referer: url,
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
        let coverJPEG: Data?
        let matchedOfficially: Bool

        if let overrideTrack {
            // Use the EXACT official track & cover the user picked from search!
            finalTitle = overrideTrack.title
            finalArtist = overrideTrack.artist
            finalAlbum = overrideTrack.album
            if let artURL = overrideTrack.artworkURL600 ?? overrideTrack.artworkURL100 {
                coverJPEG = try? await iTunesMetadataService.downloadJPEG(from: artURL)
            } else {
                coverJPEG = nil
            }
            matchedOfficially = true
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
            matchedOfficially = (official != nil)
        }

        // Embed ID3v2.3 tags & rename cleanly inside Documents/Tracks/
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
            if matchedOfficially && embedded {
                tagMessage = "Saved with official cover: \(finalArtist) – \(finalTitle)"
            } else if !matchedOfficially {
                tagMessage = "Saved with original title (no confident iTunes match — wrong cover avoided)"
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
            writeToAudioFile: false // already embedded above
        )

        self.isBusy = false
        self.failedNeedsDirectLink = false
        self.phase = .completed(message: tagMessage, fileURL: finalURL)
    }

    // MARK: - Albumaty Song-Name Search Resolver (Strict Match, Respects Anti-Bot Blocks)

    private static func searchAlbumatyForTrack(_ track: SongSearchResult) async throws -> ResolvedAudioLink {
        let queries = [
            "\(track.artist) \(track.title)",
            track.title
        ]

        var lastBlockMessage: String?

        for q in queries {
            guard var comps = URLComponents(string: "https://www.albumaty.com/") else { continue }
            comps.queryItems = [URLQueryItem(name: "s", value: q)]
            guard let searchURL = comps.url else { continue }

            var request = URLRequest(url: searchURL)
            request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("ar,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.timeoutInterval = 18

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { continue }

            if http.statusCode == 403 || http.statusCode == 503 {
                lastBlockMessage = "Albumaty blocked automated search (HTTP \(http.statusCode)). Switch to Direct Link and paste the .mp3 URL from Safari — your selected cover & title will be applied automatically."
                break
            }

            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                continue
            }

            let lowerHTML = html.lowercased()
            if lowerHTML.contains("cf-challenge") || lowerHTML.contains("verify you are human") || lowerHTML.contains("captcha-delivery") {
                lastBlockMessage = "Albumaty asked for human verification. Open it in Safari, copy the direct .mp3 link, and paste it in Direct Link mode — your selected cover & title will be applied automatically."
                break
            }

            // Extract candidate song links from search result HTML
            let linkPattern = "<a[^>]+href=[\"'](https?://[^\"']*albumaty[^\"']+)[\"'][^>]*>(.*?)</a>"
            let rawPairs = extractLinkPairs(in: html, pattern: linkPattern)

            let targetTitleTokens = iTunesMetadataService.normalizedTokens(track.title)
            let targetArtistTokens = iTunesMetadataService.normalizedTokens(track.artist)

            var scoredPages: [(url: URL, score: Double)] = []
            var seen = Set<String>()

            for (href, innerHTML) in rawPairs {
                let lowerHref = href.lowercased()
                if lowerHref.contains("/category/") || lowerHref.contains("/tag/") || lowerHref.contains("/page/") || lowerHref.contains("?s=") || lowerHref.hasSuffix("albumaty.com/") || lowerHref.hasSuffix("albumaty.com") {
                    continue
                }
                guard let pageURL = URL(string: href), !seen.contains(href) else { continue }
                seen.insert(href)

                let plainText = innerHTML
                    .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                    .replacingOccurrences(of: "&amp;", with: "&")
                let decodedSlug = (pageURL.lastPathComponent.removingPercentEncoding ?? pageURL.lastPathComponent)
                let combinedTokens = iTunesMetadataService.normalizedTokens("\(plainText) \(decodedSlug)")

                let titleHit = iTunesMetadataService.tokenOverlap(targetTitleTokens, combinedTokens)
                let artistHit = targetArtistTokens.isEmpty ? 0.0 : iTunesMetadataService.tokenOverlap(targetArtistTokens, combinedTokens)
                let s = titleHit * 0.72 + artistHit * 0.28

                if titleHit >= 0.45 && s >= 0.42 {
                    scoredPages.append((pageURL, s))
                }
            }

            let bestPages = scoredPages.sorted { $0.score > $1.score }.prefix(3)
            for candidate in bestPages {
                if let resolved = try? await resolveAudioLink(from: candidate.url) {
                    return ResolvedAudioLink(
                        mp3URL: resolved.mp3URL,
                        initialTitle: track.title,
                        initialArtist: track.artist
                    )
                }
            }
        }

        if let lastBlockMessage {
            throw NSError(domain: "SpinDeckDL", code: -403, userInfo: [NSLocalizedDescriptionKey: lastBlockMessage])
        }

        throw NSError(
            domain: "SpinDeckDL",
            code: -404,
            userInfo: [NSLocalizedDescriptionKey: "Couldn't find a matching direct MP3 for \"\(track.artist) – \(track.title)\" automatically. Tap \"Use Direct Link\" below to paste the MP3 URL — SpinDeck will still embed this exact title & cover art."]
        )
    }

    private static func extractLinkPairs(in html: String, pattern: String) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, options: [], range: range).compactMap { match in
            guard match.numberOfRanges >= 3,
                  let r1 = Range(match.range(at: 1), in: html),
                  let r2 = Range(match.range(at: 2), in: html) else {
                return nil
            }
            return (String(html[r1]), String(html[r2]))
        }
    }

    // MARK: - Link Resolution (Direct MP3 or Albumaty HTML Parser)

    private static func resolveAudioLink(from url: URL) async throws -> ResolvedAudioLink {
        let lowerExt = url.pathExtension.lowercased()
        let directExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac"]
        if directExtensions.contains(lowerExt) {
            let guess = url.deletingPathExtension().lastPathComponent
            let cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: guess)
            return ResolvedAudioLink(mp3URL: url, initialTitle: cleaned.title, initialArtist: cleaned.artist)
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
            return ResolvedAudioLink(mp3URL: url, initialTitle: cleaned.title, initialArtist: cleaned.artist)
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

        let rawTitle = extractFirstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"']")
            ?? extractFirstMatch(in: html, pattern: "<h1[^>]*>\\s*([^<]+)\\s*</h1>")
            ?? extractFirstMatch(in: html, pattern: "<title[^>]*>\\s*([^<]+)\\s*</title>")
            ?? url.lastPathComponent

        let cleaned = iTunesMetadataService.cleanTitleAndArtist(rawTitle: rawTitle)

        let unescapedHTML = html.replacingOccurrences(of: "\\/", with: "/")
        var candidates: [String] = []

        let patterns = [
            "https?://[^\"'\\s<>]+\\.mp3(?:\\?[^\"'\\s<>]*)?",
            "href=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']",
            "src=[\"']([^\"']+\\.mp3(?:\\?[^\"']*)?)[\"']",
            "<meta[^>]+property=[\"']og:audio[\"'][^>]+content=[\"']([^\"']+)[\"']"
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

        return ResolvedAudioLink(mp3URL: bestMP3, initialTitle: cleaned.title, initialArtist: cleaned.artist)
    }

    private static func score(url: URL) -> Int {
        let s = url.absoluteString.lowercased()
        var pts = 0
        if s.contains("albumaty") || s.contains("albomaty") { pts += 2 }
        if s.contains("download") || s.contains("/dl/") || s.contains("cdn") { pts += 3 }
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
