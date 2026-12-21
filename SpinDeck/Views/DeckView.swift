import SwiftUI
import UIKit

struct DeckView: View {
    @ObservedObject var deck: DeckController
    let onImportAudio: () -> Void
    let onOpenLibrary: () -> Void
    let onSync: () -> Void

    enum DrawerTab: String, CaseIterable {
        case fx = "FX"
        case eq = "EQ"
    }

    @State private var showDrawer = false
    @State private var selectedTab: DrawerTab = .fx

    private var reverbFilterSummary: String {
        let low = Int(deck.reverbLowCutHz.rounded())
        let highK = deck.reverbHighCutHz / 1000.0
        return String(format: "HP %d • LP %.1fk", low, highK)
    }

    var body: some View {
        VStack(spacing: 10) {
            // Track Header: Cover Art / Badge, Title, Artist, BPM badge, Direct Files & Library buttons
            HStack(spacing: 9) {
                if let artPath = deck.track?.artworkPath, let artImg = UIImage(contentsOfFile: artPath) {
                    Image(uiImage: artImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(deck.id.accentColor.opacity(deck.isPlaying ? 0.9 : 0.45), lineWidth: 1.2)
                        )
                        .shadow(color: deck.isPlaying ? deck.id.accentColor.opacity(0.5) : .clear, radius: 5)
                } else {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [deck.id.accentColor, deck.id.secondaryColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 30, height: 30)
                            .shadow(color: deck.isPlaying ? deck.id.accentColor.opacity(0.6) : .clear, radius: 5)
                        Circle()
                            .fill(Color.black.opacity(0.75))
                            .frame(width: 11, height: 11)
                        Text(deck.id.rawValue)
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .foregroundColor(.white)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if deck.isLoading {
                            ProgressView()
                                .scaleEffect(0.7)
                                .tint(deck.id.accentColor)
                        }
                        Text(deck.isLoading ? "Loading audio..." : (deck.track?.title ?? "No Track Loaded"))
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        if let artist = deck.track?.artist, !artist.isEmpty, artist != "SpinDeck Audio" {
                            Text(artist)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.white.opacity(0.65))
                                .lineLimit(1)
                            Text("•")
                                .font(.system(size: 9))
                                .foregroundColor(.white.opacity(0.35))
                        }
                        Text(formatTime(deck.currentTime) + "/" + formatTime(deck.duration))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.white.opacity(0.55))
                        Text(String(format: "%.0f BPM", deck.effectiveBPM))
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(deck.id.accentColor.opacity(0.18))
                            .foregroundColor(deck.id.accentColor)
                            .cornerRadius(4)
                    }
                }

                Spacer()

                // Direct native UIDocumentPicker button (all file types selectable)
                Button {
                    lightHaptic()
                    onImportAudio()
                } label: {
                    Label("Files", systemImage: "folder.fill")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(deck.id.accentColor.opacity(0.20))
                        .foregroundColor(deck.id.accentColor)
                        .overlay(
                            Capsule().stroke(deck.id.accentColor.opacity(0.45), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                }
                .disabled(deck.isLoading)

                // Library Sheet (Saved Tracks, Music App, Demo Grooves)
                Button {
                    lightHaptic()
                    onOpenLibrary()
                } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 12, weight: .bold))
                        .padding(6.5)
                        .background(Color.white.opacity(0.10))
                        .foregroundColor(.white)
                        .overlay(
                            Circle().stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .clipShape(Circle())
                }
                .disabled(deck.isLoading)
            }

            if let loadError = deck.loadError {
                Text(loadError)
                    .font(.system(size: 10))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.14))
                    .cornerRadius(7)
            }

            // Interactive Dual-Sided Waveform
            WaveformView(deck: deck)

            // Jog Wheel + Tempo Pitch Fader
            HStack(spacing: 12) {
                JogWheelView(deck: deck)
                    .frame(maxHeight: 152)

                VStack(spacing: 7) {
                    Text("TEMPO")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .tracking(1.0)
                        .foregroundColor(.white.opacity(0.5))

                    Text(String(format: "%+.1f%%", (deck.playbackRate - 1.0) * 100.0))
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .foregroundColor(abs(deck.playbackRate - 1.0) > 0.005 ? deck.id.accentColor : .white)

                    Slider(value: $deck.playbackRate, in: 0.80...1.20)
                        .tint(deck.id.accentColor)

                    HStack(spacing: 4) {
                        Button("-4B") {
                            lightHaptic()
                            let step = (60.0 / max(40.0, deck.track?.bpm ?? 120.0)) * 4.0
                            deck.seek(to: deck.currentTime - step)
                        }
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white)
                        .cornerRadius(5)

                        Button("0%") {
                            lightHaptic()
                            deck.playbackRate = 1.0
                        }
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(deck.id.accentColor.opacity(0.24))
                        .foregroundColor(deck.id.accentColor)
                        .cornerRadius(5)

                        Button("+4B") {
                            lightHaptic()
                            let step = (60.0 / max(40.0, deck.track?.bpm ?? 120.0)) * 4.0
                            deck.seek(to: deck.currentTime + step)
                        }
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white)
                        .cornerRadius(5)
                    }
                }
                .frame(width: 122)
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
                .background(Color.black.opacity(0.32))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.07), lineWidth: 1)
                )
            }

            // Transport Controls: CUE, PLAY/PAUSE, SYNC, FX/EQ Drawer
            HStack(spacing: 8) {
                Button {
                    lightHaptic()
                    deck.cueReturn()
                } label: {
                    Text("CUE")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.orange.opacity(0.20))
                        .foregroundColor(.orange)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
                        )
                        .cornerRadius(9)
                }

                Button {
                    mediumHaptic()
                    deck.togglePlay()
                } label: {
                    Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .black))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            deck.isPlaying
                                ? LinearGradient(colors: [deck.id.accentColor, deck.id.secondaryColor], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [Color(red: 0.16, green: 0.85, blue: 0.45), Color(red: 0.08, green: 0.68, blue: 0.35)], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(.black)
                        .cornerRadius(9)
                        .shadow(color: deck.isPlaying ? deck.id.accentColor.opacity(0.45) : Color.green.opacity(0.25), radius: 6)
                }
                .disabled(!deck.hasPlayableAudio || deck.isLoading)

                Button {
                    lightHaptic()
                    onSync()
                } label: {
                    Text("SYNC")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(deck.id.accentColor.opacity(0.18))
                        .foregroundColor(deck.id.accentColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(deck.id.accentColor.opacity(0.42), lineWidth: 1)
                        )
                        .cornerRadius(9)
                }

                Button {
                    lightHaptic()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if deck.hasActiveFX {
                            Circle()
                                .fill(Color.pink)
                                .frame(width: 6, height: 6)
                        }
                        Text("FX/EQ")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(showDrawer || deck.hasActiveFX ? Color.purple.opacity(0.40) : Color.white.opacity(0.08))
                    .foregroundColor(.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(showDrawer || deck.hasActiveFX ? Color.purple.opacity(0.7) : Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .cornerRadius(9)
                }
            }

            // Hot Cues & Auto-Loop Row
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { idx in
                    let isSet = deck.hotCues[idx] != nil
                    Button {
                        lightHaptic()
                        deck.triggerHotCue(index: idx)
                    } label: {
                        Text("C\(idx + 1)")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(isSet ? Color.yellow.opacity(0.24) : Color.white.opacity(0.06))
                            .foregroundColor(isSet ? .yellow : .gray)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(isSet ? Color.yellow.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                            .cornerRadius(7)
                    }
                    .contextMenu {
                        Button("Clear Cue \(idx + 1)", role: .destructive) {
                            deck.clearHotCue(index: idx)
                        }
                    }
                }

                Divider().frame(height: 22).background(Color.white.opacity(0.12))

                ForEach([2.0, 4.0], id: \.self) { beats in
                    let active = deck.isLoopActive && deck.loopBeats == beats
                    Button {
                        lightHaptic()
                        deck.toggleLoop(beats: beats)
                    } label: {
                        Text("\(Int(beats))B")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(active ? Color.green.opacity(0.32) : Color.white.opacity(0.06))
                            .foregroundColor(active ? .green : .white.opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(active ? Color.green.opacity(0.65) : Color.clear, lineWidth: 1)
                            )
                            .cornerRadius(7)
                    }
                }
            }

            // AI / Live Vocal & Music Separation (Neural Mix)
            StemMixerView(deck: deck)

            // Instant djay-style Post-Fader FX Pads Row
            HStack(spacing: 6) {
                Button {
                    lightHaptic()
                    deck.toggleReverbPad()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("REVERB")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .background(deck.isReverbActive ? Color.purple.opacity(0.75) : Color.white.opacity(0.07))
                    .foregroundColor(deck.isReverbActive ? .white : Color(red: 0.78, green: 0.56, blue: 1.0))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(deck.isReverbActive ? Color.pink.opacity(0.8) : Color.purple.opacity(0.28), lineWidth: 1)
                    )
                    .cornerRadius(8)
                }

                Button {
                    lightHaptic()
                    deck.toggleEchoPad()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10))
                        Text("ECHO")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .background(deck.isEchoActive ? Color.orange.opacity(0.82) : Color.white.opacity(0.07))
                    .foregroundColor(deck.isEchoActive ? .black : .orange)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(deck.isEchoActive ? Color.yellow.opacity(0.8) : Color.orange.opacity(0.28), lineWidth: 1)
                    )
                    .cornerRadius(8)
                }

                Button {
                    mediumHaptic()
                    deck.toggleWashFX()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wind")
                            .font(.system(size: 10))
                        Text("WASH")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .background(deck.isWashActive ? Color.pink.opacity(0.85) : Color.white.opacity(0.07))
                    .foregroundColor(deck.isWashActive ? .white : .pink)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(deck.isWashActive ? Color.white.opacity(0.55) : Color.pink.opacity(0.28), lineWidth: 1)
                    )
                    .cornerRadius(8)
                }

                Button {
                    lightHaptic()
                    deck.resetAllFX()
                } label: {
                    Text("CLR")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7.5)
                        .background(Color.white.opacity(0.06))
                        .foregroundColor(.gray)
                        .cornerRadius(8)
                }
            }

            // Always-visible Post-Fader Reverb Intensity Bar (0% -> 70% cap so mix stays clean!)
            VStack(spacing: 5) {
                FXIntensityBar(
                    title: "REVERB",
                    icon: "sparkles",
                    accentStart: Color.purple,
                    accentEnd: Color.pink,
                    value: $deck.reverbWetDry,
                    maxValue: DeckController.maxReverbWet,
                    isActive: deck.isReverbActive,
                    badgeText: nil,
                    subtitleText: reverbFilterSummary,
                    onSetValue: { level in
                        deck.setReverbLevel(level)
                    },
                    presetMenu: AnyView(
                        Menu {
                            ForEach(ReverbPresetOption.allCases) { preset in
                                Button {
                                    deck.reverbPreset = preset
                                    if !deck.isReverbActive {
                                        deck.setReverbLevel(max(deck.reverbWetDry, 0.38))
                                    }
                                } label: {
                                    Label(
                                        preset.rawValue,
                                        systemImage: deck.reverbPreset == preset ? "checkmark" : preset.iconName
                                    )
                                }
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Text(deck.reverbPreset.rawValue)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 7, weight: .bold))
                            }
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.32))
                            .foregroundColor(.white)
                            .cornerRadius(4)
                        }
                    )
                )

                // Quick 1-tap Reverb levels within the clean 0%–70% musical range
                HStack(spacing: 5) {
                    ForEach([
                        ("OFF", Float(0.0)),
                        ("18%", Float(0.18)),
                        ("38%", Float(0.38)),
                        ("56%", Float(0.56)),
                        ("70%", Float(0.70))
                    ], id: \.0) { label, level in
                        let current = deck.isReverbActive ? deck.reverbWetDry : 0.0
                        let isSelected = (level == 0 && current < 0.015)
                            || (level > 0 && abs(current - level) < 0.08)
                        Button {
                            lightHaptic()
                            deck.setReverbLevel(level)
                        } label: {
                            Text(label)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(isSelected ? Color.purple.opacity(0.68) : Color.white.opacity(0.055))
                                .foregroundColor(isSelected ? .white : .gray)
                                .cornerRadius(5)
                        }
                    }
                }
            }

            // Show Post-Fader Echo Intensity Bar whenever Echo is active
            if deck.isEchoActive {
                FXIntensityBar(
                    title: "ECHO",
                    icon: "dot.radiowaves.left.and.right",
                    accentStart: Color.orange,
                    accentEnd: Color.yellow,
                    value: $deck.echoWetDry,
                    maxValue: DeckController.maxEchoWet,
                    isActive: deck.isEchoActive,
                    badgeText: deck.echoDivision.rawValue,
                    subtitleText: "POST-FADER",
                    onSetValue: { level in
                        deck.setEchoLevel(level)
                    }
                )
            }

            // Expandable Tabbed FX & EQ Rack
            if showDrawer {
                VStack(spacing: 10) {
                    Picker("Section", selection: $selectedTab) {
                        ForEach(DrawerTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    if selectedTab == .fx {
                        fxRackView
                    } else {
                        eqRackView
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.55))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
            }
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.085, green: 0.095, blue: 0.135),
                    Color(red: 0.045, green: 0.052, blue: 0.080)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(
                    deck.isPlaying ? deck.id.accentColor.opacity(0.60) : deck.id.accentColor.opacity(0.22),
                    lineWidth: deck.isPlaying ? 1.4 : 1.0
                )
        )
        .shadow(color: deck.isPlaying ? deck.id.accentColor.opacity(0.14) : .clear, radius: 10)
    }

    // MARK: - FX Rack (Post-Fader Reverb Wet EQ + Echo + Filter)

    private var fxRackView: some View {
        VStack(spacing: 10) {
            // REVERB Wet-Path Tuning
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("REVERB SPACE", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(.purple)

                    Spacer()

                    Text("MOD + ER • WET ONLY")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 5)], spacing: 5) {
                    ForEach(ReverbPresetOption.allCases) { preset in
                        let selected = deck.reverbPreset == preset
                        Button {
                            deck.reverbPreset = preset
                            if !deck.isReverbActive {
                                deck.setReverbLevel(max(deck.reverbWetDry, 0.38))
                            }
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(selected ? Color.purple.opacity(0.68) : Color.white.opacity(0.08))
                                .foregroundColor(selected ? .white : .gray)
                                .cornerRadius(6)
                        }
                    }
                }

                // Wet-Path-Only HPF (~250 Hz default)
                HStack(spacing: 8) {
                    Text("LOW-CUT")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 50, alignment: .leading)
                    Slider(value: $deck.reverbLowCutHz, in: 120...600)
                        .tint(.purple)
                    Text("\(Int(deck.reverbLowCutHz.rounded()))Hz")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(width: 40, alignment: .trailing)
                }

                // Wet-Path-Only LPF (~7–9 kHz sweet spot)
                HStack(spacing: 8) {
                    Text("HI-CUT")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 50, alignment: .leading)
                    Slider(value: $deck.reverbHighCutHz, in: 4000...12000)
                        .tint(.pink)
                    Text(String(format: "%.1fkHz", deck.reverbHighCutHz / 1000.0))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(width: 40, alignment: .trailing)
                }

                // Soft Sidechain Ducking (keeps kick/vocal punchy while reverb blooms in the gaps)
                HStack(spacing: 8) {
                    Text("DUCKING")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 50, alignment: .leading)
                    Slider(value: $deck.reverbDuckAmount, in: 0...1)
                        .tint(.cyan)
                    Text("\(Int((deck.reverbDuckAmount * 100).rounded()))%")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)

            // ECHO Section (Post-Fader, BPM-Synced)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("ECHO (SYNC)", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(.orange)

                    Spacer()

                    Text("\(Int((deck.isEchoActive ? deck.echoWetDry : 0) * 100))%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)

                    Button(deck.isEchoActive ? "ON" : "OFF") {
                        deck.toggleEchoPad()
                    }
                    .font(.system(size: 9, weight: .black))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(deck.isEchoActive ? Color.orange : Color.white.opacity(0.12))
                    .foregroundColor(deck.isEchoActive ? .black : .white)
                    .cornerRadius(4)
                }

                HStack(spacing: 5) {
                    ForEach(EchoBeatDivision.allCases) { div in
                        let selected = deck.echoDivision == div
                        Button {
                            deck.echoDivision = div
                        } label: {
                            Text(div.rawValue)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(selected ? Color.orange.opacity(0.75) : Color.white.opacity(0.08))
                                .foregroundColor(selected ? .black : .gray)
                                .cornerRadius(5)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("SEND")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 34, alignment: .leading)
                    Slider(value: $deck.echoWetDry, in: 0...DeckController.maxEchoWet)
                        .tint(.orange)
                }

                HStack(spacing: 8) {
                    Text("FDBK")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 34, alignment: .leading)
                    Slider(value: $deck.echoFeedback, in: 0...0.85)
                        .tint(.yellow)
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)

            // Channel FILTER Section (Pre-fader, affects dry+send)
            HStack(spacing: 8) {
                Text("LPF")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(deck.filterValue < -0.03 ? .cyan : .gray)
                Slider(value: $deck.filterValue, in: -1...1)
                    .tint(.cyan)
                Text("HPF")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(deck.filterValue > 0.03 ? .pink : .gray)
                Button("0") {
                    deck.filterValue = 0
                }
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.1))
                .foregroundColor(.white)
                .cornerRadius(4)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - 3-Band EQ Rack with Kill Buttons

    private var eqRackView: some View {
        VStack(spacing: 8) {
            eqRow(
                title: "HIGH",
                value: $deck.eqHigh,
                isKill: $deck.isHighKill,
                color: deck.id.accentColor
            )
            eqRow(
                title: "MID",
                value: $deck.eqMid,
                isKill: $deck.isMidKill,
                color: deck.id.accentColor
            )
            eqRow(
                title: "LOW",
                value: $deck.eqLow,
                isKill: $deck.isLowKill,
                color: deck.id.accentColor
            )
        }
    }

    private func eqRow(title: String, value: Binding<Float>, isKill: Binding<Bool>, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .frame(width: 36, alignment: .leading)

            Button("K") {
                lightHaptic()
                isKill.wrappedValue.toggle()
            }
            .font(.system(size: 9, weight: .black))
            .frame(width: 22, height: 22)
            .background(isKill.wrappedValue ? Color.red : Color.white.opacity(0.1))
            .foregroundColor(isKill.wrappedValue ? .white : .gray)
            .cornerRadius(4)

            Slider(value: value, in: -12...12)
                .tint(color)
                .opacity(isKill.wrappedValue ? 0.35 : 1.0)

            Text(String(format: "%+.0f", value.wrappedValue))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.white)
                .frame(width: 26, alignment: .trailing)

            Button("0") {
                value.wrappedValue = 0
                isKill.wrappedValue = false
            }
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.1))
            .foregroundColor(.white)
            .cornerRadius(4)
        }
    }

    private func lightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func mediumHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
