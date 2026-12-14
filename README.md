# beamng-libfpv

![FPV drone chasing a car](docs/preview.gif)

> [!WARNING]
> This fork was made entirely using LLMs in an evening and published for anyone who might be interested. Use at your own risk.

A fork of the [libfpv](https://libfpv.com/games/beamng) mod and host for BeamNG.drive modified to run properly on the native Linux build.

Running under Proton led to issues like the radio not being picked up properly, setup was a hassle, and it was generally unreliable, so this exists to help bridge that gap.

## Quick Start

Download the `beamng-drive-libfpv-linux-x86_64.tar.gz` file from the latest release and extract it:
```
tar xf beamng-drive-libfpv-linux-x86_64.tar.gz
cd beamng-drive-libfpv-linux-x86_64
```

Run the `install-mod.sh` script to copy the BeamNG client mod into the right folder or copy `libfpv-mod.zip` into `~/.local/share/BeamNG/BeamNG.drive/current/mods/` manually:
```
./install-mod.sh libfpv-mod.zip
```

Then start the host server with `./run.sh` and start BeamNG. Make sure the mod is installed/enabled and it will automatically connect. You can now load a level and fly!

To remove the mod run `./install-mod.sh --remove` or remove it from your mods folder manually.

## Controls

| Key | Action |
|---|---|
| F7 | Toggle the drone |
| F8 | libfpv overlay (radio setup wizard, drone, OSD, camera, etc) |
| F | Change back to the car mid-flight |
| Y | Move the car to the drone | 
| R | Respawn |
| V | Cycle camera modes (FPV/Chase/LOS) |
| P | Replay Play/Pause | 


You can rebind them in BeamNG's menu.

## Special Thanks
- [libfpv](https://github.com/hammerill/libfpv) by Hammerill - The original mod and project that this is built on.
- [Betaflight](https://betaflight.com/) - The Betaflight firmware behind libfpv.
- [SimITL](https://github.com/AJ92/SimITL) - The project that runs the Betaflight in libfpv and provides the physics.

## Licensing

The host depends on libfpv and is **GPL-3.0-or-later** (see `LICENSE`).

The client mod (`mod/`) is a fork of the original BeamNG mod and is **MIT**
(see `mod/LICENSE.txt`).
