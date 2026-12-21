import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var engine: DJEngine
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var importingForDeck: DeckID?
    @State private var isFileImporterPresented = false
    @State private var importError: String?

    private var supportedAudioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .movie, .mpeg4Movie]
        if let flac = UTType("org.xiph.flac") {
            types.append(flac)
        }
        return types
    }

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
                                    onImportAudio: { openImporter(for: .a) },
                                    onSync: { engine.syncDeck(.a, to: .b) }
                                )
                                DeckView(
                                    deck: engine.deckB,
                                    onImportAudio: { openImporter(for: .b) },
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
                                onImportAudio: { openImporter(for: .a) },
                                onSync: { engine.syncDeck(.a, to: .b) }
                            )

                            MixerStripView(deckA: engine.deckA, deckB: engine.deckB)

                            DeckView(
                                deck: engine.deckB,
                                onImportAudio: { openImporter(for: .b) },
                                onSync: { engine.syncDeck(.b, to: .a) }
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 16)
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: supportedAudioTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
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

    private func openImporter(for deck: DeckID) {
        importingForDeck = deck
        DispatchQueue.main.async {
            isFileImporterPresented = true
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first, let targetDeck = importingForDeck else { return }
            let deck = targetDeck == .a ? engine.deckA : engine.deckB
            Task { @MainActor in
                do {
                    try await deck.loadFile(url: url)
                } catch {
                    importError = error.localizedDescription
                }
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }
}
