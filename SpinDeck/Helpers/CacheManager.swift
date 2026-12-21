import Foundation

/// Centralized disk cache hygiene for SpinDeck.
/// Prevents `Caches/SpinDeckStems`, `Caches/SpinDeckImports`, `temporaryDirectory/dl_*.audio`,
/// and orphaned `.tag_*.mp3` / `art_*.jpg` files from ever bloating app storage to gigabytes.
enum CacheManager {
    /// Strict cap for on-device AI separated stems cache (350 MB ≈ 2–3 recent songs).
    static let maxStemCacheBytes: Int64 = 350 * 1024 * 1024

    static var importsDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SpinDeckImports", isDirectory: true)
    }

    static var stemsDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SpinDeckStems", isDirectory: true)
    }

    /// Runs on app launch: wipes ALL stale decoded deck buffers (nothing is loaded yet),
    /// removes interrupted temp downloads & ID3 temp files, and enforces the AI stems LRU cap.
    static func performLaunchCleanup() {
        let fm = FileManager.default

        // 1. Wipe all old decoded PCM buffers from previous sessions
        clearDirectoryContents(importsDirectory)

        // 2. Clean interrupted downloader temp files (`dl_*.audio`) in tmp/
        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil, options: []) {
            for url in items where url.lastPathComponent.hasPrefix("dl_") {
                try? fm.removeItem(at: url)
            }
        }

        // 3. Clean interrupted atomic ID3 temp files (`.tag_*.mp3`) inside Documents/Tracks/
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for dir in [docs, docs.appendingPathComponent("Tracks", isDirectory: true)] {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) {
                for url in items where url.lastPathComponent.hasPrefix(".tag_") {
                    try? fm.removeItem(at: url)
                }
            }
        }

        // 4. Enforce LRU cap on AI stems cache
        enforceStemCacheLimit(maxBytes: maxStemCacheBytes, protectedPaths: [])
    }

    /// Evicts oldest AI stem files until total `SpinDeckStems` size is under `maxBytes`.
    /// Files belonging to currently active decks (`protectedPaths`) are spared.
    static func enforceStemCacheLimit(maxBytes: Int64 = maxStemCacheBytes, protectedPaths: Set<String> = []) {
        let fm = FileManager.default
        let dir = stemsDirectory
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .contentAccessDateKey],
            options: [.skipsHiddenFiles]
        ), !urls.isEmpty else {
            return
        }

        struct Entry {
            let url: URL
            let size: Int64
            let date: Date
            let isProtected: Bool
        }

        var entries: [Entry] = []
        var totalSize: Int64 = 0

        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .contentAccessDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modDate = vals?.contentAccessDate ?? vals?.contentModificationDate ?? Date.distantPast
            let stdPath = url.standardizedFileURL.path
            entries.append(Entry(url: url, size: size, date: modDate, isProtected: protectedPaths.contains(stdPath)))
            totalSize += size
        }

        guard totalSize > maxBytes else { return }

        // Delete oldest unprotected stem files first
        let sorted = entries.sorted { $0.date < $1.date }
        for entry in sorted where !entry.isProtected && totalSize > maxBytes {
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalSize -= entry.size
            }
        }
    }

    /// Computes total temporary/cache bytes used by SpinDeck (excludes user's downloaded songs).
    static func totalCacheBytes() -> Int64 {
        let urlCacheBytes = Int64(URLCache.shared.currentDiskUsage)
        return directorySize(importsDirectory) + directorySize(stemsDirectory) + urlCacheBytes
    }

    static func formattedCacheSize() -> String {
        let bytes = totalCacheBytes()
        if bytes < 1024 * 1024 {
            return bytes < 1024 ? "0 KB" : String(format: "%.0f KB", Double(bytes) / 1024.0)
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Safely clears ALL caches (AI stems, unused import buffers, temp files, HTTP image cache).
    /// Pass `protectedPaths` for any files currently mapped by playing decks so audio never glitches.
    static func clearAllCaches(protectedPaths: Set<String> = []) {
        let fm = FileManager.default
        for dir in [stemsDirectory, importsDirectory] {
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { continue }
            for url in urls {
                if !protectedPaths.contains(url.standardizedFileURL.path) {
                    try? fm.removeItem(at: url)
                }
            }
        }
        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil, options: []) {
            for url in items where url.lastPathComponent.hasPrefix("dl_") {
                try? fm.removeItem(at: url)
            }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    private static func clearDirectoryContents(_ dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { return }
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }

    private static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: []) else {
            return 0
        }
        var total: Int64 = 0
        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(vals?.fileSize ?? 0)
        }
        return total
    }
}
