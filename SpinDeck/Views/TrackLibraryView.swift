import SwiftUI
import UIKit

private enum LibrarySegment: String, CaseIterable, Identifiable {
    case all = "All"
    case favorites = "Favorites"
    case playlists = "Playlists"

    var id: String { rawValue }
}

/// Dual-purpose Library view:
/// - `isTabMode == true`: Full Music Library tab (Search, All / Favorites / Playlists, Downloader, Favorites hearts, Play queue, Load to Deck A/B).
/// - `isTabMode == false`: Modal deck loader sheet opened from DJ mode (`Load Deck A` / `Load Deck B`).
struct TrackLibraryView: View {
    let targetDeck: DeckID
    var isTabMode: Bool = false
    @ObservedObject var libraryStore: TrackLibraryStore
    let onPickFromFiles: () -> Void
    let onPickFromMusicApp: () -> Void
    var onOpenDownloader: (() -> Void)? = nil
    var onClearCaches: (() -> Void)? = nil
    let onSelectTrack: (LibraryTrackItem, [LibraryTrackItem]) -> Void
    var onLoadToDeck: ((LibraryTrackItem, DeckID) -> Void)? = nil
    let onSelectDemo: (DemoTrackPreset) -> Void
    let onMetadataUpdated: (MetadataSaveResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var segment: LibrarySegment = .all
    @State private var searchText = ""
    @State private var editingItem: LibraryTrackItem?
    @State private var playlistTargetItem: LibraryTrackItem?
    @State private var pendingPlaylistTrackID: String?
    @State private var newPlaylistName = ""
    @State private var showNewPlaylistAlert = false
    @State private var cacheSizeText = CacheManager.formattedCacheSize()

    private var filteredAllTracks: [LibraryTrackItem] {
        filter(libraryStore.savedTracks)
    }

    private var filteredFavorites: [LibraryTrackItem] {
        filter(libraryStore.favoriteTracks)
    }

    private func filter(_ items: [LibraryTrackItem]) -> [LibraryTrackItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.compactMap { item -> (LibraryTrackItem, Double)? in
            let s = SmartSongSearch.fuzzyScore(query: q, title: item.title, artist: item.artist)
            let albumBoost = item.album.map { SmartSongSearch.fuzzyScore(query: q, title: $0) } ?? 0.0
            let best = max(s, albumBoost * 0.9)
            return best >= 0.48 ? (item, best) : nil
        }
        .sorted { $0.1 > $1.1 }
        .map { $0.0 }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.032, green: 0.038, blue: 0.062).ignoresSafeArea()

                VStack(spacing: 0) {
                    if isTabMode {
                        Picker("Section", selection: $segment) {
                            ForEach(LibrarySegment.allCases) { seg in
                                Text(seg.rawValue).tag(seg)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                    }

                    List {
                        // Import & Download Action Cards
                        if !isTabMode || segment == .all {
                            importSection
                        }

                        if isTabMode && segment == .favorites {
                            trackListSection(
                                header: "FAVORITES (\(filteredFavorites.count))",
                                items: filteredFavorites,
                                emptyTitle: "No favorite songs yet",
                                emptySubtitle: "Tap the heart button on any song in Player or Library to save it here."
                            )
                        } else if isTabMode && segment == .playlists {
                            playlistsSection
                        } else {
                            trackListSection(
                                header: "MY TRACKS (\(filteredAllTracks.count))",
                                items: filteredAllTracks,
                                emptyTitle: searchText.isEmpty ? "No saved songs yet" : "No matching songs",
                                emptySubtitle: searchText.isEmpty
                                    ? "Download via Albumaty/MP3 URL, pick from Files, share any song to SpinDeck, or copy files into Files → On My iPhone → SpinDeck."
                                    : "Try a different song title or artist name."
                            )
                        }

                        // Built-in Demo Grooves (shown in DJ modal or at bottom of All tab)
                        if !isTabMode || segment == .all {
                            demoSection
                        }

                        // Storage & Cache Manager (always visible in Library tab)
                        if isTabMode {
                            storageSection
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .listStyle(.insetGrouped)
                    .safeAreaInset(edge: .bottom) {
                        if isTabMode {
                            Color.clear.frame(height: 14)
                        }
                    }
                }
            }
            .navigationTitle(isTabMode ? "Library" : "Load Deck \(targetDeck.rawValue)")
            .navigationBarTitleDisplayMode(isTabMode ? .large : .inline)
            .searchable(text: $searchText, prompt: "Smart search songs, artists, albums")
            .toolbar {
                if !isTabMode {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let onOpenDownloader {
                        Button {
                            if !isTabMode {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                    onOpenDownloader()
                                }
                            } else {
                                onOpenDownloader()
                            }
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.cyan)
                        }
                    }
                }
            }
            .sheet(item: $editingItem) { item in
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
                    onMetadataUpdated(result)
                }
            }
            .sheet(item: $playlistTargetItem) { item in
                AddToPlaylistSheet(
                    track: item,
                    libraryStore: libraryStore,
                    onCreateNew: {
                        pendingPlaylistTrackID = item.id
                        showNewPlaylistAlert = true
                    }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
            .alert("New Playlist", isPresented: $showNewPlaylistAlert) {
                TextField("Playlist Name", text: $newPlaylistName)
                Button("Cancel", role: .cancel) {
                    newPlaylistName = ""
                    pendingPlaylistTrackID = nil
                }
                Button("Create") {
                    libraryStore.createPlaylist(name: newPlaylistName)
                    if let created = libraryStore.playlists.last, let trackID = pendingPlaylistTrackID {
                        libraryStore.addTrack(trackID, to: created.id)
                    }
                    newPlaylistName = ""
                    pendingPlaylistTrackID = nil
                }
            }
            .onAppear {
                libraryStore.refresh()
                cacheSizeText = CacheManager.formattedCacheSize()
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Import & Downloader Section

    private var importSection: some View {
        Section {
            if let onOpenDownloader {
                Button {
                    triggerAction(onOpenDownloader)
                } label: {
                    importRow(
                        icon: "arrow.down.circle.fill",
                        tint: .cyan,
                        title: "Download from URL / Albumaty",
                        subtitle: "Direct MP3 + auto official cover art & ID3v2.3 tags"
                    )
                }
                .listRowBackground(Color(white: 0.115))
            }

            Button {
                triggerAction(onPickFromFiles)
            } label: {
                importRow(
                    icon: "folder.fill.badge.plus",
                    tint: targetDeck.accentColor,
                    title: "Browse Files App",
                    subtitle: "MP3, M4A, WAV, FLAC, AAC, MP4 — all files selectable"
                )
            }
            .listRowBackground(Color(white: 0.115))

            Button {
                triggerAction(onPickFromMusicApp)
            } label: {
                importRow(
                    icon: "music.note",
                    tint: .pink,
                    title: "Music App Library",
                    subtitle: "Local non-DRM songs stored on this iPhone"
                )
            }
            .listRowBackground(Color(white: 0.115))
        } header: {
            Text(isTabMode ? "ADD MUSIC" : "IMPORT TO DECK \(targetDeck.rawValue)")
        }
    }

    private func triggerAction(_ action: @escaping () -> Void) {
        if isTabMode {
            action()
        } else {
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                action()
            }
        }
    }

    private func importRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.gray)
        }
        .padding(.vertical, 3)
    }

    // MARK: - Tracks Section

    private func trackListSection(header: String, items: [LibraryTrackItem], emptyTitle: String, emptySubtitle: String) -> some View {
        Section {
            if items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(emptyTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                    Text(emptySubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(.gray)
                }
                .padding(.vertical, 6)
                .listRowBackground(Color(white: 0.085))
            } else {
                ForEach(items) { item in
                    trackRow(item: item, sourceList: items)
                }
            }
        } header: {
            HStack {
                Text(header)
                Spacer()
                Button("Refresh") {
                    libraryStore.refresh()
                }
                .font(.caption2)
            }
        }
    }

    private func trackRow(item: LibraryTrackItem, sourceList: [LibraryTrackItem]) -> some View {
        let isFav = libraryStore.isFavorite(key: item.id)

        return HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelectTrack(item, sourceList)
                if !isTabMode { dismiss() }
            } label: {
                HStack(spacing: 10) {
                    trackArtworkThumbnail(path: item.artworkPath)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(item.artist)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(targetDeck.accentColor.opacity(0.88))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text("\(item.fileExtension) • \(item.fileSizeText)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(.gray)
                            if let album = item.album, !album.isEmpty {
                                Text("• \(album)")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.gray.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isTabMode {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    libraryStore.toggleFavorite(key: item.id)
                } label: {
                    Image(systemName: isFav ? "heart.fill" : "heart")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(isFav ? Color(red: 1.0, green: 0.25, blue: 0.45) : .gray)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        onSelectTrack(item, sourceList)
                    } label: {
                        Label("Play Now", systemImage: "play.fill")
                    }
                    if let onLoadToDeck {
                        Button {
                            onLoadToDeck(item, .a)
                        } label: {
                            Label("Load to Deck A", systemImage: "a.circle")
                        }
                        Button {
                            onLoadToDeck(item, .b)
                        } label: {
                            Label("Load to Deck B", systemImage: "b.circle")
                        }
                    }
                    Divider()
                    Button {
                        playlistTargetItem = item
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                    }
                    Button {
                        editingItem = item
                    } label: {
                        Label("Edit Info & Cover (ID3)", systemImage: "pencil")
                    }
                    Divider()
                    Button(role: .destructive) {
                        libraryStore.deleteTrack(item)
                    } label: {
                        Label("Delete File", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            } else {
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
                    onSelectTrack(item, sourceList)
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
        }
        .padding(.vertical, 2)
        .listRowBackground(Color(white: 0.115))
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

    // MARK: - Playlists Section

    private var playlistsSection: some View {
        Section {
            Button {
                playlistTargetItem = nil
                pendingPlaylistTrackID = nil
                showNewPlaylistAlert = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundColor(.cyan)
                    Text("Create New Playlist")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(.cyan)
                }
                .padding(.vertical, 3)
            }
            .listRowBackground(Color(white: 0.115))

            if libraryStore.playlists.isEmpty {
                Text("Create playlists to organize your favorite tracks for daily listening or DJ sets.")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                    .padding(.vertical, 4)
                    .listRowBackground(Color(white: 0.085))
            } else {
                ForEach(libraryStore.playlists) { playlist in
                    let pTracks = libraryStore.tracks(in: playlist)
                    NavigationLink {
                        PlaylistDetailView(
                            playlist: playlist,
                            libraryStore: libraryStore,
                            onSelectTrack: onSelectTrack,
                            onLoadToDeck: onLoadToDeck,
                            onEditItem: { editingItem = $0 }
                        )
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(
                                        LinearGradient(
                                            colors: [.cyan.opacity(0.28), .purple.opacity(0.28)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 44, height: 44)
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                Text("\(pTracks.count) song\(pTracks.count == 1 ? "" : "s")")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.gray)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Color(white: 0.115))
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            libraryStore.deletePlaylist(playlist)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("PLAYLISTS (\(libraryStore.playlists.count))")
        }
    }

    // MARK: - Demo Grooves

    private var demoSection: some View {
        Section {
            ForEach(DemoTrackPreset.allCases) { preset in
                Button {
                    onSelectDemo(preset)
                    if !isTabMode { dismiss() }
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
                .listRowBackground(Color(white: 0.115))
            }
        } header: {
            Text("DEMO GROOVES")
        }
    }

    // MARK: - Storage & Cache Manager

    private var storageSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive.fill")
                    .font(.title3)
                    .foregroundColor(.orange)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text("App Cache")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(.white)
                    Text("AI stems (350 MB max auto-cap) & temp audio buffers • \(cacheSizeText)")
                        .font(.system(size: 10.5))
                        .foregroundColor(.gray)
                }

                Spacer()

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onClearCaches?()
                    cacheSizeText = CacheManager.formattedCacheSize()
                } label: {
                    Text("Clear")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.20))
                        .foregroundColor(.orange)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
            .listRowBackground(Color(white: 0.115))
        } header: {
            Text("STORAGE")
        } footer: {
            Text("Clearing cache never deletes your downloaded songs or playlists in Documents/Tracks.")
                .foregroundColor(.gray)
        }
    }

    @ViewBuilder
    private func trackArtworkThumbnail(path: String?) -> some View {
        if let path, let uiImage = UIImage(contentsOfFile: path) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(targetDeck.accentColor.opacity(0.4), lineWidth: 0.8)
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(targetDeck.accentColor.opacity(0.14))
                    .frame(width: 46, height: 46)
                Image(systemName: "waveform.circle.fill")
                    .font(.title2)
                    .foregroundColor(targetDeck.accentColor)
            }
        }
    }
}

// MARK: - Playlist Detail View

private struct PlaylistDetailView: View {
    let playlist: UserPlaylist
    @ObservedObject var libraryStore: TrackLibraryStore
    let onSelectTrack: (LibraryTrackItem, [LibraryTrackItem]) -> Void
    var onLoadToDeck: ((LibraryTrackItem, DeckID) -> Void)?
    let onEditItem: (LibraryTrackItem) -> Void

    private var currentPlaylist: UserPlaylist {
        libraryStore.playlists.first(where: { $0.id == playlist.id }) ?? playlist
    }

    private var tracks: [LibraryTrackItem] {
        libraryStore.tracks(in: currentPlaylist)
    }

    var body: some View {
        ZStack {
            Color(red: 0.032, green: 0.038, blue: 0.062).ignoresSafeArea()

            List {
                if !tracks.isEmpty {
                    Section {
                        Button {
                            onSelectTrack(tracks[0], tracks)
                        } label: {
                            Label("Play All (\(tracks.count))", systemImage: "play.fill")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundColor(.cyan)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 4)
                        }
                        .listRowBackground(Color.cyan.opacity(0.14))
                    }
                }

                Section {
                    if tracks.isEmpty {
                        Text("This playlist is empty. Tap ••• on any song in Library to add it here.")
                            .font(.system(size: 12.5))
                            .foregroundColor(.gray)
                            .listRowBackground(Color(white: 0.085))
                    } else {
                        ForEach(tracks) { item in
                            HStack(spacing: 10) {
                                Button {
                                    onSelectTrack(item, tracks)
                                } label: {
                                    HStack(spacing: 10) {
                                        if let path = item.artworkPath, let uiImage = UIImage(contentsOfFile: path) {
                                            Image(uiImage: uiImage)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 44, height: 44)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                        } else {
                                            Image("SpinDeckLogo")
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 44, height: 44)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text(item.artist)
                                                .font(.system(size: 11.5))
                                                .foregroundColor(.gray)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    if let onLoadToDeck {
                                        Button { onLoadToDeck(item, .a) } label: { Label("Load Deck A", systemImage: "a.circle") }
                                        Button { onLoadToDeck(item, .b) } label: { Label("Load Deck B", systemImage: "b.circle") }
                                    }
                                    Button { onEditItem(item) } label: { Label("Edit Info", systemImage: "pencil") }
                                    Button(role: .destructive) {
                                        libraryStore.removeTrack(item.id, from: currentPlaylist.id)
                                    } label: {
                                        Label("Remove from Playlist", systemImage: "minus.circle")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundColor(.white.opacity(0.75))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(Color(white: 0.115))
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    libraryStore.removeTrack(item.id, from: currentPlaylist.id)
                                } label: {
                                    Label("Remove", systemImage: "minus.circle")
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 14)
            }
        }
        .navigationTitle(currentPlaylist.name)
        .navigationBarTitleDisplayMode(.large)
        .preferredColorScheme(.dark)
    }
}
