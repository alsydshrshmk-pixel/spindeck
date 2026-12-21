# SpinDeck DJ (iOS)

A native SwiftUI + AVFoundation dual-deck DJ mixing app inspired by **djay**.

## Features
- **Dual Decks (Deck A & Deck B)** with real-time `AVAudioEngine` playback.
- **Built-in Demo Grooves** (Midnight House, Neon Techno, Sunset Bassline) so you can mix immediately, plus **Files App Import** (MP3, M4A, WAV, AIFF).
- **Interactive Vinyl Jog Wheels**: Rotating platters with touch drag-to-scratch/nudge.
- **Interactive Waveforms**: Tap or drag to scrub, with live playhead and yellow Hot Cue markers.
- **Equal-Power Crossfader & Channel Volumes** + Master Volume.
- **3-Band EQ (High, Mid, Low) + Sweeping LPF/HPF Filter + Echo FX** per deck.
- **Tempo Slider, Key Lock, BPM Sync, 4 Hot Cues, and 2-Beat / 4-Beat Auto-Loops**.

## How to Get the `.ipa` via GitHub Actions
1. Create a new GitHub repository and push the contents of this `SpinDeck/` folder to `main`.
2. Go to the **Actions** tab in your GitHub repository.
3. The **Build Unsigned iOS IPA** workflow will run automatically (or click **Run workflow**).
4. Once finished, download **SpinDeck-IPA** (`SpinDeck.ipa`) from the **Artifacts** section.
5. Sideload `SpinDeck.ipa` onto your iPhone/iPad using **AltStore**, **Sideloadly**, or **SideStore** (or sign it with your Apple Developer certificate).
