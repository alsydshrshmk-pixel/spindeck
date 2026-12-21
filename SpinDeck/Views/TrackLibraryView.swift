import SwiftUI
import UIKit

struct TrackLibraryView: View {
    let targetDeck: DeckID
    @ObservedObject var libraryStore: TrackLibraryStore
    let onPickFromFiles: () -> Void
    let onPickFromMusicApp: () -> Void
    let onSelectTrack: (LibraryTrackItem) -> Void
    let onSelectDemo: (DemoTrackPreset) -> Void
    let onMetadataUpdated: (String, String, String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editingItem: LibraryTrackItem?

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

                    // Saved Tracks (with custom Cover Art, Title, Artist & Edit button)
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
                                HStack(spacing: 10) {
                                    Button {
                                        onSelectTrack(item)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 10) {
                                            trackArtworkThumbnail(path: item.artworkPath)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundColor(.white)
                                                    .lineLimit(1)
                                                Text(item.artist)
                                                    .font(.system(size: 11, weight: .medium))
                                                    .foregroundColor(targetDeck.accentColor.opacity(0.85))
                                                    .lineLimit(1)
                                                Text("\(item.fileExtension) • \(item.fileSizeText)")
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundColor(.gray)
                                            }
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    // Edit Metadata (Cover Art, Title, Artist) Button
                                    Button {
                                        editingItem = item
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.white)
                                            .frame(width: 30, height: 30)
                                            .background(Color.white.opacity(0.12))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        onSelectTrack(item)
                                        dismiss()
                                    } label: {
                                        Text("LOAD")
                                            .font(.system(size: 10, weight: .black, design: .monospaced))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(targetDeck.accentColor.opacity(0.22))
                                            .foregroundColor(targetDeck.accentColor)
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 2)
                                .listRowBackground(Color(white: 0.12))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        libraryStore.deleteTrack(item)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button {
                                        editingItem = item
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.cyan)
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
            .sheet(item: $editingItem) { item in
                EditTrackMetadataView(item: item) { newTitle, newArtist, newArtwork, removeExisting in
                    let saved = libraryStore.saveMetadata(
                        for: item.url,
                        title: newTitle,
                        artist: newArtist,
                        newArtwork: newArtwork,
                        removeExistingArtwork: removeExisting
                    )
                    onMetadataUpdated(
                        libraryStore.metadataKey(for: item.url),
                        saved.title,
                        saved.artist,
                        libraryStore.artworkPath(for: saved)
                    )
                }
            }
            .onAppear {
                libraryStore.refresh()
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func trackArtworkThumbnail(path: String?) -> some View {
        if let path, let uiImage = UIImage(contentsOfFile: path) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(targetDeck.accentColor.opacity(0.45), lineWidth: 1)
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(targetDeck.accentColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "waveform.circle.fill")
                    .font(.title2)
                    .foregroundColor(targetDeck.accentColor)
            }
        }
    }
}
