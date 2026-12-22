// SpinDeck Desktop Web Audio Engine
// Provides a standalone Music Player channel + Dual-Deck DJ engine (Deck A & Deck B)
// with 3-Band EQ, DJ Filter, Post-Fader Stereo Hall Reverb (250Hz HPF + 8kHz LPF wet path),
// AI Enhance (StereoMasterEnhancer), Live Vocal/Instrumental Stem Isolation, and VU Analyser.

function createHallImpulseResponse(ctx, duration = 3.2, decay = 2.6) {
  const sampleRate = ctx.sampleRate;
  const length = Math.floor(sampleRate * duration);
  const impulse = ctx.createBuffer(2, length, sampleRate);
  for (let ch = 0; ch < 2; ch++) {
    const data = impulse.getChannelData(ch);
    let lp = 0;
    for (let i = 0; i < length; i++) {
      const t = i / length;
      // Soft attack envelope for natural hall bloom
      const attack = Math.min(1, i / (sampleRate * 0.035));
      const env = attack * Math.pow(1 - t, decay);
      const white = Math.random() * 2 - 1;
      // Gentle smoothing so the reverb tail sounds silky like djay Hall Reverb
      lp = lp * 0.72 + white * 0.28;
      data[i] = lp * env;
    }
  }
  return impulse;
}

class AudioDeckChannel {
  constructor(ctx, destination, id, hallBuffer) {
    this.ctx = ctx;
    this.id = id;
    this.audio = new Audio();
    this.audio.crossOrigin = 'anonymous';
    this.audio.preload = 'metadata';

    this.source = ctx.createMediaElementSource(this.audio);

    // Stem isolation nodes (Normal / Vocals / Instrumental)
    this.stemMode = 'normal';
    this.splitter = ctx.createChannelSplitter(2);
    this.merger = ctx.createChannelMerger(2);
    this.stemNormalGain = ctx.createGain();
    this.stemVocalGain = ctx.createGain();
    this.stemInstGain = ctx.createGain();

    // Vocal focus: center bandpass + gentle low/high cut
    this.vocalHp = ctx.createBiquadFilter();
    this.vocalHp.type = 'highpass';
    this.vocalHp.frequency.value = 190;
    this.vocalLp = ctx.createBiquadFilter();
    this.vocalLp.type = 'lowpass';
    this.vocalLp.frequency.value = 4600;
    this.vocalPresence = ctx.createBiquadFilter();
    this.vocalPresence.type = 'peaking';
    this.vocalPresence.frequency.value = 2200;
    this.vocalPresence.Q.value = 0.8;
    this.vocalPresence.gain.value = 5.5;

    // Instrumental focus: real-time mid/side phase cancellation + bass retention
    this.instInvertR = ctx.createGain();
    this.instInvertR.gain.value = -1;
    this.instSideL = ctx.createGain();
    this.instSideL.gain.value = 0.9;
    this.instSideR = ctx.createGain();
    this.instSideR.gain.value = -0.9;
    this.instBassLp = ctx.createBiquadFilter();
    this.instBassLp.type = 'lowpass';
    this.instBassLp.frequency.value = 190;
    this.instBassGain = ctx.createGain();
    this.instBassGain.gain.value = 0.95;

    this.stemBus = ctx.createGain();

    // Wire Normal path
    this.source.connect(this.stemNormalGain);
    this.stemNormalGain.connect(this.stemBus);

    // Wire Vocal path
    this.source.connect(this.vocalHp);
    this.vocalHp.connect(this.vocalLp);
    this.vocalLp.connect(this.vocalPresence);
    this.vocalPresence.connect(this.stemVocalGain);
    this.stemVocalGain.connect(this.stemBus);

    // Wire Instrumental path (Side = L - R + Bass mono)
    this.source.connect(this.splitter);
    this.splitter.connect(this.instSideL, 0);
    this.splitter.connect(this.instInvertR, 1);
    this.instSideL.connect(this.merger, 0, 0);
    this.instInvertR.connect(this.merger, 0, 0);
    this.instInvertR.connect(this.merger, 0, 1);
    this.instSideL.connect(this.merger, 0, 1);
    this.merger.connect(this.instSideR);
    this.instSideR.connect(this.stemInstGain);
    this.source.connect(this.instBassLp);
    this.instBassLp.connect(this.instBassGain);
    this.instBassGain.connect(this.stemInstGain);
    this.stemInstGain.connect(this.stemBus);

    // 3-Band EQ
    this.eqLow = ctx.createBiquadFilter();
    this.eqLow.type = 'lowshelf';
    this.eqLow.frequency.value = 180;
    this.eqMid = ctx.createBiquadFilter();
    this.eqMid.type = 'peaking';
    this.eqMid.frequency.value = 1200;
    this.eqMid.Q.value = 1.0;
    this.eqHigh = ctx.createBiquadFilter();
    this.eqHigh.type = 'highshelf';
    this.eqHigh.frequency.value = 6000;

    // DJ Filter (centered = bypass)
    this.filterNode = ctx.createBiquadFilter();
    this.filterNode.type = 'allpass';
    this.filterNode.frequency.value = 1000;

    // Trim / Gain + Channel Fader
    this.trimGain = ctx.createGain();
    this.faderGain = ctx.createGain();

    // AI Enhance (StereoMasterEnhancer)
    this.aiEnabled = false;
    this.aiLow = ctx.createBiquadFilter();
    this.aiLow.type = 'lowshelf';
    this.aiLow.frequency.value = 95;
    this.aiLow.gain.value = 0;
    this.aiAir = ctx.createBiquadFilter();
    this.aiAir.type = 'highshelf';
    this.aiAir.frequency.value = 9500;
    this.aiAir.gain.value = 0;
    this.aiComp = ctx.createDynamicsCompressor();
    this.aiComp.threshold.value = -16;
    this.aiComp.knee.value = 18;
    this.aiComp.ratio.value = 2.6;
    this.aiComp.attack.value = 0.012;
    this.aiComp.release.value = 0.14;

    // Post-fader Hall Reverb (wet path HPF ~250Hz + LPF ~8kHz)
    this.dryGain = ctx.createGain();
    this.dryGain.gain.value = 1;
    this.wetGain = ctx.createGain();
    this.wetGain.gain.value = 0;

    this.reverbHp = ctx.createBiquadFilter();
    this.reverbHp.type = 'highpass';
    this.reverbHp.frequency.value = 250;
    this.reverbLp = ctx.createBiquadFilter();
    this.reverbLp.type = 'lowpass';
    this.reverbLp.frequency.value = 8000;
    this.convolver = ctx.createConvolver();
    this.convolver.buffer = hallBuffer;

    // Crossfader & Analyser
    this.xfadeGain = ctx.createGain();
    this.analyser = ctx.createAnalyser();
    this.analyser.fftSize = 256;

    // Main chain: stemBus -> EQ -> Filter -> Trim -> AI -> Fader -> Dry/Wet Reverb -> Xfade -> Analyser -> Dest
    this.stemBus.connect(this.eqLow);
    this.eqLow.connect(this.eqMid);
    this.eqMid.connect(this.eqHigh);
    this.eqHigh.connect(this.filterNode);
    this.filterNode.connect(this.trimGain);
    this.trimGain.connect(this.aiLow);
    this.aiLow.connect(this.aiAir);
    this.aiAir.connect(this.aiComp);
    this.aiComp.connect(this.faderGain);

    this.faderGain.connect(this.dryGain);
    this.dryGain.connect(this.xfadeGain);

    this.faderGain.connect(this.reverbHp);
    this.reverbHp.connect(this.reverbLp);
    this.reverbLp.connect(this.convolver);
    this.convolver.connect(this.wetGain);
    this.wetGain.connect(this.xfadeGain);

    this.xfadeGain.connect(this.analyser);
    this.analyser.connect(destination);

    this.track = null;
    this.cueTime = 0;
    this.peaks = [];
    this.vuData = new Uint8Array(this.analyser.frequencyBinCount);

    this.setStemMode('normal');
  }

  async loadTrack(track) {
    this.track = track;
    this.cueTime = 0;
    const url = `file://${track.filePath.replace(/\\/g, '/')}`;
    this.audio.src = url;
    this.audio.load();
    this.peaks = await this.computePeaks(url).catch(() => []);
  }

  async computePeaks(url, buckets = 180) {
    const res = await fetch(url);
    const arr = await res.arrayBuffer();
    const buf = await this.ctx.decodeAudioData(arr.slice(0));
    const data = buf.getChannelData(0);
    const block = Math.floor(data.length / buckets) || 1;
    const peaks = [];
    for (let i = 0; i < buckets; i++) {
      let max = 0;
      const start = i * block;
      const end = Math.min(data.length, start + block);
      for (let j = start; j < end; j += 16) {
        const v = Math.abs(data[j]);
        if (v > max) max = v;
      }
      peaks.push(max);
    }
    if (this.track && buf.duration) this.track.duration = buf.duration;
    return peaks;
  }

  setEQ(band, db) {
    const val = Math.max(-18, Math.min(12, Number(db) || 0));
    if (band === 'low') this.eqLow.gain.value = val;
    if (band === 'mid') this.eqMid.gain.value = val;
    if (band === 'high') this.eqHigh.gain.value = val;
  }

  // amount in [-1, 1]; 0 = off, <0 = LPF, >0 = HPF
  setFilter(amount) {
    const v = Math.max(-1, Math.min(1, Number(amount) || 0));
    if (Math.abs(v) < 0.05) {
      this.filterNode.type = 'allpass';
      this.filterNode.Q.value = 0.7;
    } else if (v < 0) {
      this.filterNode.type = 'lowpass';
      const norm = 1 + v; // 0..1
      this.filterNode.frequency.value = 180 * Math.pow(18000 / 180, norm);
      this.filterNode.Q.value = 2.0;
    } else {
      this.filterNode.type = 'highpass';
      this.filterNode.frequency.value = 80 * Math.pow(7000 / 80, v);
      this.filterNode.Q.value = 2.0;
    }
  }

  setReverb(amount) {
    const wet = Math.max(0, Math.min(0.75, Number(amount) || 0));
    this.wetGain.gain.value = wet;
    this.dryGain.gain.value = 1 - wet * 0.25;
  }

  setAI(enabled) {
    this.aiEnabled = !!enabled;
    this.aiLow.gain.value = enabled ? 3.2 : 0;
    this.aiAir.gain.value = enabled ? 2.8 : 0;
    this.aiComp.ratio.value = enabled ? 3.2 : 1.0;
    this.aiComp.threshold.value = enabled ? -18 : 0;
  }

  setStemMode(mode) {
    this.stemMode = mode;
    this.stemNormalGain.gain.value = mode === 'normal' ? 1 : 0;
    this.stemVocalGain.gain.value = mode === 'vocals' ? 1.45 : 0;
    this.stemInstGain.gain.value = mode === 'instrumental' ? 1.35 : 0;
  }

  setVolume(val) {
    this.faderGain.gain.value = Math.max(0, Math.min(1, Number(val)));
  }

  setTrim(val) {
    this.trimGain.gain.value = Math.max(0, Math.min(2, Number(val)));
  }

  setRate(rate) {
    this.audio.playbackRate = Math.max(0.5, Math.min(2.0, Number(rate) || 1));
  }

  getLevel() {
    this.analyser.getByteTimeDomainData(this.vuData);
    let peak = 0;
    for (let i = 0; i < this.vuData.length; i++) {
      const v = Math.abs(this.vuData[i] - 128) / 128;
      if (v > peak) peak = v;
    }
    return peak;
  }

  async play() {
    if (this.ctx.state === 'suspended') await this.ctx.resume();
    return this.audio.play();
  }

  pause() {
    this.audio.pause();
  }

  seek(time) {
    if (!Number.isFinite(time)) return;
    this.audio.currentTime = Math.max(0, Math.min(this.audio.duration || 0, time));
  }
}

class SpinDeckAudioEngine {
  constructor() {
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    this.ctx = new AudioCtx();
    this.masterGain = this.ctx.createGain();
    this.masterGain.gain.value = 0.95;
    this.masterAnalyser = this.ctx.createAnalyser();
    this.masterAnalyser.fftSize = 256;
    this.masterGain.connect(this.masterAnalyser);
    this.masterAnalyser.connect(this.ctx.destination);

    this.hallBuffer = createHallImpulseResponse(this.ctx);

    this.player = new AudioDeckChannel(this.ctx, this.masterGain, 'player', this.hallBuffer);
    this.deckA = new AudioDeckChannel(this.ctx, this.masterGain, 'A', this.hallBuffer);
    this.deckB = new AudioDeckChannel(this.ctx, this.masterGain, 'B', this.hallBuffer);

    this.setCrossfader(0); // center
    this.masterData = new Uint8Array(this.masterAnalyser.frequencyBinCount);
  }

  // xfade in [-1 (A), 1 (B)] with equal-power curve
  setCrossfader(xfade) {
    const norm = (Math.max(-1, Math.min(1, Number(xfade) || 0)) + 1) / 2;
    this.deckA.xfadeGain.gain.value = Math.cos(norm * Math.PI * 0.5);
    this.deckB.xfadeGain.gain.value = Math.sin(norm * Math.PI * 0.5);
  }

  getMasterLevel() {
    this.masterAnalyser.getByteTimeDomainData(this.masterData);
    let peak = 0;
    for (let i = 0; i < this.masterData.length; i++) {
      const v = Math.abs(this.masterData[i] - 128) / 128;
      if (v > peak) peak = v;
    }
    return peak;
  }
}

window.SpinDeckAudioEngine = SpinDeckAudioEngine;
