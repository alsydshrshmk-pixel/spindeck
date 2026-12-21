import AVFoundation
import Foundation
import UIKit

struct EmbeddedTrackInfo {
    var title: String?
    var artist: String?
    var album: String?
    var artwork: UIImage?
}

/// Native ID3v2.3 binary tag writer & reader.
/// Embeds Title (TIT2), Artist (TPE1), Album (TALB), and high-res JPEG Cover Art (APIC)
/// directly inside `.mp3` files so changes appear in the iOS Files app, QuickLook, AirDrop, and Share Sheet.
enum AudioTagWriter {
    /// Reads existing embedded metadata (works for MP3, M4A, WAV, FLAC via AVURLAsset).
    static func readMetadata(from url: URL) async -> EmbeddedTrackInfo {
        var result = EmbeddedTrackInfo()
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else {
            return result
        }
        for item in items {
            guard let commonKey = item.commonKey else { continue }
            switch commonKey {
            case .commonKeyTitle:
                result.title = try? await item.load(.stringValue)
            case .commonKeyArtist:
                result.artist = try? await item.load(.stringValue)
            case .commonKeyAlbumName:
                result.album = try? await item.load(.stringValue)
            case .commonKeyArtwork:
                if let data = try? await item.load(.dataValue), let img = UIImage(data: data) {
                    result.artwork = img
                }
            default:
                break
            }
        }
        return result
    }

    /// Writes ID3v2.3 tags directly into an `.mp3` file on disk atomically.
    /// Returns `true` if the real file was updated, or `false` if unsupported format (e.g. non-MP3).
    @discardableResult
    static func embedID3v23(
        into fileURL: URL,
        title: String,
        artist: String,
        album: String?,
        artworkJPEG: Data?
    ) throws -> Bool {
        let ext = fileURL.pathExtension.lowercased()
        guard ext == "mp3" else {
            return false
        }

        let originalData = try Data(contentsOf: fileURL)
        let audioStartOffset = id3v2TagLength(in: originalData)
        guard audioStartOffset < originalData.count else {
            throw NSError(
                domain: "SpinDeckTag",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "MP3 file appears empty or corrupted."]
            )
        }

        // Strip trailing nothing; keep exact audio payload intact
        let audioPayload = originalData.subdata(in: audioStartOffset..<originalData.count)

        // Build UTF-16LE-with-BOM text frames (supports Arabic, English, emojis universally on iOS/macOS/Windows)
        var framesData = Data()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            framesData.append(makeTextFrame(id: "TIT2", text: cleanTitle))
        }
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanArtist.isEmpty {
            framesData.append(makeTextFrame(id: "TPE1", text: cleanArtist))
        }
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            framesData.append(makeTextFrame(id: "TALB", text: album))
        }
        if let artworkJPEG, !artworkJPEG.isEmpty {
            framesData.append(makeAPICFrame(jpegData: artworkJPEG))
        }

        // Build 10-byte ID3v2.3 header (synchsafe 28-bit total frames size)
        var header = Data()
        header.append(contentsOf: [0x49, 0x44, 0x33]) // "ID3"
        header.append(contentsOf: [0x03, 0x00])       // Version 2.3.0
        header.append(0x00)                           // Flags: none
        header.append(contentsOf: synchsafeBytes(framesData.count))

        // Write atomically via sibling temp file so the song can never be corrupted
        let tempURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".tag_\(UUID().uuidString).mp3")
        var output = Data(capacity: header.count + framesData.count + audioPayload.count)
        output.append(header)
        output.append(framesData)
        output.append(audioPayload)

        try output.write(to: tempURL, options: .atomic)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: fileURL)
        }
        return true
    }

    /// Computes the byte length of any existing ID3v2.2 / v2.3 / v2.4 header (0 if none).
    static func id3v2TagLength(in data: Data) -> Int {
        guard data.count >= 10 else { return 0 }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        guard b0 == 0x49 && b1 == 0x44 && b2 == 0x33 else { return 0 } // "ID3"

        let flags = data[data.startIndex + 5]
        let hasFooter = (flags & 0x10) != 0

        let s0 = Int(data[data.startIndex + 6] & 0x7F)
        let s1 = Int(data[data.startIndex + 7] & 0x7F)
        let s2 = Int(data[data.startIndex + 8] & 0x7F)
        let s3 = Int(data[data.startIndex + 9] & 0x7F)
        let bodySize = (s0 << 21) | (s1 << 14) | (s2 << 7) | s3
        let total = 10 + bodySize + (hasFooter ? 10 : 0)
        return total <= data.count ? total : 0
    }

    private static func makeTextFrame(id: String, text: String) -> Data {
        var payload = Data()
        payload.append(0x01) // UTF-16 with BOM
        payload.append(contentsOf: [0xFF, 0xFE]) // UTF-16LE BOM
        if let encoded = text.data(using: .utf16LittleEndian) {
            payload.append(encoded)
        }
        return wrapFrame(id: id, payload: payload)
    }

    private static func makeAPICFrame(jpegData: Data) -> Data {
        var payload = Data()
        payload.append(0x00) // ISO-8859-1 encoding for MIME & description
        payload.append(contentsOf: "image/jpeg".utf8)
        payload.append(0x00) // null terminator for MIME
        payload.append(0x03) // picture type: Front Cover
        payload.append(0x00) // empty description + null terminator
        payload.append(jpegData)
        return wrapFrame(id: "APIC", payload: payload)
    }

    private static func wrapFrame(id: String, payload: Data) -> Data {
        var frame = Data()
        frame.append(contentsOf: id.utf8.prefix(4))
        // ID3v2.3 frame size is standard 32-bit big-endian (NOT synchsafe)
        let size = UInt32(payload.count)
        frame.append(UInt8((size >> 24) & 0xFF))
        frame.append(UInt8((size >> 16) & 0xFF))
        frame.append(UInt8((size >> 8) & 0xFF))
        frame.append(UInt8(size & 0xFF))
        frame.append(contentsOf: [0x00, 0x00]) // frame flags
        frame.append(payload)
        return frame
    }

    private static func synchsafeBytes(_ value: Int) -> [UInt8] {
        let v = UInt32(max(0, value))
        return [
            UInt8((v >> 21) & 0x7F),
            UInt8((v >> 14) & 0x7F),
            UInt8((v >> 7) & 0x7F),
            UInt8(v & 0x7F)
        ]
    }
}
