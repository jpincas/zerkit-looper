# Zerkit for Mac

The looper as a native macOS app: the same panel, sounds, projects and Circuit Tracks control
surface as the browser version, with the sound made by a C++ audio core instead of Web Audio.

![The Plugins page with the synth, on the Mac](../docs/screenshots/mac-synth.png)

## What's what

| Folder | What |
| --- | --- |
| `core/` | The audio core, C++. Makes all the sound: sampled instruments and kits, the synth (plugin #1), the FX pedals, recorded clips, the mixer, the master stage and the click, every note on its exact frame. Also the audio inputs' histories. Platform-neutral: built and tested on Linux too. The app sees only [`core/include/zerkit.h`](core/include/zerkit.h). |
| `Sources/Engine` | The looper: `engine.js` ported to Swift as it was (beats, the lookahead scheduler, takes, overdubs, undo and redo, grooves and fills). |
| `Sources/Audio` | `AudioOut`: the core behind an AVAudioEngine, and the engine's `out`. `AudioInputs`: CoreAudio input devices, each captured by its own AUHAL unit. |
| `Sources/MIDI` | CoreMIDI, and the Circuit Tracks (`circuit.js` ported). |
| `Sources/Looper` | The app's state and actions (what `main.js` was), projects (`Session`), MIDI keyboards and instruments, audio tracks. |
| `Sources/Sounds` | The instrument registry, presets, grooves. |
| `Sources/UI` | The panel in SwiftUI. |
| `Resources/presets.json` | The synth's and FX's layouts, presets and knob readouts, exported from the browser's own modules: `node mac/tools/export_presets.mjs`. |
| `Tests/` | Headless tests of the looper's logic. |

The built-in instruments, kits and grooves are the repository's own (`../instruments`,
`../kits`, `../src/grooves-data.js`), copied into the app when it's built.

### Plugins

The browser's Synth section is **Plugins** here: built-in instruments, each one ours so that it
maps straight onto the Circuit. The synth is the first. A plugin is two halves:

- **its sound**, a `zk::Plugin` in the core (`core/src/voices.h`): notes on and off, parameters
  by index, the tempo;
- **its board**, a `Board` in Swift (`Sources/UI/Boards.swift`): eight columns, one per Circuit
  pad column, each a main knob, three controls and a switch, plus 32 presets that lie on the pads
  while Shift is held. The page on screen and the whole Circuit mapping come from the board.

The FX pedalboard is a board too. A new plugin is a new `zk::Plugin` and a new `Board`.

### Sounds

The five sound buttons (Instrument, Kits, Plugins, Audio, MIDI) each step the selected track
through the sounds of their kind (Shift: back one) and show that sound's own page: a sampled
instrument's octave, release and samples; a kit's grooves (each groove is made for a kit, so each
kit has its own); a plugin's board; an audio or MIDI instrument's input or output. Which sounds
each button steps through, and making and editing them, is in Settings (Instruments, Kits, Audio,
MIDI).

A track's colour is one of the Circuit's own pad colours, softened for the screen
(`Sources/Sounds/PadColor.swift`), so the pads and the screen agree.

### Decisions

- The engine stays in Swift with the browser's 120 ms lookahead; notes reach the core stamped with
  their frame and play sample-accurately.
- The reverb is a feedback delay network rather than the browser's long convolution (that would
  cost about 10 GFLOP/s over eight tracks), calibrated to the browser's loudness.
- Web Audio's quirks that set the balance are kept: biquad Q in dB for low- and high-passes, the
  mono panning law, the compressor's automatic makeup gain.
- Projects are the browser's format (`project.json` and 32-bit float WAVs), so they open in
  either. The projects folder is `~/Music/Zerkit` (Dev: `~/Music/Zerkit Dev`), changeable in
  Settings › Folder; your own kits and instruments live in it, as before.
- Left in the browser: the Circuit firmware patcher (patch the Circuit once there) and the guide.
- What moves with time on screen (playheads, lights) is Core Animation layers, outside SwiftUI,
  updated by a display link. A playhead is handed its speed and cycle and the window server glides
  it at the screen's rate, so nothing the app is busy with can make it stutter; each frame only
  checks it's within half a pixel of the audio clock. About 11% of a core while playing.

## Building

The Spark has the repository; the Mac builds and runs it, over SSH, the same set-up as Topophile:

```bash
mac/scripts/mac.sh run
```

`build` only builds, `snapshot <png>` saves a picture of the window here (it renders itself, so
it works with the Mac's screen locked), `test` runs the Swift tests, `logs` shows the log,
`install` puts a release build in `/Applications` (only when asked). Launch options for
snapshots and checks are listed in `Sources/App/Support.swift`.

The core builds and tests on its own (Linux or Mac):

```bash
cmake -S mac/core -B mac/core/build -G Ninja && cmake --build mac/core/build && mac/core/build/zk-tests
```

Sanitizer builds: `-DZK_SANITIZE=ON` or `-DZK_TSAN=ON` in their own build folder (on Linux kernels
with high address randomisation, TSan needs `setarch $(uname -m) -R`). `zk-render` plays a script
of timed commands through the core into a WAV (the format is at the top of
[`core/tools/zk-render.cpp`](core/tools/zk-render.cpp)).
