# Zerkit for Mac

The native macOS port of the looper. Work in progress.

- `core/` is the audio core, in C++. It makes all the sound: transport, tracks, plugins, FX and
  the mixer. It's platform-neutral, so it builds and is tested on Linux as well as macOS. The
  app talks to it only through [`core/include/zerkit.h`](core/include/zerkit.h).
- The Swift app (UI, files, CoreMIDI, audio devices) comes in phase 2.

## Building and testing the core

```bash
cmake -S core -B core/build -G Ninja -DCMAKE_BUILD_TYPE=Release
```

```bash
cmake --build core/build && core/build/zk-tests
```

Sanitizer builds: add `-DZK_SANITIZE=ON` (address + undefined behaviour) or `-DZK_TSAN=ON`
(threads) and use a separate build folder. On Linux kernels with high address randomisation, TSan
needs `setarch $(uname -m) -R core/build-tsan/zk-tests`.

## Rendering offline

`zk-render` plays a script of timed commands through the core and writes a WAV, so the sound can
be checked without a Mac:

```bash
core/build/zk-render core/examples/chord.txt chord.wav
```

The script format is described at the top of [`core/tools/zk-render.cpp`](core/tools/zk-render.cpp).
