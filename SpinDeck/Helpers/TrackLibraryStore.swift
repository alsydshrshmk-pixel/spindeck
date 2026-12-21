import Combine
import Foundation
import UIKit

struct TrackMetadata: Codable, Equatable {
    var title: String
    var artist: String
    var album: String?
    var artworkFilename: String?
}

struct UserPlaylist: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var trackKeys: [String] = []
}

private struct LibraryPreferences: Codable {
    var favoriteKeys: [String] = []
    var playlists: [UserPlaylist] = []
}

struct LibraryTrackItem: Identifiable, Equatable {
    let id: String // filename key (stable across UI refreshes)
    let url: URL
    let title: String
    let artist: String
    let album: String?
    let artworkPath: String?
    let fileExtension: String
    let fileSizeText: String
    let modifiedDate: Date
}

struct MetadataSaveResult {
    let oldKey: String
    let newKey: String
    let newURL: URL
    let metadata: TrackMetadata
    let embeddedInFile: Bool
}

/// Manages songs stored in Documents/ (visible in Files -> On My iPhone -> SpinDeck),
/// writes REAL ID3v2.3 tags & renames `.mp3` files on disk, and persists Favorites & Playlists.
@MainActor
final class TrackLibraryStore: ObservableObject {
    @Published var savedTracks: [LibraryTrackItem] = []
    @Published var favoriteKeys: Set<String> = []
    @Published var playlists: [UserPlaylist] = []

    private var metadataMap: [String: TrackMetadata] = [:]

    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var tracksDirectory: URL {
        let dir = documentsDirectory.appendingPathComponent("Tracks", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static var artworkDirectory: URL {
        let dir = documentsDirectory.appendingPathComponent("Artwork", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static var metadataFileURL: URL {
        tracksDirectory.appendingPathComponent("metadata.json")
    }

    private static var prefsFileURL: URL {
        tracksDirectory.appendingPathComponent("library_prefs.json")
    }

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aiff", "aif", "aac", "flac", "caf",
        "alac", "mp4", "mov", "m4r", "3gp", "ogg", "opus", "webm", "wma"
    ]

    init() {
        _ = Self.tracksDirectory
        _ = Self.artworkDirectory
        loadMetadata()
        loadPrefs()
        cleanupOrphanedArtwork()
        refresh()
    }

    func metadataKey(for url: URL) -> String {
        url.lastPathComponent
    }

    func displayTitle(for url: URL) -> String {
        let key = metadataKey(for: url)
        if let custom = metadataMap[key]?.title.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return url.deletingPathExtension().lastPathComponent
    }

    func displayArtist(for url: URL) -> String {
        let key = metadataKey(for: url)
        if let custom = metadataMap[key]?.artist.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return "SpinDeck Audio"
    }

    func displayAlbum(for url: URL) -> String? {
        metadataMap[metadataKey(for: url)]?.album
    }

    func artworkURL(for url: URL) -> URL? {
        let key = metadataKey(for: url)
        guard let filename = metadataMap[key]?.artworkFilename else { return nil }
        let fileURL = Self.artworkDirectory.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    func artworkPath(for meta: TrackMetadata) -> String? {
        guard let filename = meta.artworkFilename else { return nil }
        let fileURL = Self.artworkDirectory.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL.path : nil
    }

    // MARK: - Favorites & Playlists

    func isFavorite(key: String) -> Bool {
        favoriteKeys.contains(key)
    }

    func toggleFavorite(key: String) {
        if favoriteKeys.contains(key) {
            favoriteKeys.remove(key)
        } else {
            favoriteKeys.insert(key)
        }
        persistPrefs()
    }

    func createPlaylist(name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        playlists.append(UserPlaylist(name: clean))
        persistPrefs()
    }

    func deletePlaylist(_ playlist: UserPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        persistPrefs()
    }

    func addTrack(_ trackKey: String, to playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[idx].trackKeys.contains(trackKey) {
            playlists[idx].trackKeys.append(trackKey)
            persistPrefs()
        }
    }

    func removeTrack(_ trackKey: String, from playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].trackKeys.removeAll { $0 == trackKey }
        persistPrefs()
    }

    func tracks(in playlist: UserPlaylist) -> [LibraryTrackItem] {
        let lookup = Dictionary(savedTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playlist.trackKeys.compactMap { lookup[$0] }
    }

    var favoriteTracks: [LibraryTrackItem] {
        savedTracks.filter { favoriteKeys.contains($0.id) }
    }

    // MARK: - Save Metadata + Real File Rename + Embedded ID3v2.3 Writing

    @discardableResult
    func saveMetadata(
        for url: URL,
        title: String,
        artist: String,
        album: String? = nil,
        newArtwork: UIImage?,
        removeExistingArtwork: Bool,
        writeToAudioFile: Bool = true
    ) -> MetadataSaveResult {
        let fm = FileManager.default
        let oldKey = metadataKey(for: url)
        var existing = metadataMap[oldKey] ?? TrackMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            artist: "SpinDeck Audio",
            album: nil,
            artworkFilename: nil
        )

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        existing.title = cleanTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : cleanTitle
        existing.artist = cleanArtist
        if let album {
            existing.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Update cover art cache JPEG
        var artworkJPEGForEmbed: Data?
        if removeExistingArtwork {
            if let old = existing.artworkFilename {
                try? fm.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
            }
            existing.artworkFilename = nil
        }

        if let newArtwork {
            if let old = existing.artworkFilename {
                try? fm.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
            }
            let resized = Self.downscaleImage(newArtwork, maxSide: 640)
            if let jpeg = resized.jpegData(compressionQuality: 0.86) {
                artworkJPEGForEmbed = jpeg
                let filename = "art_\(UUID().uuidString).jpg"
                let dest = Self.artworkDirectory.appendingPathComponent(filename)
                try? jpeg.write(to: dest, options: .atomic)
                existing.artworkFilename = filename
            }
        } else if !removeExistingArtwork, let currentArt = existing.artworkFilename {
            let artURL = Self.artworkDirectory.appendingPathComponent(currentArt)
            artworkJPEGForEmbed = try? Data(contentsOf: artURL)
        }

        // Rename real audio file inside Documents/ / Tracks/ so iOS Files app displays the new name!
        var finalURL = url
        var embeddedInFile = false
        if writeToAudioFile && fm.fileExists(atPath: url.path) {
            let docsPath = Self.documentsDirectory.standardizedFileURL.path
            if url.standardizedFileURL.path.hasPrefix(docsPath) {
                let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
                let desiredBase: String
                if !cleanArtist.isEmpty && cleanArtist != "SpinDeck Audio" && cleanArtist != "Unknown Artist" {
                    desiredBase = AlbumatyDownloader.sanitizeFilename("\(cleanArtist) - \(existing.title)")
                } else {
                    desiredBase = AlbumatyDownloader.sanitizeFilename(existing.title)
                }
                let dir = url.deletingLastPathComponent()
                var candidate = dir.appendingPathComponent("\(desiredBase).\(ext)")
                if candidate.standardizedFileURL.path != url.standardizedFileURL.path {
                    var idx = 2
                    while fm.fileExists(atPath: candidate.path) && candidate.standardizedFileURL.path != url.standardizedFileURL.path {
                        candidate = dir.appendingPathComponent("\(desiredBase) (\(idx)).\(ext)")
                        idx += 1
                    }
                    if (try? fm.moveItem(at: url, to: candidate)) != nil {
                        finalURL = candidate
                    }
                }
            }

            // Write real ID3v2.3 tags + cover art directly into .mp3 file on disk!
            if let ok = try? AudioTagWriter.embedID3v23(
                into: finalURL,
                title: existing.title,
                artist: existing.artist,
                album: existing.album,
                artworkJPEG: artworkJPEGForEmbed
            ) {
                embeddedInFile = ok
            }
        }

        let newKey = metadataKey(for: finalURL)
        if newKey != oldKey {
            metadataMap.removeValue(forKey: oldKey)
            // Keep favorites & playlists linked to the renamed file
            if favoriteKeys.contains(oldKey) {
                favoriteKeys.remove(oldKey)
                favoriteKeys.insert(newKey)
            }
            for i in 0..<playlists.count {
                playlists[i].trackKeys = playlists[i].trackKeys.map { $0 == oldKey ? newKey : $0 }
            }
            persistPrefs()
        }

        metadataMap[newKey] = existing
        persistMetadata()
        refresh()

        return MetadataSaveResult(
            oldKey: oldKey,
            newKey: newKey,
            newURL: finalURL,
            metadata: existing,
            embeddedInFile: embeddedInFile
        )
    }

    /// Reads any existing embedded metadata from an imported file if no override is stored yet.
    func importEmbeddedMetadataIfNeeded(for url: URL) async {
        let key = metadataKey(for: url)
        guard metadataMap[key] == nil else { return }
        let embedded = await AudioTagWriter.readMetadata(from: url)
        guard embedded.title != nil || embedded.artist != nil || embedded.artwork != nil else { return }
        _ = saveMetadata(
            for: url,
            title: embedded.title ?? url.deletingPathExtension().lastPathComponent,
            artist: embedded.artist ?? "SpinDeck Audio",
            album: embedded.album,
            newArtwork: embedded.artwork,
            removeExistingArtwork: false,
            writeToAudioFile: false
        )
    }

    func refresh() {
        var found: [URL] = []
        let fm = FileManager.default

        for dir in [Self.documentsDirectory, Self.tracksDirectory] {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls {
                let name = url.lastPathComponent
                if name == "metadata.json" || name == "library_prefs.json" || name.hasPrefix(".tag_") { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                if Self.supportedExtensions.contains(ext) || dir == Self.tracksDirectory {
                    found.append(url)
                }
            }
        }

        let items = found.compactMap { url -> LibraryTrackItem? in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sizeBytes = values?.fileSize ?? 0
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
            let modDate = values?.contentModificationDate ?? Date.distantPast
            let artURL = artworkURL(for: url)
            return LibraryTrackItem(
                id: metadataKey(for: url),
                url: url,
                title: displayTitle(for: url),
                artist: displayArtist(for: url),
                album: displayAlbum(for: url),
                artworkPath: artURL?.path,
                fileExtension: url.pathExtension.uppercased(),
                fileSizeText: sizeText,
                modifiedDate: modDate
            )
        }
        .sorted { $0.modifiedDate > $1.modifiedDate }

        savedTracks = items
    }

    func persistToLibrary(from sourceURL: URL) -> URL {
        let fm = FileManager.default
        let docsPath = Self.documentsDirectory.standardizedFileURL.path
        let sourcePath = sourceURL.standardizedFileURL.path

        if sourcePath.hasPrefix(docsPath) {
            refresh()
            return sourceURL
        }

        if sourceURL.scheme == "ipod-library" {
            return sourceURL
        }

        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let filename = sourceURL.lastPathComponent.isEmpty ? "Track_\(UUID().uuidString.prefix(6)).mp3" : sourceURL.lastPathComponent
        var destURL = Self.tracksDirectory.appendingPathComponent(filename)

        if fm.fileExists(atPath: destURL.path) {
            let srcSize = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? -1
            let dstSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? -2
            if srcSize == dstSize && srcSize > 0 {
                refresh()
                return destURL
            }
            let base = sourceURL.deletingPathExtension().lastPathComponent
            let ext = sourceURL.pathExtension
            let suffix = String(UUID().uuidString.prefix(4))
            let uniqueName = ext.isEmpty ? "\(base)_\(suffix)" : "\(base)_\(suffix).\(ext)"
            destURL = Self.tracksDirectory.appendingPathComponent(uniqueName)
        }

        do {
            try fm.copyItem(at: sourceURL, to: destURL)
            refresh()
            return destURL
        } catch {
            var coordErr: NSError?
            var copyErr: Error?
            NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordErr) { readableURL in
                do {
                    try fm.copyItem(at: readableURL, to: destURL)
                } catch {
                    copyErr = error
                }
            }
            if coordErr == nil && copyErr == nil {
                refresh()
                return destURL
            }
            return sourceURL
        }
    }

    func deleteTrack(_ item: LibraryTrackItem) {
        let key = item.id
        if let old = metadataMap[key]?.artworkFilename {
            try? FileManager.default.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
        }
        metadataMap.removeValue(forKey: key)
        favoriteKeys.remove(key)
        for i in 0..<playlists.count {
            playlists[i].trackKeys.removeAll { $0 == key }
        }
        persistMetadata()
        persistPrefs()
        try? FileManager.default.removeItem(at: item.url)
        refresh()
    }

    private func loadMetadata() {
        guard let data = try? Data(contentsOf: Self.metadataFileURL),
              let decoded = try? JSONDecoder().decode([String: TrackMetadata].self, from: data) else {
            return
        }
        metadataMap = decoded
    }

    private func persistMetadata() {
        guard let data = try? JSONEncoder().encode(metadataMap) else { return }
        try? data.write(to: Self.metadataFileURL, options: .atomic)
    }

    private func loadPrefs() {
        guard let data = try? Data(contentsOf: Self.prefsFileURL),
              let decoded = try? JSONDecoder().decode(LibraryPreferences.self, from: data) else {
            return
        }
        favoriteKeys = Set(decoded.favoriteKeys)
        playlists = decoded.playlists
    }

    private func persistPrefs() {
        let prefs = LibraryPreferences(favoriteKeys: Array(favoriteKeys), playlists: playlists)
        guard let data = try? JSONEncoder().encode(prefs) else { return }
        try? data.write(to: Self.prefsFileURL, options: .atomic)
    }

    /// Removes any unreferenced `art_*.jpg` cover cache files from `Documents/Artwork/`.
    func cleanupOrphanedArtwork() {
        let fm = FileManager.default
        let referenced = Set(metadataMap.values.compactMap { $0.artworkFilename })
        guard let urls = try? fm.contentsOfDirectory(at: Self.artworkDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return
        }
        for url in urls where !referenced.contains(url.lastPathComponent) {
            try? fm.removeItem(at: url)
        }
    }

    private static func downscaleImage(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        guard max(size.width, size.height) > maxSide else { return image }
        let scale = maxSide / max(size.width, size.height)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
