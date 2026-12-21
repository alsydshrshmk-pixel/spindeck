import SwiftUI
import UIKit

private enum DownloaderMode: String, CaseIterable, Identifiable {
    case search = "Search by Name"
    case link = "Direct Link"

    var id: String { rawValue }
}

/// Native Song Search & Downloader sheet:
/// - Parallel search across Albumaty (`search.php?q=...`) for direct MP3 download
///   AND iTunes official catalog for exact Title/Artist/Album/600×600 Cover Art.
/// - Direct Link fallback supporting Albumaty song pages and direct `.mp3`/`.m4a` URLs.
struct DownloaderView: View {
    @ObservedObject var downloader: AlbumatyDownloader
    @ObservedObject var libraryStore: TrackLibraryStore
    let onPlayNow: (LibraryTrackItem) -> Void
    let onLoadToDeck: (LibraryTrackItem, DeckID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: DownloaderMode = .search
    @State private var searchQuery = ""
    @State private var urlInput = ""

    private var completedTrackItem: LibraryTrackItem? {
        if case .completed(_, let fileURL) = downloader.phase {
            return libraryStore.savedTracks.first(where: { $0.url.standardizedFileURL.path == fileURL.standardizedFileURL.path })
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.035, green: 0.042, blue: 0.068).ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        Picker("Mode", selection: $mode) {
                            ForEach(DownloaderMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.top, 4)

                        if downloader.phase != .idle {
                            phaseCard
                        }

                        if mode == .search {
                            searchModeSection
                        } else {
                            directLinkModeSection
                        }

                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundColor(.cyan.opacity(0.8))
                            Text("Files save to Files → On My iPhone → SpinDeck → Tracks with embedded ID3v2.3 Title, Artist, Album & Cover Art.")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.035))
                        .cornerRadius(12)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Download Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Search by Name Mode

    private var searchModeSection: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.cyan)
                        .font(.system(size: 14, weight: .bold))

                    TextField("Song title (e.g. تملي معاك or البخت)", text: $searchQuery)
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            triggerSearch()
                        }

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            downloader.clearSearchResults()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.gray)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.08))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )

                Button {
                    triggerSearch()
                } label: {
                    HStack(spacing: 8) {
                        if downloader.isSearching {
                            ProgressView().tint(.white).scaleEffect(0.8)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text(downloader.isSearching ? "Searching..." : "Search Song")
                            .font(.system(size: 13.5, weight: .black))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing))
                    .foregroundColor(.white)
                    .cornerRadius(11)
                }
                .disabled(downloader.isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(14)
            .background(Color.white.opacity(0.04))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))

            if let suggestion = downloader.didYouMeanSuggestion {
                Button {
                    let cleanTitle = suggestion.components(separatedBy: " — ").first ?? suggestion
                    searchQuery = cleanTitle
                    triggerSearch()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.purple)
                        Text("Did you mean:")
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.70))
                        Text(suggestion)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.cyan)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.purple.opacity(0.14))
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.purple.opacity(0.35), lineWidth: 0.8))
                }
            }

            if let msg = downloader.searchStatusMessage {
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.70))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }

            // Section 1: Smart-ranked direct Albumaty MP3 downloads
            if !downloader.albumatyResults.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("DIRECT MP3 — SMART MATCH (\(downloader.albumatyResults.count))")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundColor(.green.opacity(0.92))
                        .padding(.horizontal, 4)

                    ForEach(downloader.albumatyResults) { song in
                        albumatyResultRow(song)
                    }
                }
            }

            // Section 2: Official catalog matches (Deezer + iTunes typo-tolerant!)
            if !downloader.searchResults.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("OFFICIAL CATALOG — WITH COVER (\(downloader.searchResults.count))")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 4)

                    ForEach(downloader.searchResults) { track in
                        searchResultRow(track)
                    }
                }
            }

            if downloader.albumatyResults.isEmpty && downloader.searchResults.isEmpty && downloader.phase == .idle && !downloader.isSearching {
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(number: "1", title: "Smart Fuzzy Search", subtitle: "Handles typos, Arabic & Franco (e.g. tamlly maak, تملي معك, البخت)", color: .cyan)
                    stepRow(number: "2", title: "One-Tap MP3 Download", subtitle: "Matches singer pages & direct MP3s straight into Documents/Tracks", color: .green)
                    stepRow(number: "3", title: "Auto Cover & Zero Bloat", subtitle: "Embeds ID3v2.3 cover art with strict 350 MB auto-capped cache", color: .purple)
                }
                .padding(14)
                .background(Color.white.opacity(0.045))
                .cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))
            }
        }
    }

    private func albumatyResultRow(_ song: AlbumatySongResult) -> some View {
        let isThisBusy = downloader.isBusy && downloader.activeAlbumatyID == song.id
        return HStack(spacing: 11) {
            Group {
                if let artURL = song.artworkURL {
                    AsyncImage(url: artURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            albumatyPlaceholderIcon
                        }
                    }
                } else {
                    albumatyPlaceholderIcon
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(song.title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if song.isBestMatch {
                        Label("BEST", systemImage: "sparkles")
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.28))
                            .foregroundColor(.green)
                            .cornerRadius(4)
                    }
                }
                HStack(spacing: 5) {
                    if let artist = song.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.green.opacity(0.95))
                            .lineLimit(1)
                    } else {
                        Text("Albumaty • Loading singer...")
                            .font(.system(size: 10.5))
                            .foregroundColor(.green.opacity(0.75))
                            .lineLimit(1)
                    }
                    if let dur = song.durationSeconds {
                        Text("• \(formatDuration(dur))")
                            .font(.system(size: 10))
                            .foregroundColor(.gray)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                downloader.startDownload(albumatySong: song, libraryStore: libraryStore)
            } label: {
                if isThisBusy {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(.black)
                        .frame(width: 34, height: 34)
                        .background(Color.green)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13.5, weight: .black))
                        .foregroundColor(.black)
                        .frame(width: 34, height: 34)
                        .background(Color.green)
                        .clipShape(Circle())
                }
            }
            .disabled(downloader.isBusy)
        }
        .padding(10)
        .background(Color.green.opacity(0.08))
        .cornerRadius(13)
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(Color.green.opacity(0.28), lineWidth: 0.8)
        )
    }

    private var albumatyPlaceholderIcon: some View {
        ZStack {
            LinearGradient(
                colors: [Color.green.opacity(0.32), Color.cyan.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
        }
    }

    private func searchResultRow(_ track: SongSearchResult) -> some View {
        let isSelectedBusy = downloader.isBusy && downloader.activeAlbumatyID == nil && downloader.selectedSearchTrack?.id == track.id
        return HStack(spacing: 11) {
            AsyncImage(url: track.artworkURL100 ?? track.artworkURL600) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image("SpinDeckLogo").resizable().scaledToFill().opacity(0.75)
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.cyan.opacity(0.9))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let album = track.album, !album.isEmpty {
                        Text(album)
                            .lineLimit(1)
                    }
                    if let dur = track.durationSeconds {
                        Text("• \(formatDuration(dur))")
                    }
                }
                .font(.system(size: 10))
                .foregroundColor(.gray)
            }

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                downloader.startDownload(for: track, rawQuery: searchQuery, libraryStore: libraryStore)
            } label: {
                if isSelectedBusy {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(.black)
                        .frame(width: 34, height: 34)
                        .background(Color.cyan)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13.5, weight: .black))
                        .foregroundColor(.black)
                        .frame(width: 34, height: 34)
                        .background(Color.cyan)
                        .clipShape(Circle())
                }
            }
            .disabled(downloader.isBusy)
        }
        .padding(10)
        .background(Color.white.opacity(0.06))
        .cornerRadius(13)
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
        )
    }

    // MARK: - Direct Link Mode

    private var directLinkModeSection: some View {
        VStack(spacing: 12) {
            if let picked = downloader.selectedSearchTrack {
                HStack(spacing: 10) {
                    AsyncImage(url: picked.artworkURL100 ?? picked.artworkURL600) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFill()
                        default: Image("SpinDeckLogo").resizable().scaledToFill()
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 7))

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Will apply exact cover & info:")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.cyan)
                        Text("\(picked.artist) – \(picked.title)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        downloader.clearSelectedTrack()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.gray)
                    }
                }
                .padding(10)
                .background(Color.cyan.opacity(0.11))
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.cyan.opacity(0.32), lineWidth: 0.8))
            }

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .foregroundColor(.cyan)
                        .font(.system(size: 14, weight: .semibold))

                    TextField("https://www.albumaty.com/song/... or .mp3", text: $urlInput)
                        .font(.system(size: 13.5))
                        .foregroundColor(.white)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { startDirectDownload() }

                    if !urlInput.isEmpty {
                        Button { urlInput = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.08))
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.14), lineWidth: 1))

                HStack(spacing: 10) {
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            urlInput = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.10))
                            .foregroundColor(.white)
                            .cornerRadius(11)
                    }
                    .disabled(downloader.isBusy)

                    Button {
                        if downloader.isBusy {
                            downloader.reset()
                        } else {
                            startDirectDownload()
                        }
                    } label: {
                        Label(
                            downloader.isBusy ? "Cancel" : "Download",
                            systemImage: downloader.isBusy ? "xmark" : "arrow.down.to.line"
                        )
                        .font(.system(size: 13, weight: .black))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            downloader.isBusy
                                ? LinearGradient(colors: [.red.opacity(0.8), .orange.opacity(0.75)], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(.white)
                        .cornerRadius(11)
                    }
                    .disabled(!downloader.isBusy && urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.04))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: - Live Progress & Result Card

    @ViewBuilder
    private var phaseCard: some View {
        switch downloader.phase {
        case .idle:
            EmptyView()

        case .analyzing:
            statusProgressCard(
                title: "Finding Audio Stream...",
                subtitle: downloader.selectedSearchTrack.map { "Matching \"\($0.artist) – \($0.title)\"" } ?? "Fetching direct MP3 link...",
                tint: .cyan,
                progress: nil
            )

        case .downloading(let progress, let receivedMB, let totalMB):
            let sizeText = totalMB > 0
                ? String(format: "%.1f MB / %.1f MB (%d%%)", receivedMB, totalMB, Int((progress * 100).rounded()))
                : String(format: "%.1f MB downloaded...", receivedMB)
            statusProgressCard(
                title: "Downloading Audio...",
                subtitle: sizeText,
                tint: .cyan,
                progress: totalMB > 0 ? progress : nil
            )

        case .fetchingMetadata:
            statusProgressCard(
                title: "Verifying Cover & Track Info...",
                subtitle: "Strict match check (prevents wrong covers)",
                tint: .purple,
                progress: nil
            )

        case .embeddingTags:
            statusProgressCard(
                title: "Embedding ID3v2.3 Tags...",
                subtitle: "Writing Title, Artist, Album & Cover Art into file",
                tint: .green,
                progress: nil
            )

        case .completed(let message, let fileURL):
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    if let item = completedTrackItem,
                       let path = item.artworkPath,
                       let uiImage = UIImage(contentsOfFile: path) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                    } else {
                        Image("SpinDeckLogo")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Label("Download Complete", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.green)
                        Text(completedTrackItem?.title ?? fileURL.deletingPathExtension().lastPathComponent)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(completedTrackItem?.artist ?? message)
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                            .lineLimit(1)
                    }
                    Spacer()
                }

                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let item = completedTrackItem {
                    HStack(spacing: 8) {
                        Button {
                            dismiss()
                            onPlayNow(item)
                        } label: {
                            Label("Play Now", systemImage: "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.cyan)
                                .foregroundColor(.black)
                                .cornerRadius(10)
                        }

                        Button {
                            dismiss()
                            onLoadToDeck(item, .a)
                        } label: {
                            Text("Deck A")
                                .font(.system(size: 12, weight: .bold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(DeckID.a.accentColor.opacity(0.20))
                                .foregroundColor(DeckID.a.accentColor)
                                .cornerRadius(10)
                        }

                        Button {
                            dismiss()
                            onLoadToDeck(item, .b)
                        } label: {
                            Text("Deck B")
                                .font(.system(size: 12, weight: .bold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(DeckID.b.accentColor.opacity(0.20))
                                .foregroundColor(DeckID.b.accentColor)
                                .cornerRadius(10)
                        }
                    }
                }

                Button {
                    urlInput = ""
                    downloader.clearSelectedTrack()
                    downloader.reset()
                } label: {
                    Text("Done / Download Another")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            .padding(14)
            .background(Color.green.opacity(0.08))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.green.opacity(0.35), lineWidth: 1))

        case .failed(let errorMessage):
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn't Auto-Download", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.orange)

                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    if downloader.failedNeedsDirectLink {
                        Button {
                            mode = .link
                            downloader.reset()
                        } label: {
                            Text("Use Direct Link")
                                .font(.system(size: 12, weight: .bold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.cyan.opacity(0.22))
                                .foregroundColor(.cyan)
                                .cornerRadius(8)
                        }
                    }

                    Button {
                        downloader.reset()
                    } label: {
                        Text("Dismiss")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.gray)
                    }
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.orange.opacity(0.10))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        }
    }

    private func statusProgressCard(title: String, subtitle: String, tint: Color, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView().tint(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                Spacer()
                Button("Cancel") {
                    downloader.reset()
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.red.opacity(0.9))
            }

            if let progress {
                ProgressView(value: progress)
                    .tint(tint)
                    .scaleEffect(x: 1, y: 1.5)
            }
        }
        .padding(14)
        .background(tint.opacity(0.09))
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(0.32), lineWidth: 1))
    }

    private func stepRow(number: String, title: String, subtitle: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Text(number)
                .font(.system(size: 12, weight: .black, design: .monospaced))
                .foregroundColor(color)
                .frame(width: 26, height: 26)
                .background(color.opacity(0.16))
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
            }
            Spacer()
        }
    }

    private func triggerSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        downloader.searchSongs(query: trimmed)
    }

    private func startDirectDownload() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        downloader.startDownload(
            from: trimmed,
            overrideTrack: downloader.selectedSearchTrack,
            libraryStore: libraryStore
        )
    }

    private func formatDuration(_ sec: Int) -> String {
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}
