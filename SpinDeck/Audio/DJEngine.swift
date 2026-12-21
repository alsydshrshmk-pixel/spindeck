import AVFoundation
import Combine
import Foundation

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

    private let engine = AVAudioEngine()
    private let mainMixer = AVAudioMixerNode()
    private var displayTimer: Timer?
    private var lastTickDate = Date()
    private var lastNowPlayingSync = Date.distantPast
    private var lastActiveDeckID: DeckID = .a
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
