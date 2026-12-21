import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Integrates SpinDeck with iOS Lock Screen, Control Center, Dynamic Island, and AirPods/CarPlay
/// via `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
@MainActor
final class NowPlayingManager {
    private let commandCenter = MPRemoteCommandCenter.shared()
    private let infoCenter = MPNowPlayingInfoCenter.default()
    private var isConfigured = false
    private var cachedLogoArtwork: MPMediaItemArtwork?
    private var cachedCustomPath: String?
    private var cachedCustomArtwork: MPMediaItemArtwork?

    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onSkipForward: ((TimeInterval) -> Void)?
    var onSkipBackward: ((TimeInterval) -> Void)?

    func configure() {
        guard !isConfigured else { return }
        isConfigured = true

        UIApplication.shared.beginReceivingRemoteControlEvents()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPlay?()
            }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPause?()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onTogglePlayPause?()
            }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onNextTrack?()
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPreviousTrack?()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor [weak self] in
                self?.onSeek?(targetTime)
            }
            return .success
        }

        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [10]
        commandCenter.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor [weak self] in
                self?.onSkipForward?(interval)
            }
            return .success
        }

        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [10]
        commandCenter.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor [weak self] in
                self?.onSkipBackward?(interval)
            }
            return .success
        }
    }

    func update(
        title: String,
        artist: String,
        artworkPath: String?,
        duration: TimeInterval,
        elapsedTime: TimeInterval,
        playbackRate: Float,
        isPlaying: Bool
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist.isEmpty ? "SpinDeck DJ" : artist,
            MPMediaItemPropertyAlbumTitle: "SpinDeck DJ",
            MPMediaItemPropertyPlaybackDuration: max(0, duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedTime),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if let artwork = resolveArtwork(path: artworkPath) {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }

    private func resolveArtwork(path: String?) -> MPMediaItemArtwork? {
        if let path, !path.isEmpty {
            if cachedCustomPath == path, let cachedCustomArtwork {
                return cachedCustomArtwork
            }
            if let image = UIImage(contentsOfFile: path) {
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                cachedCustomPath = path
                cachedCustomArtwork = artwork
                return artwork
            }
        }
        return logoArtwork()
    }

    private func logoArtwork() -> MPMediaItemArtwork? {
        if let cachedLogoArtwork {
            return cachedLogoArtwork
        }
        guard let image = UIImage(named: "SpinDeckLogo") else {
            return nil
        }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        cachedLogoArtwork = artwork
        return artwork
    }
}
