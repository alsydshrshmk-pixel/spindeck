import SwiftUI

struct ContentView: View {
    @EnvironmentObject var engine: DJEngine
    @Environment(\.horizontalSizeClass) private var sizeClass

    @StateObject private var libraryStore = TrackLibraryStore()
    @State private var libraryTargetDeck: DeckID?
    @State private var importError: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                // Top App Bar
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "opticaldisc.fill")
                            .foregroundColor(.cyan)
                        Text("SPINDECK")
                            .font(.system(size: 16, weight: .black, design: .rounded))
                            .tracking(1.5)
                            .foregroundColor(.white)
                        Text("DJ")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.25))
                            .foregroundColor(.cyan)
                            .cornerRadius(4)
                    }

                    Spacer()

                    if let err = engine.audioErrorMessage {
                        Text(err)
                            .font(.caption2)
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }

                    Button {
                        libraryTargetDeck = .a
                    } label: {
                        Label("Library", systemImage: "folder.badge.plus")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.12))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)

                ScrollView {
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
                    } else {
                        // iPhone Portrait Layout: Stacked Decks + Mixer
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
                        .padding(.bottom, 16)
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
                onSelectURL: { url in loadURL(url, into: targetDeck, persist: false) },
                onSelectDemo: { preset in
                    let deck = targetDeck == .a ? engine.deckA : engine.deckB
                    deck.loadDemoTrack(preset)
                }
            )
        }
        .onOpenURL { incomingURL in
            // Support "Open in / Share to SpinDeck" from Files, WhatsApp, Telegram, Safari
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

            do {
                try await deck.loadFile(url: urlToLoad)
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
