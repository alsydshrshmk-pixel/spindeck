import SwiftUI

struct ContentView: View {
    @EnvironmentObject var engine: DJEngine
    @Environment(\.horizontalSizeClass) private var sizeClass

    @StateObject private var libraryStore = TrackLibraryStore()
    @State private var libraryTargetDeck: DeckID?
    @State private var importError: String?

    private var isSynced: Bool {
        abs(engine.deckA.effectiveBPM - engine.deckB.effectiveBPM) < 0.35
    }

    var body: some View {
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
                        libraryTargetDeck = .a
                    } label: {
                        Label("Library", systemImage: "folder.badge.plus")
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
                                    onImportAudio: { pickFromFiles(for: .a) },
                                    onOpenLibrary: { libraryTargetDeck = .a },
                                    onSync: { engine.syncDeck(.a, to: .b) }
                                )
                                DeckView(
                                    deck: engine.deckB,
                                    onImportAudio: { pickFromFiles(for: .b) },
                                    onOpenLibrary: { libraryTargetDeck = .b },
                                    onSync: { engine.syncDeck(.b, to: .a) }
                                )
                            }
                            MixerStripView(deckA: engine.deckA, deckB: engine.deckB)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 18)
                    } else {
                        // iPhone Portrait Layout: Stacked Decks + Console Mixer
                        VStack(spacing: 10) {
                            DeckView(
                                deck: engine.deckA,
                                onImportAudio: { pickFromFiles(for: .a) },
                                onOpenLibrary: { libraryTargetDeck = .a },
                                onSync: { engine.syncDeck(.a, to: .b) }
                            )

                            MixerStripView(deckA: engine.deckA, deckB: engine.deckB)

                            DeckView(
                                deck: engine.deckB,
                                onImportAudio: { pickFromFiles(for: .b) },
                                onOpenLibrary: { libraryTargetDeck = .b },
                                onSync: { engine.syncDeck(.b, to: .a) }
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 18)
                    }
                }
            }
        }
        .sheet(item: $libraryTargetDeck) { targetDeck in
            TrackLibraryView(
                targetDeck: targetDeck,
                libraryStore: libraryStore,
                onPickFromFiles: { pickFromFiles(for: targetDeck) },
                onPickFromMusicApp: { pickFromMusicApp(for: targetDeck) },
                onSelectTrack: { item in
                    loadURL(item.url, into: targetDeck, persist: false)
                },
                onSelectDemo: { preset in
                    let deck = targetDeck == .a ? engine.deckA : engine.deckB
                    deck.loadDemoTrack(preset)
                },
                onMetadataUpdated: { fileKey, title, artist, artworkPath in
                    engine.deckA.updateTrackMetadata(fileKey: fileKey, title: title, artist: artist, artworkPath: artworkPath)
                    engine.deckB.updateTrackMetadata(fileKey: fileKey, title: title, artist: artist, artworkPath: artworkPath)
                    engine.pushNowPlayingUpdate()
                }
            )
        }
        .onOpenURL { incomingURL in
            let target: DeckID = engine.deckA.isPlaying && !engine.deckB.isPlaying ? .b : .a
            loadURL(incomingURL, into: target, persist: true)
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

    private func pickFromFiles(for deck: DeckID) {
        NativeMediaPickers.shared.presentFilePicker { result in
            switch result {
            case .success(let url):
                loadURL(url, into: deck, persist: true)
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

    private func loadURL(_ url: URL, into targetDeck: DeckID, persist: Bool) {
        let deck = targetDeck == .a ? engine.deckA : engine.deckB
        Task { @MainActor in
            let urlToLoad: URL
            if persist {
                urlToLoad = libraryStore.persistToLibrary(from: url)
            } else {
                urlToLoad = url
            }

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
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
