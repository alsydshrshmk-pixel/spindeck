import SwiftUI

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

    var body: some View {
        VStack(spacing: 10) {
            // Track Header: Title, BPM, Direct Files Button & Library Button
            HStack(spacing: 8) {
                Circle()
                    .fill(deck.id.accentColor)
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if deck.isLoading {
                            ProgressView()
                                .scaleEffect(0.7)
                                .tint(deck.id.accentColor)
                        }
                        Text(deck.isLoading ? "Loading audio..." : (deck.track?.title ?? "No Track Loaded"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(formatTime(deck.currentTime) + " / " + formatTime(deck.duration))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.gray)
                        Text(String(format: "%.1f BPM", deck.effectiveBPM))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(deck.id.accentColor)
                    }
                }

                Spacer()

                // Direct native UIDocumentPicker button (all file types selectable)
                Button {
                    onImportAudio()
                } label: {
                    Label("Files", systemImage: "folder.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(deck.id.accentColor.opacity(0.22))
                        .foregroundColor(deck.id.accentColor)
                        .clipShape(Capsule())
                }
                .disabled(deck.isLoading)

                // Library Sheet (Saved Tracks, Music App, Demo Grooves)
                Button {
                    onOpenLibrary()
                } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(6)
                        .background(Color.white.opacity(0.12))
                        .foregroundColor(.white)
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
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.14))
                    .cornerRadius(6)
            }

            // Interactive Waveform
            WaveformView(deck: deck)

            // Jog Wheel + Tempo Slider
            HStack(spacing: 12) {
                JogWheelView(deck: deck)
                    .frame(maxHeight: 150)

                VStack(spacing: 6) {
                    Text("TEMPO")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.gray)

                    Text(String(format: "%+.1f%%", (deck.playbackRate - 1.0) * 100.0))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)

                    Slider(value: $deck.playbackRate, in: 0.80...1.20)
                        .tint(deck.id.accentColor)

                    HStack(spacing: 6) {
                        Button("RESET") {
                            deck.playbackRate = 1.0
                        }
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.1))
                        .foregroundColor(.white)
                        .cornerRadius(4)

                        Button(deck.isKeyLockEnabled ? "KEY ON" : "KEY OFF") {
                            deck.isKeyLockEnabled.toggle()
                        }
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(deck.isKeyLockEnabled ? deck.id.accentColor.opacity(0.3) : Color.white.opacity(0.1))
                        .foregroundColor(deck.isKeyLockEnabled ? deck.id.accentColor : .gray)
                        .cornerRadius(4)
                    }
                }
                .frame(width: 115)
            }

            // Transport Controls: CUE, PLAY/PAUSE, SYNC, FX/EQ Drawer
            HStack(spacing: 8) {
                Button {
                    deck.cueReturn()
                } label: {
                    Text("CUE")
                        .font(.system(size: 12, weight: .heavy))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.orange.opacity(0.22))
                        .foregroundColor(.orange)
                        .cornerRadius(8)
                }

                Button {
                    deck.togglePlay()
                } label: {
                    Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(deck.isPlaying ? deck.id.accentColor : Color.green.opacity(0.85))
                        .foregroundColor(.black)
                        .cornerRadius(8)
                }
                .disabled(!deck.hasPlayableAudio || deck.isLoading)

                Button {
                    onSync()
                } label: {
                    Text("SYNC")
                        .font(.system(size: 12, weight: .heavy))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(deck.id.accentColor.opacity(0.2))
                        .foregroundColor(deck.id.accentColor)
                        .cornerRadius(8)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if deck.hasActiveFX {
                            Circle()
                                .fill(Color.purple)
                                .frame(width: 6, height: 6)
                        }
                        Text("FX/EQ")
                            .font(.system(size: 11, weight: .heavy))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(showDrawer || deck.hasActiveFX ? Color.purple.opacity(0.45) : Color.white.opacity(0.1))
                    .foregroundColor(.white)
                    .cornerRadius(8)
                }
            }

            // Hot Cues & Auto-Loop Row
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { idx in
                    let isSet = deck.hotCues[idx] != nil
                    Button {
                        deck.triggerHotCue(index: idx)
                    } label: {
                        Text("C\(idx + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(isSet ? Color.yellow.opacity(0.28) : Color.white.opacity(0.08))
                            .foregroundColor(isSet ? .yellow : .gray)
                            .cornerRadius(6)
                    }
                    .contextMenu {
                        Button("Clear Cue \(idx + 1)", role: .destructive) {
                            deck.clearHotCue(index: idx)
                        }
                    }
                }

                Divider().frame(height: 22)

                ForEach([2.0, 4.0], id: \.self) { beats in
                    let active = deck.isLoopActive && deck.loopBeats == beats
                    Button {
                        deck.toggleLoop(beats: beats)
                    } label: {
                        Text("\(Int(beats))B")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? Color.green.opacity(0.35) : Color.white.opacity(0.08))
                            .foregroundColor(active ? .green : .white)
                            .cornerRadius(6)
                    }
                }
            }

            // Instant djay-style FX Pads Row (Always 1-tap accessible)
            HStack(spacing: 6) {
                Button {
                    deck.toggleReverbPad()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("REVERB")
                            .font(.system(size: 10, weight: .heavy))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(deck.isReverbActive ? Color.purple.opacity(0.75) : Color.white.opacity(0.08))
                    .foregroundColor(deck.isReverbActive ? .white : .purple)
                    .cornerRadius(7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(deck.isReverbActive ? Color.purple : Color.clear, lineWidth: 1)
                    )
                }

                Button {
                    deck.toggleEchoPad()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10))
                        Text("ECHO")
                            .font(.system(size: 10, weight: .heavy))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(deck.isEchoActive ? Color.orange.opacity(0.75) : Color.white.opacity(0.08))
                    .foregroundColor(deck.isEchoActive ? .black : .orange)
                    .cornerRadius(7)
                }

                Button {
                    deck.toggleWashFX()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wind")
                            .font(.system(size: 10))
                        Text("WASH")
                            .font(.system(size: 10, weight: .heavy))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(deck.isWashActive ? Color.pink.opacity(0.8) : Color.white.opacity(0.08))
                    .foregroundColor(deck.isWashActive ? .white : .pink)
                    .cornerRadius(7)
                }

                Button {
                    deck.resetAllFX()
                } label: {
                    Text("CLR")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.gray)
                        .cornerRadius(7)
                }
            }

            // Always-visible Reverb Intensity Bar (Light -> Heavy)
            VStack(spacing: 5) {
                FXIntensityBar(
                    title: "REVERB",
                    icon: "sparkles",
                    accentStart: Color.purple,
                    accentEnd: Color.pink,
                    value: $deck.reverbWetDry,
                    isActive: deck.isReverbActive,
                    badgeText: nil,
                    onSetValue: { level in
                        deck.setReverbLevel(level)
                    },
                    presetMenu: AnyView(
                        Menu {
                            ForEach(ReverbPresetOption.allCases) { preset in
                                Button {
                                    deck.reverbPreset = preset
                                    if !deck.isReverbActive {
                                        deck.setReverbLevel(max(deck.reverbWetDry, 0.45))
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
                            .background(Color.purple.opacity(0.28))
                            .foregroundColor(.white)
                            .cornerRadius(4)
                        }
                    )
                )

                // Quick 1-tap Reverb level presets
                HStack(spacing: 5) {
                    ForEach([
                        ("OFF", Float(0.0)),
                        ("LIGHT", Float(0.25)),
                        ("MED", Float(0.55)),
                        ("HEAVY", Float(0.85)),
                        ("MAX", Float(1.0))
                    ], id: \.0) { label, level in
                        let current = deck.isReverbActive ? deck.reverbWetDry : 0.0
                        let isSelected = (level == 0 && current < 0.02)
                            || (level > 0 && abs(current - level) < 0.12)
                        Button {
                            deck.setReverbLevel(level)
                        } label: {
                            Text(label)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(isSelected ? Color.purple.opacity(0.65) : Color.white.opacity(0.06))
                                .foregroundColor(isSelected ? .white : .gray)
                                .cornerRadius(5)
                        }
                    }
                }
            }

            // Show Echo Intensity Bar directly on the deck whenever Echo is active
            if deck.isEchoActive {
                FXIntensityBar(
                    title: "ECHO",
                    icon: "dot.radiowaves.left.and.right",
                    accentStart: Color.orange,
                    accentEnd: Color.yellow,
                    value: $deck.echoWetDry,
                    isActive: deck.isEchoActive,
                    badgeText: deck.echoDivision.rawValue,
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
                .background(Color.black.opacity(0.5))
                .cornerRadius(10)
            }
        }
        .padding(12)
        .background(Color(white: 0.11))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(deck.id.accentColor.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - FX Rack (Reverb + Echo + Filter)

    private var fxRackView: some View {
        VStack(spacing: 10) {
            // REVERB Section
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("REVERB", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(.purple)

                    Spacer()

                    Text("\(Int((deck.isReverbActive ? deck.reverbWetDry : 0) * 100))%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)

                    Button(deck.isReverbActive ? "ON" : "OFF") {
                        deck.toggleReverbPad()
                    }
                    .font(.system(size: 9, weight: .black))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(deck.isReverbActive ? Color.purple : Color.white.opacity(0.12))
                    .foregroundColor(.white)
                    .cornerRadius(4)
                }

                // 6 Reverb Preset Chips (Room, Plate, Chamber, Hall, Cathedral, Arena)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 5)], spacing: 5) {
                    ForEach(ReverbPresetOption.allCases) { preset in
                        let selected = deck.reverbPreset == preset
                        Button {
                            deck.reverbPreset = preset
                            if !deck.isReverbActive {
                                deck.reverbWetDry = max(deck.reverbWetDry, 0.42)
                                deck.isReverbActive = true
                            }
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(selected ? Color.purple.opacity(0.65) : Color.white.opacity(0.08))
                                .foregroundColor(selected ? .white : .gray)
                                .cornerRadius(6)
                        }
                    }
                }

                Slider(value: $deck.reverbWetDry, in: 0...1)
                    .tint(.purple)
            }
            .padding(8)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)

            // ECHO Section (BPM-Synced)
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
                    Text("MIX")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 28, alignment: .leading)
                    Slider(value: $deck.echoWetDry, in: 0...1)
                        .tint(.orange)
                }

                HStack(spacing: 8) {
                    Text("FDBK")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                        .frame(width: 28, alignment: .leading)
                    Slider(value: $deck.echoFeedback, in: 0...0.9)
                        .tint(.yellow)
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)

            // FILTER Section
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

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
