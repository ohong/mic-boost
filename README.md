# Mic Boost

A tiny native macOS menu bar app that gives gain-hungry dynamic microphones clean digital boost, Broadcast EQ, and gentle compression without buying a $150 Cloudlifter.

## Why?

Plug a RØDE PodMic or Shure SM7B into a Focusrite Scarlett 2i2 and you immediately hit the same wall: even with the preamp dialled near the top, your voice sits too quiet for Zoom, FaceTime, or Discord. Most people either crank the preamp into noise floor hiss or buy an inline preamp box.

Modern USB audio interfaces already have clean 24-bit converters. A few lines of real-time CoreAudio DSP do the same job in software, at effectively zero latency, right from the macOS menu bar.

No Electron, no background audio daemon bloated with plugins, no subscription, and no settings screen to fight with. One Swift file.

## Install

Requires macOS 14+ (uses Liquid Glass styling on macOS 26+), Xcode Command Line Tools, and [BlackHole 2ch](https://existential.audio/blackhole/) (`install.sh` installs BlackHole via Homebrew if it is missing).

```bash
git clone https://github.com/ohong/mic-boost.git
cd mic-boost
./install.sh
```

`install.sh` builds `MicBoost.app`, copies it to `~/Applications/MicBoost.app`, registers a LaunchAgent so it starts on login, and launches it in your menu bar. Pass `--no-login-item` if you prefer to launch it manually.

To remove it completely:

```bash
./uninstall.sh
```

## How it works

1. Mic Boost detects your external USB microphone or audio interface (or lets you pick any input from the header menu).
2. It pulls mono audio from channel 1 through a low-latency CoreAudio `HALOutput` bridge and runs four stages in real time:
   - **Digital Gain:** `0` to `+24 dB` (presets at `0`, `+6`, `+12`, `+16`, `+20 dB`) with click-free parameter smoothing.
   - **Broadcast EQ** *(optional, tuned for dynamic mics like the RØDE PodMic)*: 80 Hz high-pass filter, `-3.0 dB` mud cut at 160 Hz, `-1.8 dB` boxiness cut at 450 Hz, and `+1.5 dB` air shelf at 9 kHz.
   - **Even Volume** *(optional)*: gentle 3:1 soft-knee voice compressor (`-18 dB` threshold, 10 ms attack, 150 ms release).
   - **Soft Limiter:** `tanh` knee starting at `-3.1 dBFS` with a ceiling near `-0.4 dBFS` so sudden laughs never clip.
3. The processed signal is routed to **BlackHole 2ch** (duplicated cleanly to left and right channels so apps never receive left-only mono).
4. With **Auto-Switch Input** enabled, macOS automatically switches your default input to BlackHole 2ch when your interface connects and restores your previous mic (or built-in Mac mic) when you unplug or quit.

## Recommended preamp setup

Set your hardware interface gain around **75–80%** (below where the preamp starts hissing, with AIR / brightness boosts off), then dial Mic Boost to **+6 dB** or **+12 dB** so your speaking voice sits between the `-20 dB` and `-6 dB` markers on the live meter.

## Build only

If you just want to compile the app bundle locally without installing:

```bash
make build
open build/MicBoost.app
```

## Licence

MIT. See [LICENSE](LICENSE).
