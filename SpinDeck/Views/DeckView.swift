import SwiftUI

struct DeckView: View {
    @ObservedObject var deck: DeckController
    let onImportAudio: () -> Void
    let onSync: () -> Void

    @State private var showEQDrawer = false

    var body: some View {
        VStack(spacing: 10) {
            // Track Header & Load Menu
            HStack(spacing: 8) {
                Circle()
                    .fill(deck.id.accentColor)
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 1) {
                    Text(deck.track?.title ?? "No Track Loaded")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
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

                Menu {
                    Button {
                        onImportAudio()
                    } label: {
                        Label("Load Audio File (Files)", systemImage: "folder")
                    }

                    Divider()

                    ForEach(DemoTrackPreset.allCases) { preset in
                        Button {
                            deck.loadDemoTrack(preset)
                        } label: {
                            Label(preset.rawValue, systemImage: "waveform")
                        }
                    }
                } label: {
                    Label("Load", systemImage: "plus.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(deck.id.accentColor.opacity(0.2))
                        .foregroundColor(deck.id.accentColor)
                        .clipShape(Capsule())
                }
            }

            // Interactive Waveform
            WaveformView(deck: deck)

            // Jog Wheel + Tempo Slider
            HStack(spacing: 12) {
                JogWheelView(deck: deck)
                    .frame(maxHeight: 155)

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

            // Transport Controls: CUE, PLAY/PAUSE, SYNC, EQ/FX toggle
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
                        showEQDrawer.toggle()
                    }
                } label: {
                    Label("EQ/FX", systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(showEQDrawer ? Color.purple.opacity(0.45) : Color.white.opacity(0.1))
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

            // Expandable EQ & FX Drawer
            if showEQDrawer {
                VStack(spacing: 8) {
                    eqRow(title: "HIGH", value: $deck.eqHigh, range: -12...12, color: deck.id.accentColor)
                    eqRow(title: "MID", value: $deck.eqMid, range: -12...12, color: deck.id.accentColor)
                    eqRow(title: "LOW", value: $deck.eqLow, range: -12...12, color: deck.id.accentColor)
                    eqRow(title: "FILTER", value: $deck.filterValue, range: -1...1, color: .purple)
                    eqRow(title: "ECHO", value: $deck.echoWetDry, range: 0...1, color: .orange)
                }
                .padding(10)
                .background(Color.black.opacity(0.45))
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

    private func eqRow(title: String, value: Binding<Float>, range: ClosedRange<Float>, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .frame(width: 44, alignment: .leading)
            Slider(value: value, in: range)
                .tint(color)
            Button("0") {
                value.wrappedValue = 0
            }
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.1))
            .cornerRadius(4)
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
