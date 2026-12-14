# beamng-libfpv — native Linux host for libfpv in BeamNG.drive

A native Linux replacement for the closed `bngfpv_host.exe`: it speaks the
mod's `bfh` TCP protocol and drives libfpv's split-process build (Betaflight +
SimITL) from a real radio, with the game's OSD, video feed and Configurator
intact. `README.md` is the quickstart; this file is the working guide.

## Architecture

```
BeamNG.drive (native Linux)
  └── mods/.../libfpv   Lua + HLSL (MIT), this repo's `mod/` fork
        ↕ TCP 127.0.0.1:47610, `bfh_header` framing
  host                  C, this repo's `host/`, links libfpv
        ↕ spawns libfpv-server and talks to it
  libfpv 1.5.1          pinned upstream: Betaflight + SimITL physics
        └── Betaflight Configurator over ws://localhost:5761 (MSP)
```

The split is not optional: BeamNG sandboxes mod Lua and does not let it load
native code, so the physics library cannot live in the game process. The mod
owns the game side (camera, shaders, input actions); the host owns libfpv and
the socket.

## Source of truth

- The build is defined by this checkout: the pinned libfpv, the host and the
  mod. It must not depend on local files outside it; the installer may copy a
  prebuilt mod zip from anywhere.
- The shipped package is vendored in `vendor/beamng-fpv.zip`; `mod/` is
  unpacked from it and is the fork this repo edits.
- Upstream libfpv is pinned, not vendored: `nix/libfpv.nix` fetches commit
  `7cb4d68e392096cd84a5018b3f48f653f7529a1d` (tag `v1.5.1`) with the exact
  submodule commits, and keeps the shipped ABI:
  `LIBFPV_SPLIT_PROCESS=ON`, `LIBFPV_KAMIKAZE=ON`,
  `LIBFPV_KAMIKAZE_PROMOTE=OFF`.
- Do not upgrade libfpv independently of the mod. `bfh_cdef.lua` embeds
  libfpv's structs; the mod and host must be built from the same contract.
- The Windows binaries in `vendor/` are reference only (disassembly fallback).
  They are never build inputs.
- Licensing: the host and this repository's own code are GPL-3.0-or-later
  (`LICENSE`), because it links libfpv. `mod/` stays MIT, like upstream.

## Layout

```
flake.nix              packages: libfpv, host, mod; devShell
nix/libfpv.nix         libfpv 1.5.1, split + kamikaze, submodules flattened
nix/host.nix           our Linux host
nix/mod.nix            builds libfpv.zip from mod/
nix/contract.nix       host <-> mod wire-layout check
host/                  C host: TCP, bfh framing, libfpv adapter, OSD atlas PNG
host/tests/fake_mod.c  synthetic client for testing without BeamNG
mod/                   fork of the MIT mod (Lua + HLSL), the zip root
mod/settings/inputmaps/keyboard_libfpv.diff  our action-key bindings
scripts/install-mod.sh install/unpack/remove a mod zip in BeamNG's mods folder
scripts/package-release.sh  build the release archive (host + mod)
scripts/make-preview.sh  recording -> GIF + WebM preview
docs/preview.gif       README preview
vendor/                shipped package + licences + hashes
tools/contract.lua     the contract check's parser
```

`mod/` is installed for development as an unpacked directory under BeamNG's
`mods/unpacked/`, so Lua changes need a reload rather than a re-zip. The zip is
still built and used for clean installs.

## Commands

Nix is the tested build path. The direct commands below do the same work
without it, given a libfpv prefix.

With Nix:

```bash
nix build .#libfpv          # pinned library + server + fonts + presets
nix build .#host
nix run .#host -- --help
nix build .#mod             # result/share/beamng/mods/libfpv.zip
nix develop                 # toolchain, libfpv headers, host deps
nix build '.#checks.x86_64-linux.contract'   # wire layouts, mod vs host
nix flake check             # evaluate every output and the checks
scripts/package-release.sh  # dist/beamng-drive-libfpv-linux-<arch>.tar.gz
```

Without Nix:

```bash
# host: CMake >= 3.24, Ninja, pkg-config, a C11 compiler, ALSA and zlib headers
cmake -S host -B build/host -G Ninja \
    -DLIBFPV_PREFIX=/path/to/libfpv
cmake --build build/host
./build/host/beamng-drive-libfpv-host --help

# mod zip: zip(1); the same contents nix/mod.nix packages
mkdir -p dist
(cd mod && zip -qr ../dist/libfpv.zip lua scripts shaders settings LICENSE.txt)

# contract check: gcc, luajit and diff
mkdir -p build/contract
(
    cd build/contract
    gcc -std=c11 -DLIBFPV_KAMIKAZE=1 \
        -I/path/to/libfpv/include -I../../host/src \
        -o abi ../../host/tests/abi.c
    ./abi > c.txt
    luajit ../../tools/contract.lua \
        ../../mod/lua/ge/extensions/libfpv/bfh_cdef.lua > lua.txt
    diff -u lua.txt c.txt
)
```

`/path/to/libfpv` must be a 1.5.1 prefix with `include/libfpv.h`,
`lib/libfpv.so`, `lib/libfpv-server`, fonts and presets. `nix/libfpv.nix` is
the tested recipe for building it; to do it directly, mirror that: the same
pinned commit and submodules, split/kamikaze flags, then install the headers,
`libfpv.so*`, server, fonts and presets into the prefix. With such a prefix,
the host build and contract check need no Nix.

`scripts/package-release.sh` is the exception: it assembles the release from
the Nix store, so without Nix use a published release or reproduce that layout
from a local prefix.

The installer does not need Nix either:

```bash
scripts/install-mod.sh dist/libfpv.zip
scripts/install-mod.sh result/share/beamng/mods/libfpv.zip
scripts/install-mod.sh --unpacked dist/libfpv.zip
scripts/install-mod.sh --unpacked   # symlink mod/ for development
scripts/install-mod.sh --remove
```

The runtime data folder is `$XDG_CONFIG_HOME/libfpv` (libfpv's shared data),
not `$XDG_DATA_HOME`. Override with `--data-dir` or `LIBFPV_DATA_DIR`.

## Host contract (facts that must not drift)

- TCP `127.0.0.1:47610`, `bfh_header` framing. The host is the server; the mod
  connects. Every request gets a `BFH_STATUS` reply; every `BFH_TICK` gets a
  `BFH_FRAME` whose body is followed by variable-length draw lists.
- Coordinates are BeamNG's: right `+X`, up `+Z`, forward `+Y`, 1 unit = 1 m.
  This is not one of libfpv's named presets, so set `fpv_coord_system` directly.
- libfpv spawns `libfpv-server` itself on first use. The host must not spawn it.
- OSD: the host dumps `FPV_TEXTURE_OSD_FONT` and `FPV_TEXTURE_OVERLAY_FONT` as
  `tex<id>_<revision>.png` into `<user_dir>/temp/libfpv/`. The OSD font
  revision is constant, so make revisions session-unique or ImGui will cache a
  stale atlas. The mod's shader draws the OSD; the host does not emit OSD draw
  lists.
- Draw lists in `BFH_FRAME` are the libfpv overlay (and collision view) only.
- Keyboard input is BeamNG's action system: the mod's `libfpv_*` actions and
  `settings/inputmaps/keyboard_libfpv.diff` bind F7/F8/F/Y/R/V/P. The host does
  not read those keys; its controls have key 0 and are radio-only. Typed text
  and the overlay's cursor come from the mod as `BFH_INPUT` snapshots, because
  Wayland gives another process no global key or pointer capture. The game's
  actions on the same keys are blocked only while connected or flying.
- The raycast patch matcher must reject a hit whose normal does not face the
  query ray. A wall near the drone otherwise answers a downward probe and pins
  it on a phantom plane; the arming display then shows a throttle/runaway
  refusal. Keep the facing check and the tight perpendicular radius.
- The host logs `drone pos …` telemetry (position, velocity, channels, arming
  text, motor RPM/thrust) every ~100 ticks to
  `$XDG_CONFIG_HOME/libfpv/beamng-drive-libfpv-host.log`. Use it before
  guessing at a flight problem.
- The drone is not a BeamNG physics object, so the game never collides or
  damages a car for it. The host rewrites each impact's `object_id` from
  libfpv's surface object to the vehicle id the mod sent as a box; the mod
  turns accepted impacts into damage and a force shared by the nearest nodes
  (`applyImpacts`), so a panel dents instead of folding, and shatters the
  nearest glass break group (`doorglass*`, `windshield`) when the hit lands on
  a pane.
- Audio is host-side only: libfpv synthesises it and nothing audio-related
  crosses the socket. `host/src/audio.c` pulls `fpv_audio_read` (44.1 kHz
  stereo) on its own thread and writes it to ALSA's `default` device, which is
  how the game hears motors, beeps and wind; the volumes are libfpv's overlay.
  Stop and join that thread before `fpv_drone_delete`. `--no-audio` keeps the
  host silent for tests.

## Replay

- A replay's controls sit on the `pause.replay` route, which `isMenuRoute()`
  matches. Ticking `BFH_TICK_PAUSED` there freezes the drone and libfpv reports
  its pose as `(0,0,0)`, which puts the FPV camera at the world origin, under
  the map. The mod therefore pauses only outside replay playback:
  `menuOpen = isMenuRoute() and not inPlayback()`.
- `core_replay.getState()` stays `'playback'` while the timeline is paused, so
  a drone launched from a paused replay keeps flying in the frozen world. That
  is a deliberate side effect: it makes setting up a shot easy.
- Launch a replay flight from the replayed car, not the replay camera, and
  fall back to a 500 m ground probe when the short one misses.

## Portable bundle

`scripts/package-release.sh` builds one archive,
`dist/beamng-drive-libfpv-linux-<arch>.tar.gz` (the arch comes from
`uname -m`). It contains the host, libfpv, fonts, presets, the mod zip,
the installer, the ALSA config and `run.sh`, so the release has a single asset
and the host and mod can never be mismatched. The archive name carries the
architecture so another build can sit beside it.

The host is a **dynamically linked** ELF whose interpreter points into
`/nix/store`; that is why the bundle carries `ld-linux-*.so.*`, libc,
libstdc++ and friends in `runtime/` and `run.sh` starts it through that loader
with `--library-path`. `libfpv-server` gets a wrapper that does the same. The
result does not use the distribution's glibc and needs nothing but a Linux
kernel for its architecture; do not run `./beamng-drive-libfpv-host`
directly. A static build is not worth it: libfpv and the server are shared
objects and ALSA loads its plugins with `dlopen`, so the loader bundle is the
hermetic form.

The bundle also carries the ALSA config the build used, because libasound's
config and plugin paths are compiled in and would otherwise point at
`/nix/store`. `run.sh` prefers the system's `/usr/share/alsa/alsa.conf` and
plugin directory when they exist, and falls back to the bundled `alsa/`;
`ALSA_CONFIG_PATH` and `ALSA_PLUGIN_DIR` override both.

The script self-tests `run.sh --help`, `install-mod.sh --help`, the presence of
`libfpv-mod.zip` and `alsa/alsa.conf` before writing the tarball. Keep those
tests.

## Commits

- Subject: `<scope>: <change>`, lowercase imperative, no trailing period. Scope
  is the unit changed (`host:`, `mod:`, `nix:`, `vendor:`, `docs:`, `input:`).
- Body only when the change needs a reason: blank line after the subject,
  wrapped near 80 columns, explaining why and the mechanism. Do not restate the
  diff.
- One commit per concern.
- Agent-authored commits end with exactly one trailer, as the final paragraph:

      Assisted-by: <agent> (<provider>/<model>)

  Use the agent or tool name and the model slug the session reports; strip any
  routing suffix (`@...`) and do not add another provider prefix. Do not copy a
  trailer from an earlier commit. One line per commit, for example:

      Assisted-by: OpenCode (deepseek/deepseek-v4.1-flash-1017)
      Assisted-by: Claude Code (anthropic/claude-sonnet-4-5)

  Never add `Co-authored-by:` or `Signed-off-by:`.
- Do not commit or push unless asked. When asked, use a message file with
  `git commit -F`, then confirm with `git log -1 --format='%h %s%n%b'` and
  `git status --short`.
- Do not create pull requests or issues on this repo by yourself. These should
  remain written by end users to prevent excessively verbose agent generated
  issues or PR descriptions and similar issues.

## Working preferences

- Explain protocol and engine behaviour plainly; readers may not know libfpv
  internals.
- Ask before large downloads or long rebuilds that were not already agreed.
- Keep changes small, consistent with the surrounding code, and in the concern
  they belong to.
- Comments describe the present code. History belongs in git, not in comments.
- Shell scripts are bash with a `#!/usr/bin/env bash` shebang so they run on
  any machine. Keep them small and idempotent.
- In-game tests are manual. Batch changes into one test pass, and do not ask
  for a restart for a trivial fix.
- Do not launch BeamNG on your own initiative; ask the maintainer to run
  in-game tests.

## Verification

- `nix build .#libfpv` must pass with the pinned commit and flags. Without
  Nix, use a prefix built to the same recipe (Commands) and run the direct
  host and contract checks.
- `fpv_minimal` (headless) is the first sanity target: libfpv starts the
  server, a scripted drone arms and holds altitude.
- `host/tests/fake_mod.c` drives HELLO/START/TICK/INPUT without BeamNG; it also
  exercises arming, throttle and the overlay toggle through `fpv_input_set_channels`.
- In game: native BeamNG with the mod installed (the dev setup is
  `mods/unpacked/libfpv`; a clean install is `mods/libfpv.zip`). The host's
  `drone pos` telemetry and the mod's `action libfpv_* = …` line are the first
  places to look.
- Radio: a handset in USB joystick mode. Check both
  `SDL_JOYSTICK_DEBUG=1` enumeration and that BeamNG is not grabbing the device
  before blaming libfpv. The mod unassigns radio-like devices from BeamNG's car
  input while connected.
