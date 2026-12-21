import SwiftUI
import UIKit

/// Sleek Apple Music-inspired Daily Player interface powered directly by SpinDeck's DJEngine audio pipeline.
/// Features dynamic blurred cover-art backdrops, scaling hero artwork, interactive scrubber,
/// favorites, playlists, Up Next queue, and one-tap Reverb + Hybrid Dual-AI Stem Split sheet.
struct PlayerView: View {
    @EnvironmentObject var engine: DJEngine
    @ObservedObject var libraryStore: TrackLibraryStore
    let onSwitchToDJ: () -> Void
    let onOpenDownloader: () -> Void
    let onPickFromFiles: () -> Void
    let onSendToDeckB: (LibraryTrackItem) -> Void
    let onEditItem: (LibraryTrackItem) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0
    @State private var showFXSheet = false
    @State private var showQueueSheet = false
    @State private var showPlaylistPicker = false
    @State private var newPlaylistName = ""
    @State private var showNewPlaylistAlert = false

    private var deck: DeckController { engine.deckA }

    private var currentItem: LibraryTrackItem? {
        if let key = deck.track?.sourceFileKey {
            return libraryStore.savedTracks.first(where: { $0.id == key })
        }
        return nil
    }

    private var artworkImage: UIImage? {
        if let path = deck.track?.artworkPath, !path.isEmpty {
            return UIImage(contentsOfFile: path)
        }
        return nil
    }

    private var isFavorited: Bool {
        guard let key = deck.track?.sourceFileKey else { return false }
        return libraryStore.isFavorite(key: key)
    }

    private var displayTime: TimeInterval {
        isScrubbing ? scrubTime : deck.currentTime
    }

    private var progressFraction: Double {
        guard deck.duration > 0 else { return 0 }
        return min(1.0, max(0.0, displayTime / deck.duration))
    }

    private var hasActiveFX: Bool {
        deck.isAIEnhanceEnabled ||
        (deck.isReverbActive && deck.reverbWetDry > 0.01) ||
        (deck.isEchoActive && deck.echoWetDry > 0.01) ||
        deck.isAIStemsReady ||
        abs(deck.vocalLevel - deck.musicLevel) > 0.02
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 690
            let artSize = min(
                max(210, geo.size.width - (isCompactHeight ? 84 : 56)),
                min(geo.size.height * (isCompactHeight ? 0.39 : 0.44), 390)
            )

            ZStack {
                // 1. Dynamic Blurred Apple Music Backdrop
                dynamicBackdrop
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.6), value: deck.track?.artworkPath ?? deck.track?.title)

                // 2. Main Vertical Player Layout
                VStack(spacing: isCompactHeight ? 14 : 22) {
                    // Top Bar: subtle mode header + quick DJ jump + actions
                    topHeader
                        .padding(.horizontal, 22)
                        .padding(.top, isCompactHeight ? 6 : 10)

                    Spacer(minLength: 2)

                    // Hero Album Artwork (scales smoothly with playback state like Apple Music)
                    heroArtworkView(size: artSize)
                        .onTapGesture {
                            if deck.hasPlayableAudio {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                if deck.isPlaying { deck.pause() } else { deck.play() }
                            }
                        }

                    Spacer(minLength: 2)

                    // Song Title, Artist, Album/Format Badge & Heart / More Controls
                    trackInfoRow
                        .padding(.horizontal, 26)

                    // Interactive Expanding Capsule Scrubber
                    scrubberSection
                        .padding(.horizontal, 26)

                    // Primary Transport Controls (Prev / Play-Pause / Next)
                    transportRow
                        .padding(.horizontal, 26)

                    // Secondary Apple Music Utility Row (Shuffle / Repeat / FX & AI / Queue)
                    utilityRow
                        .padding(.horizontal, 26)
                        .padding(.bottom, isCompactHeight ? 58 : 66)
                }
            }
        }
        .sheet(isPresented: $showFXSheet) {
            PlayerFXSheet(deck: deck)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQueueSheet) {
            PlayerQueueSheet(engine: engine, libraryStore: libraryStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlaylistPicker) {
            if let item = currentItem {
                AddToPlaylistSheet(
                    track: item,
                    libraryStore: libraryStore,
                    onCreateNew: { showNewPlaylistAlert = true }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
        .alert("New Playlist", isPresented: $showNewPlaylistAlert) {
            TextField("Playlist Name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
            Button("Create") {
                libraryStore.createPlaylist(name: newPlaylistName)
                if let created = libraryStore.playlists.last, let item = currentItem {
                    libraryStore.addTrack(item.id, to: created.id)
                }
                newPlaylistName = ""
            }
        }
    }

    // MARK: - Dynamic Background

    @ViewBuilder
    private var dynamicBackdrop: some View {
        ZStack {
            Color(red: 0.04, green: 0.045, blue: 0.07)

            if let img = artworkImage {
                GeometryReader { proxy in
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width * 1.25, height: proxy.size.height * 1.25)
                        .position(x: proxy.size.width / 2, y: proxy.size.height * 0.40)
                        .blur(radius: 62)
                        .saturation(1.45)
                        .opacity(0.68)
                }
            } else {
                RadialGradient(
                    colors: [
                        Color(red: 0.02, green: 0.56, blue: 0.78).opacity(0.42),
                        Color(red: 0.08, green: 0.14, blue: 0.28).opacity(0.32),
                        .clear
                    ],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 500
                )
                RadialGradient(
                    colors: [
                        Color(red: 0.88, green: 0.18, blue: 0.42).opacity(0.32),
                        Color(red: 0.36, green: 0.08, blue: 0.45).opacity(0.22),
                        .clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 460
                )
            }

            // Smooth readability scrim so white typography & controls always pop crisply
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.32), location: 0.0),
                    .init(color: Color.black.opacity(0.18), location: 0.42),
                    .init(color: Color.black.opacity(0.62), location: 0.78),
                    .init(color: Color.black.opacity(0.86), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: - Top Header

    private var topHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("NOW PLAYING")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.6)
                    .foregroundColor(.white.opacity(0.55))

                if let album = currentItem?.album, !album.isEmpty {
                    Text(album)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                } else {
                    Text("SpinDeck Music")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.82))
                }
            }

            Spacer()

            // Quick switch into Dual-Deck DJ Mode
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onSwitchToDJ()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .bold))
                    Text("DJ")
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .tracking(0.6)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6.5)
                .background(.ultraThinMaterial)
                .foregroundColor(.white)
                .overlay(
                    Capsule().stroke(Color.white.opacity(0.20), lineWidth: 0.8)
                )
                .clipShape(Capsule())
            }

            Menu {
                Button {
                    onOpenDownloader()
                } label: {
                    Label("Download Song (URL / Albumaty)", systemImage: "arrow.down.circle")
                }

                Button {
                    onPickFromFiles()
                } label: {
                    Label("Import from Files", systemImage: "folder.badge.plus")
                }

                if let item = currentItem {
                    Divider()
                    Button {
                        onEditItem(item)
                    } label: {
                        Label("Edit Song Info & Cover", systemImage: "pencil")
                    }
                    Button {
                        showPlaylistPicker = true
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                    }
                    Button {
                        onSendToDeckB(item)
                    } label: {
                        Label("Load into Deck B", systemImage: "opticaldisc")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }
        }
    }

    // MARK: - Hero Artwork

    private func heroArtworkView(size: CGFloat) -> some View {
        ZStack {
            ZStack {
                if let img = artworkImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image("SpinDeckLogo")
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(deck.isPlaying ? 0.58 : 0.36),
                radius: deck.isPlaying ? 34 : 18,
                x: 0,
                y: deck.isPlaying ? 20 : 10
            )
            .overlay {
                if deck.isLoading {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                    ProgressView()
                        .scaleEffect(1.3)
                        .tint(.white)
                }
            }
            .scaleEffect(deck.isPlaying ? 1.0 : 0.88)
            .animation(.spring(response: 0.48, dampingFraction: 0.72), value: deck.isPlaying)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Track Title, Artist, Pills & Heart

    private var trackInfoRow: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(deck.track?.title ?? "Ready to Play")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(deck.track?.artist ?? "Open Library to play songs")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)

                // Subtle Metadata Pills (Format / BPM / AI Status)
                HStack(spacing: 6) {
                    if let ext = currentItem?.fileExtension, !ext.isEmpty {
                        metaBadge(ext, tint: .white.opacity(0.75))
                    }
                    if let bpm = deck.track?.bpm, bpm > 0 {
                        metaBadge("\(Int(bpm.rounded())) BPM", tint: .cyan)
                    }
                    if deck.isAIEnhanceEnabled {
                        metaBadge("AI HD", tint: .purple)
                    }
                    if deck.isAIStemsReady {
                        metaBadge("AI READY", tint: .green)
                    } else if deck.isReverbActive && deck.reverbWetDry > 0.01 {
                        metaBadge("REVERB \(Int((deck.reverbWetDry * 100).rounded()))%", tint: .purple)
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 8)

            // Animated Favorite Heart
            if let key = deck.track?.sourceFileKey, currentItem != nil {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    libraryStore.toggleFavorite(key: key)
                } label: {
                    Image(systemName: isFavorited ? "heart.fill" : "heart")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(isFavorited ? Color(red: 1.0, green: 0.25, blue: 0.45) : .white.opacity(0.88))
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.13))
                        .clipShape(Circle())
                        .scaleEffect(isFavorited ? 1.08 : 1.0)
                        .animation(.spring(response: 0.28, dampingFraction: 0.55), value: isFavorited)
                }
            }
        }
    }

    private func metaBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .heavy, design: .monospaced))
            .foregroundColor(tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.11))
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
    }

    // MARK: - Apple Music Capsule Scrubber

    private var scrubberSection: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(0, min(width, width * CGFloat(progressFraction)))
                let barHeight: CGFloat = isScrubbing ? 11 : 6.5

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(0.95),
                                    isScrubbing ? .white : .white.opacity(0.82)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth, height: barHeight)
                        .shadow(color: isScrubbing ? .white.opacity(0.35) : .clear, radius: 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbing {
                                isScrubbing = true
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            }
                            let norm = Double(min(max(0, value.location.x / width), 1))
                            scrubTime = norm * deck.duration
                        }
                        .onEnded { value in
                            let norm = Double(min(max(0, value.location.x / width), 1))
                            let target = norm * deck.duration
                            deck.seek(to: target)
                            isScrubbing = false
                        }
                )
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isScrubbing)
            }
            .frame(height: 22)

            HStack {
                Text(Self.formatTime(displayTime))
                Spacer()
                Text("-\(Self.formatTime(max(0, deck.duration - displayTime)))")
            }
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
            .foregroundColor(isScrubbing ? .white : .white.opacity(0.55))
        }
    }

    // MARK: - Transport Row

    private var transportRow: some View {
        HStack(spacing: 42) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                engine.playPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 29, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 54, height: 54)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ScalePressStyle())

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
                    .font(.system(size: 46, weight: .bold))
                    .foregroundColor(.white)
                    .offset(x: deck.isPlaying ? 0 : 2.5)
                    .frame(width: 78, height: 78)
                    .contentShape(Circle())
            }
            .buttonStyle(ScalePressStyle())

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                engine.playNextTrack(autoAdvance: false)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 29, weight: .bold))
                    .foregroundColor(engine.playbackQueue.isEmpty ? .white.opacity(0.40) : .white)
                    .frame(width: 54, height: 54)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ScalePressStyle())
            .disabled(engine.playbackQueue.isEmpty)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bottom Utility Row

    private var utilityRow: some View {
        HStack {
            // Shuffle
            utilityButton(
                icon: "shuffle",
                label: nil,
                isActive: engine.isShuffleEnabled,
                accent: .white
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                engine.toggleShuffle()
            }

            Spacer()

            // Reverb & Hybrid AI Stem Split Sheet
            utilityButton(
                icon: "sparkles.rectangle.stack.fill",
                label: "FX & AI",
                isActive: hasActiveFX,
                accent: .cyan
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showFXSheet = true
            }

            Spacer()

            // Repeat Mode (Off -> All -> One)
            utilityButton(
                icon: engine.repeatMode.iconName,
                label: nil,
                isActive: engine.repeatMode != .off,
                accent: .white
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                engine.cycleRepeatMode()
            }

            Spacer()

            // Up Next Queue
            utilityButton(
                icon: "list.bullet",
                label: engine.playbackQueue.isEmpty ? nil : "\(engine.playbackQueue.count)",
                isActive: showQueueSheet,
                accent: .white
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showQueueSheet = true
            }
        }
    }

    private func utilityButton(icon: String, label: String?, isActive: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 16.5, weight: .semibold))
                    if let label {
                        Text(label)
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                }
                .foregroundColor(isActive ? accent : .white.opacity(0.62))
                .padding(.horizontal, label != nil ? 11 : 10)
                .padding(.vertical, 7)
                .background(isActive ? accent.opacity(0.20) : Color.clear)
                .clipShape(Capsule())

                Circle()
                    .fill(isActive ? accent : Color.clear)
                    .frame(width: 4, height: 4)
            }
        }
    }

    private static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

private struct ScalePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

// MARK: - Player FX & Hybrid AI Sheet

private struct PlayerFXSheet: View {
    @ObservedObject var deck: DeckController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08).ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        // On-Device AI Audio Quality Enhancer (Smart Mastering)
                        VStack(spacing: 10) {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: deck.isAIEnhanceEnabled ? [.cyan, .purple] : [Color.white.opacity(0.12), Color.white.opacity(0.08)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 38, height: 38)
                                    Image(systemName: deck.isAIEnhanceEnabled ? "sparkles" : "waveform.path.badge.plus")
                                        .font(.system(size: 17, weight: .bold))
                                        .foregroundColor(.white)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("AI AUDIO ENHANCE")
                                        .font(.system(size: 11.5, weight: .black, design: .monospaced))
                                        .foregroundColor(deck.isAIEnhanceEnabled ? .cyan : .white)
                                    Text("Smart clarity, vocal presence, bass punch, wide stereo & limiter")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.gray)
                                        .lineLimit(2)
                                }

                                Spacer()

                                Toggle("", isOn: $deck.isAIEnhanceEnabled)
                                    .labelsHidden()
                                    .tint(.cyan)
                                    .onChange(of: deck.isAIEnhanceEnabled) { _ in
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    }
                            }

                            if deck.isAIEnhanceEnabled {
                                HStack(spacing: 8) {
                                    Text("STRENGTH")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.65))
                                    Slider(value: $deck.aiEnhanceAmount, in: 0.15...1.0)
                                        .tint(.cyan)
                                    Text("\(Int((deck.aiEnhanceAmount * 100).rounded()))%")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white)
                                        .frame(width: 36, alignment: .trailing)
                                }
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .padding(14)
                        .background(
                            deck.isAIEnhanceEnabled
                                ? Color.cyan.opacity(0.11)
                                : Color.white.opacity(0.05)
                        )
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(deck.isAIEnhanceEnabled ? Color.cyan.opacity(0.45) : Color.white.opacity(0.10), lineWidth: 1)
                        )
                        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: deck.isAIEnhanceEnabled)

                        // Reverb Preset Picker + Post-Fader Intensity Bar
                        VStack(spacing: 10) {
                            HStack {
                                Label("HALL REVERB", systemImage: "sparkles")
                                    .font(.system(size: 11, weight: .black, design: .monospaced))
                                    .foregroundColor(.purple)
                                Spacer()
                                Picker("Space", selection: $deck.reverbPreset) {
                                    ForEach(ReverbPresetOption.allCases) { option in
                                        Text(option.rawValue).tag(option)
                                    }
                                }
                                .pickerStyle(.menu)
                                .tint(.white)
                            }

                            FXIntensityBar(
                                title: "REVERB",
                                icon: "waveform.path.ecg",
                                accentStart: .purple,
                                accentEnd: .cyan,
                                value: $deck.reverbWetDry,
                                maxValue: DeckController.maxReverbWet,
                                isActive: deck.isReverbActive,
                                badgeText: deck.reverbPreset.rawValue,
                                subtitleText: "HPF 250Hz • Ducking",
                                onSetValue: { deck.setReverbLevel($0) }
                            )

                            FXIntensityBar(
                                title: "ECHO",
                                icon: "repeat",
                                accentStart: .cyan,
                                accentEnd: .blue,
                                value: $deck.echoWetDry,
                                maxValue: DeckController.maxEchoWet,
                                isActive: deck.isEchoActive,
                                badgeText: deck.echoDivision.rawValue,
                                subtitleText: "Post-Fader",
                                onSetValue: { deck.setEchoLevel($0) }
                            )
                        }
                        .padding(14)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )

                        // Hybrid Dual-AI Neural Mix (Voc FT + Inst HQ 3)
                        StemMixerView(deck: deck)
                            .padding(2)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("FX & AI Split")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                        .foregroundColor(.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Up Next Queue Sheet

private struct PlayerQueueSheet: View {
    @ObservedObject var engine: DJEngine
    @ObservedObject var libraryStore: TrackLibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08).ignoresSafeArea()

                if engine.playbackQueue.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 40))
                            .foregroundColor(.gray)
                        Text("Queue is Empty")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                        Text("Tap any song in Library to start an auto-playing queue.")
                            .font(.system(size: 13))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                    }
                } else {
                    List {
                        ForEach(Array(engine.playbackQueue.enumerated()), id: \.element.id) { index, item in
                            let isCurrent = (index == engine.currentQueueIndex)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                engine.playQueueItem(at: index)
                            } label: {
                                HStack(spacing: 12) {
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
                                            .font(.system(size: 14, weight: isCurrent ? .bold : .semibold))
                                            .foregroundColor(isCurrent ? .cyan : .white)
                                            .lineLimit(1)
                                        Text(item.artist)
                                            .font(.system(size: 12))
                                            .foregroundColor(.gray)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: engine.deckA.isPlaying ? "waveform" : "pause.fill")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(.cyan)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .listRowBackground(isCurrent ? Color.cyan.opacity(0.12) : Color(white: 0.11))
                        }
                        .onDelete { offsets in
                            for idx in offsets.sorted(by: >) {
                                engine.removeQueueItem(at: idx)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                        .foregroundColor(.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Shared Add To Playlist Sheet

struct AddToPlaylistSheet: View {
    let track: LibraryTrackItem
    @ObservedObject var libraryStore: TrackLibraryStore
    let onCreateNew: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08).ignoresSafeArea()

                List {
                    Section {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onCreateNew()
                            }
                        } label: {
                            Label("New Playlist", systemImage: "plus.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.cyan)
                        }
                        .listRowBackground(Color(white: 0.12))
                    }

                    if !libraryStore.playlists.isEmpty {
                        Section("MY PLAYLISTS") {
                            ForEach(libraryStore.playlists) { playlist in
                                let contains = playlist.trackKeys.contains(track.id)
                                Button {
                                    if contains {
                                        libraryStore.removeTrack(track.id, from: playlist.id)
                                    } else {
                                        libraryStore.addTrack(track.id, to: playlist.id)
                                    }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    HStack {
                                        Image(systemName: "music.note.list")
                                            .foregroundColor(contains ? .green : .gray)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(playlist.name)
                                                .foregroundColor(.white)
                                                .font(.system(size: 15, weight: .medium))
                                            Text("\(playlist.trackKeys.count) songs")
                                                .foregroundColor(.gray)
                                                .font(.system(size: 11))
                                        }
                                        Spacer()
                                        if contains {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundColor(.green)
                                        }
                                    }
                                }
                                .listRowBackground(Color(white: 0.12))
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
