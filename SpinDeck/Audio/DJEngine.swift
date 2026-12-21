import AVFoundation
import Combine
import Foundation

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var iconName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

@MainActor
final class DJEngine: ObservableObject {
    let deckA = DeckController(id: .a)
    let deckB = DeckController(id: .b)
    let nowPlaying = NowPlayingManager()

    /// Crossfader: -1.0 (Full Deck A) ... 0.0 (Center) ... +1.0 (Full Deck B)
    @Published var crossfader: Float = 0.0 {
        didSet {
            updateMixVolumes()
            pushNowPlayingUpdate()
        }
    }

    @Published var masterVolume: Float = 0.85 {
        didSet { mainMixer.outputVolume = masterVolume }
    }

    @Published var audioErrorMessage: String?

    // Daily Music Player Queue State
    @Published var playbackQueue: [LibraryTrackItem] = []
    @Published var currentQueueIndex: Int = -1
    @Published var isShuffleEnabled: Bool = false
    @Published var repeatMode: RepeatMode = .off

    private let engine = AVAudioEngine()
    private let mainMixer = AVAudioMixerNode()
    private var displayTimer: Timer?
    private var lastTickDate = Date()
    private var lastNowPlayingSync = Date.distantPast
    private var lastActiveDeckID: DeckID = .a
    private var queueLoadGeneration: Int = 0
    private var observers: [NSObjectProtocol] = []

    init() {
        cleanupOldCacheFiles()
        setupAudioSession()
        setupEngineGraph()
        wireDeckCallbacks()
        setupNowPlaying()
        setupObservers()

        // Load two distinct built-in grooves so user can mix immediately
        deckA.loadDemoTrack(.houseGroove)
        deckB.loadDemoTrack(.technoPulse)

        pushNowPlayingUpdate()
        startTimer()
    }

    private func setupAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // Keep options empty (no .mixWithOthers) so iOS registers SpinDeck on Lock Screen & Control Center!
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            audioErrorMessage = nil
        } catch {
            audioErrorMessage = "Audio session error: \(error.localizedDescription)"
        }
        #endif
    }

    private func setupEngineGraph() {
        engine.attach(mainMixer)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        engine.connect(mainMixer, to: engine.outputNode, format: format)

        // Rock-solid linear graph: DeckA/B AVAudioSourceNode -> mainMixer -> outputNode
        deckA.attach(to: engine, mainMixer: mainMixer)
        deckB.attach(to: engine, mainMixer: mainMixer)

        mainMixer.outputVolume = masterVolume
        updateMixVolumes()

        ensureEngineRunning()
    }

    func ensureEngineRunning() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        #endif

        if !engine.isRunning {
            do {
                engine.prepare()
                try engine.start()
                audioErrorMessage = nil
            } catch {
                audioErrorMessage = "Audio engine error: \(error.localizedDescription)"
            }
        }
    }

    private func wireDeckCallbacks() {
        deckA.onVolumeNeedsUpdate = { [weak self] in self?.updateMixVolumes() }
        deckB.onVolumeNeedsUpdate = { [weak self] in self?.updateMixVolumes() }
        deckA.onBeforePlay = { [weak self] in self?.ensureEngineRunning() }
        deckB.onBeforePlay = { [weak self] in self?.ensureEngineRunning() }
        deckA.onStateChanged = { [weak self] in
            if self?.deckA.isPlaying == true { self?.lastActiveDeckID = .a }
            self?.pushNowPlayingUpdate()
        }
        deckB.onStateChanged = { [weak self] in
            if self?.deckB.isPlaying == true { self?.lastActiveDeckID = .b }
            self?.pushNowPlayingUpdate()
        }
        deckA.onTrackEnded = { [weak self] in
            guard let self else { return }
            self.handleDeckATrackEnded()
        }
    }

    private func setupNowPlaying() {
        nowPlaying.configure()
        nowPlaying.onPlay = { [weak self] in
            guard let self else { return }
            self.activeDeck().play()
        }
        nowPlaying.onPause = { [weak self] in
            guard let self else { return }
            if self.deckA.isPlaying { self.deckA.pause() }
            if self.deckB.isPlaying { self.deckB.pause() }
        }
        nowPlaying.onTogglePlayPause = { [weak self] in
            guard let self else { return }
            if self.deckA.isPlaying || self.deckB.isPlaying {
                if self.deckA.isPlaying { self.deckA.pause() }
                if self.deckB.isPlaying { self.deckB.pause() }
            } else {
                self.activeDeck().play()
            }
        }
        nowPlaying.onNextTrack = { [weak self] in
            self?.playNextTrack(autoAdvance: false)
        }
        nowPlaying.onPreviousTrack = { [weak self] in
            self?.playPreviousTrack()
        }
        nowPlaying.onSeek = { [weak self] targetTime in
            self?.activeDeck().seek(to: targetTime)
        }
        nowPlaying.onSkipForward = { [weak self] interval in
            guard let self else { return }
            let deck = self.activeDeck()
            deck.seek(to: deck.currentTime + interval)
        }
        nowPlaying.onSkipBackward = { [weak self] interval in
            guard let self else { return }
            let deck = self.activeDeck()
            deck.seek(to: deck.currentTime - interval)
        }
    }

    // MARK: - Queue & Daily Player Transport

    var currentQueueItem: LibraryTrackItem? {
        guard currentQueueIndex >= 0 && currentQueueIndex < playbackQueue.count else { return nil }
        let item = playbackQueue[currentQueueIndex]
        if deckA.track?.sourceFileKey == item.id {
            return item
        }
        return nil
    }

    func playFromLibrary(_ item: LibraryTrackItem, in list: [LibraryTrackItem]) {
        let queue = list.isEmpty ? [item] : list
        playbackQueue = queue
        if let idx = queue.firstIndex(where: { $0.id == item.id }) {
            currentQueueIndex = idx
        } else {
            playbackQueue.insert(item, at: 0)
            currentQueueIndex = 0
        }
        loadQueueItem(item, autoplay: true, focusDeckA: true)
    }

    func playQueueItem(at index: Int) {
        guard index >= 0 && index < playbackQueue.count else { return }
        currentQueueIndex = index
        loadQueueItem(playbackQueue[index], autoplay: true, focusDeckA: true)
    }

    func removeQueueItem(at index: Int) {
        guard index >= 0 && index < playbackQueue.count else { return }
        playbackQueue.remove(at: index)
        if playbackQueue.isEmpty {
            currentQueueIndex = -1
        } else if index < currentQueueIndex {
            currentQueueIndex -= 1
        } else if index == currentQueueIndex {
            currentQueueIndex = min(currentQueueIndex, playbackQueue.count - 1)
        }
    }

    func toggleShuffle() {
        isShuffleEnabled.toggle()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func playNextTrack(autoAdvance: Bool) {
        guard !playbackQueue.isEmpty else {
            // In standalone DJ mode with no queue, restart current track if repeat-one is active
            if repeatMode == .one && autoAdvance {
                deckA.seek(to: 0)
                deckA.play()
            }
            return
        }

        if autoAdvance && repeatMode == .one {
            deckA.seek(to: 0)
            deckA.play()
            return
        }

        let nextIndex: Int
        if isShuffleEnabled && playbackQueue.count > 1 {
            var candidate = currentQueueIndex
            var tries = 0
            while candidate == currentQueueIndex && tries < 8 {
                candidate = Int.random(in: 0..<playbackQueue.count)
                tries += 1
            }
            nextIndex = candidate
        } else if currentQueueIndex + 1 < playbackQueue.count {
            nextIndex = currentQueueIndex + 1
        } else if repeatMode == .all || !autoAdvance {
            nextIndex = 0
        } else {
            // Reached end of queue with repeat off
            pushNowPlayingUpdate()
            return
        }

        currentQueueIndex = nextIndex
        loadQueueItem(playbackQueue[nextIndex], autoplay: true, focusDeckA: true)
    }

    func playPreviousTrack() {
        let deck = activeDeck()
        if deck.currentTime > 3.0 || playbackQueue.isEmpty {
            deck.seek(to: 0)
            return
        }

        let prevIndex: Int
        if isShuffleEnabled && playbackQueue.count > 1 {
            var candidate = currentQueueIndex
            var tries = 0
            while candidate == currentQueueIndex && tries < 8 {
                candidate = Int.random(in: 0..<playbackQueue.count)
                tries += 1
            }
            prevIndex = candidate
        } else if currentQueueIndex > 0 {
            prevIndex = currentQueueIndex - 1
        } else if repeatMode == .all {
            prevIndex = playbackQueue.count - 1
        } else {
            deck.seek(to: 0)
            return
        }

        currentQueueIndex = prevIndex
        loadQueueItem(playbackQueue[prevIndex], autoplay: true, focusDeckA: true)
    }

    private func handleDeckATrackEnded() {
        // Only auto-advance when deck A is playing a track from the active Player queue (never hijack dual-deck DJ mix)
        guard !deckB.isPlaying,
              !playbackQueue.isEmpty,
              currentQueueIndex >= 0,
              currentQueueIndex < playbackQueue.count,
              deckA.track?.sourceFileKey == playbackQueue[currentQueueIndex].id else {
            pushNowPlayingUpdate()
            return
        }
        playNextTrack(autoAdvance: true)
    }

    private func loadQueueItem(_ item: LibraryTrackItem, autoplay: Bool, focusDeckA: Bool) {
        queueLoadGeneration += 1
        let gen = queueLoadGeneration

        if focusDeckA {
            if deckB.isPlaying { deckB.pause() }
            if crossfader > -0.95 { crossfader = -1.0 }
            if deckA.channelVolume < 0.1 { deckA.channelVolume = 0.85 }
            lastActiveDeckID = .a
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.deckA.loadFile(
                    url: item.url,
                    displayTitle: item.title,
                    displayArtist: item.artist,
                    artworkPath: item.artworkPath,
                    sourceFileKey: item.id
                )
                guard self.queueLoadGeneration == gen else { return }
                if autoplay {
                    self.deckA.play()
                }
                self.pushNowPlayingUpdate()
            } catch {
                guard self.queueLoadGeneration == gen else { return }
                self.audioErrorMessage = error.localizedDescription
            }
        }
    }

    /// Keeps Deck A, Deck B, the active Player queue, and Lock Screen metadata synchronized after edits/renames.
    func syncQueueMetadata(_ result: MetadataSaveResult) {
        let artPath: String? = result.metadata.artworkFilename.map {
            TrackLibraryStore.artworkDirectory.appendingPathComponent($0).path
        }

        deckA.updateTrackMetadata(
            oldKey: result.oldKey,
            newKey: result.newKey,
            title: result.metadata.title,
            artist: result.metadata.artist,
            artworkPath: artPath
        )
        deckB.updateTrackMetadata(
            oldKey: result.oldKey,
            newKey: result.newKey,
            title: result.metadata.title,
            artist: result.metadata.artist,
            artworkPath: artPath
        )

        for i in 0..<playbackQueue.count {
            if playbackQueue[i].id == result.oldKey {
                let old = playbackQueue[i]
                playbackQueue[i] = LibraryTrackItem(
                    id: result.newKey,
                    url: result.newURL,
                    title: result.metadata.title,
                    artist: result.metadata.artist.isEmpty ? "SpinDeck Audio" : result.metadata.artist,
                    album: result.metadata.album ?? old.album,
                    artworkPath: artPath,
                    fileExtension: result.newURL.pathExtension.uppercased(),
                    fileSizeText: old.fileSizeText,
                    modifiedDate: Date()
                )
            }
        }
        pushNowPlayingUpdate()
    }

    private func activeDeck() -> DeckController {
        if deckA.isPlaying && !deckB.isPlaying {
            lastActiveDeckID = .a
            return deckA
        }
        if deckB.isPlaying && !deckA.isPlaying {
            lastActiveDeckID = .b
            return deckB
        }
        if deckA.isPlaying && deckB.isPlaying {
            return crossfader <= 0 ? deckA : deckB
        }
        return lastActiveDeckID == .a ? deckA : deckB
    }

    func pushNowPlayingUpdate() {
        let deck = activeDeck()
        let title = deck.track?.title ?? "SpinDeck DJ"
        let artist = deck.track?.artist ?? "SpinDeck DJ"
        nowPlaying.update(
            title: title,
            artist: artist,
            artworkPath: deck.track?.artworkPath,
            duration: deck.duration,
            elapsedTime: deck.currentTime,
            playbackRate: deck.playbackRate,
            isPlaying: deck.isPlaying
        )
        lastNowPlayingSync = Date()
    }

    private func setupObservers() {
        let nc = NotificationCenter.default

        let configObserver = nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ensureEngineRunning()
            }
        }
        observers.append(configObserver)

        #if os(iOS)
        let interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .ended {
                    self.ensureEngineRunning()
                    self.pushNowPlayingUpdate()
                }
            }
        }
        observers.append(interruptionObserver)

        let routeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ensureEngineRunning()
            }
        }
        observers.append(routeObserver)
        #endif
    }

    func crossfadeGain(for deck: DeckID) -> Float {
        let x = (crossfader + 1.0) * 0.5
        return deck == .a ? cos(x * .pi * 0.5) : sin(x * .pi * 0.5)
    }

    private func updateMixVolumes() {
        deckA.setChannelGain(deckA.channelVolume * crossfadeGain(for: .a))
        deckB.setChannelGain(deckB.channelVolume * crossfadeGain(for: .b))
    }

    func syncDeck(_ source: DeckID, to target: DeckID) {
        let src = source == .a ? deckA : deckB
        let dst = target == .a ? deckA : deckB
        let targetBPM = dst.effectiveBPM
        let baseBPM = src.track?.bpm ?? 120.0
        guard baseBPM > 0 else { return }
        let newRate = Float(targetBPM / baseBPM)
        src.playbackRate = min(1.25, max(0.75, newRate))
    }

    private func startTimer() {
        lastTickDate = Date()
        displayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                let dt = now.timeIntervalSince(self.lastTickDate)
                self.lastTickDate = now
                self.deckA.tick(deltaTime: dt)
                self.deckB.tick(deltaTime: dt)

                if (self.deckA.isPlaying || self.deckB.isPlaying) && now.timeIntervalSince(self.lastNowPlayingSync) > 0.8 {
                    self.pushNowPlayingUpdate()
                }
            }
        }
    }

    private func cleanupOldCacheFiles() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SpinDeckImports", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for item in items {
            if let values = try? item.resourceValues(forKeys: [.creationDateKey]),
               let date = values.creationDate,
               date < cutoff {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }
}
