import Combine
import Foundation

struct LibraryTrackItem: Identifiable, Equatable {
    let id: URL
    let url: URL
    let title: String
    let fileExtension: String
    let fileSizeText: String
    let modifiedDate: Date
}

/// Manages songs stored in Documents/ (visible in Files -> On My iPhone -> SpinDeck)
/// and persists every imported file so users never have to re-pick it.
@MainActor
final class TrackLibraryStore: ObservableObject {
    @Published var savedTracks: [LibraryTrackItem] = []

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

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aiff", "aif", "aac", "flac", "caf",
        "alac", "mp4", "mov", "m4r", "3gp", "ogg", "opus", "webm", "wma"
    ]

    init() {
        _ = Self.tracksDirectory
        refresh()
    }

    func refresh() {
        var found: [URL] = []
        let fm = FileManager.default

        // Scan both Documents/ root (where users drop files via Files app) and Documents/Tracks/
        for dir in [Self.documentsDirectory, Self.tracksDirectory] {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls {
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
            return LibraryTrackItem(
                id: url,
                url: url,
                title: url.deletingPathExtension().lastPathComponent,
                fileExtension: url.pathExtension.uppercased(),
                fileSizeText: sizeText,
                modifiedDate: modDate
            )
        }
        .sorted { $0.modifiedDate > $1.modifiedDate }

        savedTracks = items
    }

    /// Saves a copy of an imported file into Documents/Tracks/ (unless it is already inside Documents/).
    func persistToLibrary(from sourceURL: URL) -> URL {
        let fm = FileManager.default
        let docsPath = Self.documentsDirectory.standardizedFileURL.path
        let sourcePath = sourceURL.standardizedFileURL.path

        if sourcePath.hasPrefix(docsPath) {
            refresh()
            return sourceURL
        }

        // Skip ipod-library:// URLs (they are decoded directly via AVAssetReader)
        if sourceURL.scheme == "ipod-library" {
            return sourceURL
        }

        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let filename = sourceURL.lastPathComponent.isEmpty ? "Track_\(UUID().uuidString.prefix(6)).mp3" : sourceURL.lastPathComponent
        var destURL = Self.tracksDirectory.appendingPathComponent(filename)

        // If a file with the same name and different size exists, make a unique name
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
            // Try coordinated copy for cloud/external providers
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
        try? FileManager.default.removeItem(at: item.url)
        refresh()
    }
}
