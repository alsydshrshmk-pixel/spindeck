import SwiftUI
import UIKit

enum AppTab: String, CaseIterable {
    case player = "Player"
    case dj = "DJ"
    case library = "Library"

    var iconName: String {
        switch self {
        case .player: return "play.circle.fill"
        case .dj: return "slider.horizontal.3"
        case .library: return "music.note.list"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var engine: DJEngine
    @Environment(\.horizontalSizeClass) private var sizeClass

    @StateObject private var libraryStore = TrackLibraryStore()
    @StateObject private var downloader = AlbumatyDownloader()

    @State private var selectedTab: AppTab = .player
    @State private var libraryTargetDeck: DeckID?
    @State private var showDownloader = false
    @State private var playerEditItem: LibraryTrackItem?
    @State private var importError: String?
    @State private var toastMessage: String?

    private var isSynced: Bool {
        abs(engine.deckA.effectiveBPM - engine.deckB.effectiveBPM) < 0.35
    }

    var body: some View {
        VStack(spacing: 0) {
            // Active Tab Content (audio runs persistently in DJEngine across all tabs!)
            Group {
                switch selectedTab {
                case .player:
                    PlayerView(
                        deck: engine.deckA,
                        libraryStore: libraryStore,
                        onSwitchToDJ: {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                selectedTab = .dj
                            }
                        },
                        onOpenDownloader: { showDownloader = true },
                        onPickFromFiles: { pickFromFiles(for: .a, switchToPlayer: true) },
                        onSendToDeckB: { item in
                            loadURL(item.url, into: .b, persist: false)
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                selectedTab = .dj
                            }
                            showToast("Loaded into Deck B")
                        },
                        onEditItem: { item in
                            playerEditItem = item
                        }
                    )

                case .dj:
                    djConsoleView

                case .library:
                    TrackLibraryView(
                        targetDeck: .a,
                        isTabMode: true,
                        libraryStore: libraryStore,
                        onPickFromFiles: { pickFromFiles(for: .a, switchToPlayer: false) },
                        onPickFromMusicApp: { pickFromMusicApp(for: .a) },
                        onOpenDownloader: { showDownloader = true },
                        onClearCaches: {
                            engine.clearAllCaches()
                            libraryStore.cleanupOrphanedArtwork()
                            showToast("Caches cleared safely")
                        },
                        onSelectTrack: { item, list in
                            engine.playFromLibrary(item, in: list)
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                selectedTab = .player
                            }
                        },
                        onLoadToDeck: { item, deck in
                            loadURL(item.url, into: deck, persist: false)
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                selectedTab = .dj
                            }
                            showToast("Loaded into Deck \(deck.rawValue)")
                        },
                        onSelectDemo: { preset in
                            engine.deckA.loadDemoTrack(preset)
                            engine.crossfader = -1.0
                            engine.deckA.play()
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                selectedTab = .player
                            }
                        },
                        onMetadataUpdated: { result in
                            handleMetadataSaved(result)
                        }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let toastMessage {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(toastMessage)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.green.opacity(0.45), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Docked Bottom Bar: NEVER overlaps Player, DJ, or Library on any iPhone size
            VStack(spacing: 6) {
                if selectedTab == .library {
                    miniPlayerBar
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                floatingTabBar
                    .padding(.horizontal, 26)
                    .padding(.bottom, 4)
            }
            .padding(.top, 6)
            .background(Color(red: 0.03, green: 0.035, blue: 0.055).ignoresSafeArea(edges: .bottom))
        }
        .sheet(item: $libraryTargetDeck) { targetDeck in
            TrackLibraryView(
                targetDeck: targetDeck,
                isTabMode: false,
                libraryStore: libraryStore,
                onPickFromFiles: { pickFromFiles(for: targetDeck, switchToPlayer: false) },
                onPickFromMusicApp: { pickFromMusicApp(for: targetDeck) },
                onOpenDownloader: { showDownloader = true },
                onSelectTrack: { item, _ in
                    loadURL(item.url, into: targetDeck, persist: false)
                },
                onLoadToDeck: { item, deck in
                    loadURL(item.url, into: deck, persist: false)
                },
                onSelectDemo: { preset in
                    let deck = targetDeck == .a ? engine.deckA : engine.deckB
                    deck.loadDemoTrack(preset)
                },
                onMetadataUpdated: { result in
                    handleMetadataSaved(result)
                }
            )
        }
        .sheet(isPresented: $showDownloader) {
            DownloaderView(
                downloader: downloader,
                libraryStore: libraryStore,
                onPlayNow: { item in
                    engine.playFromLibrary(item, in: libraryStore.savedTracks)
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        selectedTab = .player
                    }
                },
                onLoadToDeck: { item, deck in
                    loadURL(item.url, into: deck, persist: false)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        selectedTab = .dj
                    }
                    showToast("Loaded into Deck \(deck.rawValue)")
                }
            )
        }
        .sheet(item: $playerEditItem) { item in
            EditTrackMetadataView(item: item) { newTitle, newArtist, newAlbum, newArtwork, removeExisting in
                let result = libraryStore.saveMetadata(
                    for: item.url,
                    title: newTitle,
                    artist: newArtist,
                    album: newAlbum,
                    newArtwork: newArtwork,
                    removeExistingArtwork: removeExisting,
                    writeToAudioFile: true
                )
                handleMetadataSaved(result)
            }
        }
        .onOpenURL { incomingURL in
            let target: DeckID = engine.deckA.isPlaying && !engine.deckB.isPlaying ? .b : .a
            loadURL(incomingURL, into: target, persist: true)
            showToast("Imported song to Library")
        }
        .alert("Import Error", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - DJ Console Tab

    private var djConsoleView: some View {
        ZStack {
            // Deep obsidian studio background with subtle Deck A / Deck B ambient lighting
            ZStack {
                Color(red: 0.025, green: 0.032, blue: 0.055)
                RadialGradient(
                    colors: [DeckID.a.accentColor.opacity(0.11), .clear],
                    center: .topLeading,
                    startRadius: 30,
                    endRadius: 380
                )
                RadialGradient(
                    colors: [DeckID.b.accentColor.opacity(0.10), .clear],
                    center: .bottomTrailing,
                    startRadius: 30,
                    endRadius: 380
                )
            }
            .ignoresSafeArea()

            VStack(spacing: 10) {
                // Sleek Top App Bar with SpinDeck Logo
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image("SpinDeckLogo")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(
                                        LinearGradient(
                                            colors: [DeckID.a.accentColor.opacity(0.8), DeckID.b.accentColor.opacity(0.8)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            .shadow(color: DeckID.a.accentColor.opacity(0.35), radius: 5)

                        Text("SPINDECK")
                            .font(.system(size: 17, weight: .black, design: .rounded))
                            .tracking(1.6)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.white, Color(white: 0.82)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        Text("PRO")
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                LinearGradient(
                                    colors: [DeckID.a.accentColor.opacity(0.35), DeckID.b.accentColor.opacity(0.35)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .foregroundColor(.white)
                            .cornerRadius(4)
                    }

                    Spacer()

                    if let err = engine.audioErrorMessage {
                        Text(err)
                            .font(.caption2)
                            .foregroundColor(.red)
                            .lineLimit(1)
                    } else if isSynced {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text("SYNC")
                                .font(.system(size: 9, weight: .black, design: .monospaced))
                                .foregroundColor(.green)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.14))
                        .clipShape(Capsule())
                    }

                    Button {
                        showDownloader = true
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.cyan)
                            .padding(5)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }

                    Button {
                        libraryTargetDeck = .a
                    } label: {
                        Label("Load", systemImage: "folder.badge.plus")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(Color.white.opacity(0.10))
                            .foregroundColor(.white)
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1)
                            )
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)

                ScrollView(showsIndicators: false) {
                    if sizeClass == .regular {
                        // iPad / Landscape Wide Layout: Side-by-side Decks
                        VStack(spacing: 12) {
                            HStack(alignment: .top, spacing: 12) {
                                DeckView(
                                    deck: engine.deckA,
                                    onImportAudio: { pickFromFiles(for: .a, switchToPlayer: false) },
                                    onOpenLibrary: { libraryTargetDeck = .a },
                                    onSync: { engine.syncDeck(.a, to: .b) }
                                )
                                DeckView(
                                    deck: engine.deckB,
                                    onImportAudio: { pickFromFiles(for: .b, switchToPlayer: false) },
                                    onOpenLibrary: { libraryTargetDeck = .b },
                                    onSync: { engine.syncDeck(.b, to: .a) }
                                )
                            }
                            MixerStripView(deckA: engine.deckA, deckB: engine.deckB)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 16)
                    } else {
                        // iPhone Portrait Layout: Stacked Decks + Console Mixer
                        VStack(spacing: 10) {
                            DeckView(
                                deck: engine.deckA,
                                onImportAudio: { pickFromFiles(for: .a, switchToPlayer: false) },
                                onOpenLibrary: { libraryTargetDeck = .a },
                                onSync: { engine.syncDeck(.a, to: .b) }
                            )

                            MixerStripView(deckA: engine.deckA, deckB: engine.deckB)

                            DeckView(
                                deck: engine.deckB,
                                onImportAudio: { pickFromFiles(for: .b, switchToPlayer: false) },
                                onOpenLibrary: { libraryTargetDeck = .b },
                                onSync: { engine.syncDeck(.b, to: .a) }
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 16)
                    }
                }
            }
        }
    }

    // MARK: - Floating Apple Music Mini-Player & Tab Bar

    private var miniPlayerBar: some View {
        MiniPlayerBar(deck: engine.deckA, engine: engine) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                selectedTab = .player
            }
        }
    }

    private var floatingTabBar: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let isSelected = (selectedTab == tab)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 16, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(isSelected ? .white : .white.opacity(0.50))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        isSelected
                            ? Capsule().fill(Color.white.opacity(0.14))
                            : Capsule().fill(Color.clear)
                    )
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.42), radius: 10, y: 3)
    }

    // MARK: - Actions & Helpers

    private func handleMetadataSaved(_ result: MetadataSaveResult) {
        engine.syncQueueMetadata(result)
        if result.embeddedInFile {
            showToast("Updated file & ID3 tags for Files app")
        } else {
            showToast("Track info updated")
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            toastMessage = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toastMessage == text {
                withAnimation(.easeOut(duration: 0.25)) {
                    toastMessage = nil
                }
            }
        }
    }

    private func pickFromFiles(for deck: DeckID, switchToPlayer: Bool) {
        NativeMediaPickers.shared.presentFilePicker { result in
            switch result {
            case .success(let url):
                loadURL(url, into: deck, persist: true, autoPlayInPlayer: switchToPlayer)
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    private func pickFromMusicApp(for deck: DeckID) {
        NativeMediaPickers.shared.presentMusicLibraryPicker { result in
            switch result {
            case .success(let url):
                loadURL(url, into: deck, persist: false)
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    private func loadURL(_ url: URL, into targetDeck: DeckID, persist: Bool, autoPlayInPlayer: Bool = false) {
        let deck = targetDeck == .a ? engine.deckA : engine.deckB
        Task { @MainActor in
            let urlToLoad: URL
            if persist {
                urlToLoad = libraryStore.persistToLibrary(from: url)
            } else {
                urlToLoad = url
            }

            // Read any existing embedded ID3 / MP4 tags automatically on import
            await libraryStore.importEmbeddedMetadataIfNeeded(for: urlToLoad)

            let title = libraryStore.displayTitle(for: urlToLoad)
            let artist = libraryStore.displayArtist(for: urlToLoad)
            let artPath = libraryStore.artworkURL(for: urlToLoad)?.path
            let fileKey = libraryStore.metadataKey(for: urlToLoad)

            do {
                try await deck.loadFile(
                    url: urlToLoad,
                    displayTitle: title,
                    displayArtist: artist,
                    artworkPath: artPath,
                    sourceFileKey: fileKey
                )
                if autoPlayInPlayer {
                    if engine.crossfader > -0.95 && !engine.deckB.isPlaying {
                        engine.crossfader = -1.0
                    }
                    deck.play()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        selectedTab = .player
                    }
                }
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

private struct MiniPlayerBar: View {
    @ObservedObject var deck: DeckController
    @ObservedObject var engine: DJEngine
    let onTap: () -> Void

    private var progress: CGFloat {
        guard deck.duration > 0 else { return 0 }
        return CGFloat(min(1.0, max(0.0, deck.currentTime / deck.duration)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                if let path = deck.track?.artworkPath, let uiImage = UIImage(contentsOfFile: path) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image("SpinDeckLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(deck.track?.title ?? "Ready to Play")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(deck.track?.artist ?? "Tap a song in Library")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if deck.isPlaying {
                        deck.pause()
                    } else {
                        if engine.crossfader > -0.95 && !engine.deckB.isPlaying {
                            engine.crossfader = -1.0
                        }
                        deck.play()
                    }
                } label: {
                    Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    engine.playNextTrack(autoAdvance: false)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(engine.playbackQueue.isEmpty ? .gray : .white)
                        .frame(width: 32, height: 32)
                }
                .disabled(engine.playbackQueue.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Subtle live playback progress hairline
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle()
                        .fill(Color.cyan.opacity(0.85))
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 2)
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.42), radius: 14, y: 6)
        .onTapGesture(perform: onTap)
    }
}

