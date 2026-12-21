import SwiftUI

struct TrackLibraryView: View {
    let targetDeck: DeckID
    @ObservedObject var libraryStore: TrackLibraryStore
    let onPickFromFiles: () -> Void
    let onPickFromMusicApp: () -> Void
    let onSelectURL: (URL) -> Void
    let onSelectDemo: (DemoTrackPreset) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                List {
                    // Import Sources Section
                    Section {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onPickFromFiles()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill.badge.plus")
                                    .font(.title3)
                                    .foregroundColor(targetDeck.accentColor)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Browse Files App")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("MP3, M4A, WAV, FLAC, AAC, MP4 — all files selectable")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color(white: 0.12))

                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onPickFromMusicApp()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "music.note")
                                    .font(.title3)
                                    .foregroundColor(.pink)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Music App Library")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Local non-DRM songs stored on this iPhone")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color(white: 0.12))
                    } header: {
                        Text("IMPORT TO DECK \(targetDeck.rawValue)")
                    }

                    // Saved Tracks (Documents/Tracks + On My iPhone -> SpinDeck)
                    Section {
                        if libraryStore.savedTracks.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("No saved songs yet")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.85))
                                Text("Pick a song via Browse Files App, share any audio file from WhatsApp/Telegram/Safari to SpinDeck, or copy songs into Files → On My iPhone → SpinDeck.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray)
                            }
                            .padding(.vertical, 6)
                            .listRowBackground(Color(white: 0.09))
                        } else {
                            ForEach(libraryStore.savedTracks) { item in
                                Button {
                                    onSelectURL(item.url)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "waveform.circle.fill")
                                            .font(.title3)
                                            .foregroundColor(targetDeck.accentColor)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text("\(item.fileExtension) • \(item.fileSizeText)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundColor(.gray)
                                        }
                                        Spacer()
                                        Text("LOAD")
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(targetDeck.accentColor.opacity(0.22))
                                            .foregroundColor(targetDeck.accentColor)
                                            .cornerRadius(6)
                                    }
                                }
                                .listRowBackground(Color(white: 0.12))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        libraryStore.deleteTrack(item)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("MY TRACKS (\(libraryStore.savedTracks.count))")
                            Spacer()
                            Button("Refresh") {
                                libraryStore.refresh()
                            }
                            .font(.caption2)
                        }
                    }

                    // Built-in Demo Grooves
                    Section {
                        ForEach(DemoTrackPreset.allCases) { preset in
                            Button {
                                onSelectDemo(preset)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "opticaldisc")
                                        .foregroundColor(.purple)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.title)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundColor(.white)
                                        Text("\(Int(preset.bpm)) BPM • Built-in Groove")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.gray)
                                    }
                                    Spacer()
                                }
                            }
                            .listRowBackground(Color(white: 0.12))
                        }
                    } header: {
                        Text("DEMO GROOVES")
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Load Deck \(targetDeck.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                    .foregroundColor(.white)
                }
            }
            .onAppear {
                libraryStore.refresh()
            }
        }
        .preferredColorScheme(.dark)
    }
}
