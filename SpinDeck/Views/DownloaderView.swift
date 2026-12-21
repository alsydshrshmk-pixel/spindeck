import SwiftUI
import UIKit

/// Native URLSession Downloader sheet for Albumaty song pages and direct MP3/M4A/WAV links.
/// Automatically fetches official Title/Artist/Album/High-Res Cover Art via iTunes Search API
/// and embeds real ID3v2.3 tags into saved MP3 files.
struct DownloaderView: View {
    @ObservedObject var downloader: AlbumatyDownloader
    @ObservedObject var libraryStore: TrackLibraryStore
    let onPlayNow: (LibraryTrackItem) -> Void
    let onLoadToDeck: (LibraryTrackItem, DeckID) -> Void

    @Environment(\.dismiss) private var dismiss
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
                    VStack(spacing: 18) {
                        // Hero Header
                        VStack(spacing: 8) {
                            ZStack {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [DeckID.a.accentColor.opacity(0.28), DeckID.b.accentColor.opacity(0.25)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 62, height: 62)
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(
                                        LinearGradient(
                                            colors: [.cyan, .purple],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                            }

                            Text("Native Audio Downloader")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .foregroundColor(.white)

                            Text("Paste an Albumaty song page or direct .mp3 / .m4a link.\nSpinDeck saves it locally and auto-fetches official cover art & ID3 tags.")
                                .font(.system(size: 12.5))
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                        }
                        .padding(.top, 8)

                        // URL Input Box
                        VStack(spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "link")
                                    .foregroundColor(.cyan)
                                    .font(.system(size: 14, weight: .semibold))

                                TextField("https://www.albumaty.com/... or .mp3", text: $urlInput)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(.white)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.go)
                                    .onSubmit {
                                        startIfValid()
                                    }

                                if !urlInput.isEmpty {
                                    Button {
                                        urlInput = ""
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
                                        startIfValid()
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
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )

                        // Live Phase / Progress / Result Card
                        phaseCard

                        // Storage Info Note
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundColor(.cyan.opacity(0.8))
                            Text("Saved to Files → On My iPhone → SpinDeck → Tracks with real embedded ID3v2.3 Title, Artist, Album & Cover Art.")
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
            .navigationTitle("Downloader")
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

    @ViewBuilder
    private var phaseCard: some View {
        switch downloader.phase {
        case .idle:
            VStack(alignment: .leading, spacing: 10) {
                stepRow(number: "1", title: "Direct Native Download", subtitle: "Extracts MP3 and streams via URLSession downloadTask", color: .cyan)
                stepRow(number: "2", title: "Official iTunes Metadata", subtitle: "Matches Title, Artist, Album & 600×600 Cover Art automatically", color: .purple)
                stepRow(number: "3", title: "Real ID3v2.3 Tagging", subtitle: "Embeds tags directly inside the MP3 file for iOS Files app", color: .green)
            }
            .padding(14)
            .background(Color.white.opacity(0.045))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))

        case .analyzing:
            statusProgressCard(
                title: "Analyzing Link...",
                subtitle: "Finding direct audio stream on the page",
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
                title: "Fetching Official Cover & Info...",
                subtitle: "Querying iTunes Search API (no login required)",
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
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    if let item = completedTrackItem,
                       let path = item.artworkPath,
                       let uiImage = UIImage(contentsOfFile: path) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image("SpinDeckLogo")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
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
                    .font(.system(size: 11.5))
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
                                .padding(.vertical, 10)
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
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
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
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(DeckID.b.accentColor.opacity(0.20))
                                .foregroundColor(DeckID.b.accentColor)
                                .cornerRadius(10)
                        }
                    }
                }

                Button {
                    urlInput = ""
                    downloader.reset()
                } label: {
                    Text("Download Another Song")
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
                Label("Download Failed", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.orange)

                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    downloader.reset()
                } label: {
                    Text("Dismiss")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.cyan)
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
                ProgressView()
                    .tint(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.gray)
                }
                Spacer()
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

    private func startIfValid() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        downloader.startDownload(from: trimmed, libraryStore: libraryStore)
    }
}
