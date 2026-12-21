import Combine
import Foundation
import UIKit

struct TrackMetadata: Codable, Equatable {
    var title: String
    var artist: String
    var artworkFilename: String?
}

struct LibraryTrackItem: Identifiable, Equatable {
    let id: URL
    let url: URL
    let title: String
    let artist: String
    let artworkPath: String?
    let fileExtension: String
    let fileSizeText: String
    let modifiedDate: Date
}

/// Manages songs stored in Documents/ (visible in Files -> On My iPhone -> SpinDeck),
/// persists every imported file, and stores user-edited title / artist / cover art.
@MainActor
final class TrackLibraryStore: ObservableObject {
    @Published var savedTracks: [LibraryTrackItem] = []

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

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aiff", "aif", "aac", "flac", "caf",
        "alac", "mp4", "mov", "m4r", "3gp", "ogg", "opus", "webm", "wma"
    ]

    init() {
        _ = Self.tracksDirectory
        _ = Self.artworkDirectory
        loadMetadata()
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

    func artworkURL(for url: URL) -> URL? {
        let key = metadataKey(for: url)
        guard let filename = metadataMap[key]?.artworkFilename else { return nil }
        let fileURL = Self.artworkDirectory.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    func artworkImage(for url: URL) -> UIImage? {
        guard let artURL = artworkURL(for: url) else { return nil }
        return UIImage(contentsOfFile: artURL.path)
    }

    func saveMetadata(
        for url: URL,
        title: String,
        artist: String,
        newArtwork: UIImage?,
        removeExistingArtwork: Bool
    ) -> TrackMetadata {
        let key = metadataKey(for: url)
        var existing = metadataMap[key] ?? TrackMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            artist: "SpinDeck Audio",
            artworkFilename: nil
        )

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        existing.title = cleanTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : cleanTitle
        existing.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        if removeExistingArtwork {
            if let old = existing.artworkFilename {
                try? FileManager.default.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
            }
            existing.artworkFilename = nil
        }

        if let newArtwork {
            if let old = existing.artworkFilename {
                try? FileManager.default.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
            }
            let resized = Self.downscaleImage(newArtwork, maxSide: 640)
            if let jpeg = resized.jpegData(compressionQuality: 0.85) {
                let filename = "art_\(UUID().uuidString).jpg"
                let dest = Self.artworkDirectory.appendingPathComponent(filename)
                do {
                    try jpeg.write(to: dest, options: .atomic)
                    existing.artworkFilename = filename
                } catch {
                    // Keep prior artwork if disk write fails
                }
            }
        }

        metadataMap[key] = existing
        persistMetadata()
        refresh()
        return existing
    }

    func artworkPath(for meta: TrackMetadata) -> String? {
        guard let filename = meta.artworkFilename else { return nil }
        let fileURL = Self.artworkDirectory.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL.path : nil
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
                if url.lastPathComponent == "metadata.json" { continue }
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
                id: url,
                url: url,
                title: displayTitle(for: url),
                artist: displayArtist(for: url),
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
        let key = metadataKey(for: item.url)
        if let old = metadataMap[key]?.artworkFilename {
            try? FileManager.default.removeItem(at: Self.artworkDirectory.appendingPathComponent(old))
        }
        metadataMap.removeValue(forKey: key)
        persistMetadata()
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
