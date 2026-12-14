# vendored package

`beamng-fpv.zip` is the shipped libfpv-for-BeamNG package, build 7
(2026-12-05), kept byte-for-byte so the project never depends on the download
URL staying up.

```
sha256 04b5c0b1a2370365bc75bb037c50ac86bc39d138da70a3128e1aa1f81f419220
```

Contents (paths inside the zip):

| Path | What it is | Used by us |
|---|---|---|
| `mods/libfpv.zip` | the game-side mod, MIT; source is inside | extracted into `../mod/` and forked |
| `beamng-fpv/SOURCE.txt` | upstream commit and build flags | copied here |
| `beamng-fpv/libfpv.dll`, `libfpv-server.exe` | the Windows libfpv 1.5.1 split build | reference only |
| `beamng-fpv/bngfpv_host.exe` | the closed Win32 host | reference only, Ghidra fallback |
| `beamng-fpv/libfpv-fonts/`, `libfpv-presets/` | fonts and quad presets | reference only; our build takes them from upstream |
| `LICENSE*.txt` | MIT / GPL texts | copied here |

`mod/` is unpacked from `mods/libfpv.zip`, SHA-256
`5bf023f3b02d332c1a80d15fcbd5b44efe3837baff3d99a8b73c1b2736e4cb7d`.
Upstream pins: beamng-fpv `bf6fdaf4afdc2ea54705a733f5a17eda0ebfb292`,
libfpv `7cb4d68e392096cd84a5018b3f48f653f7529a1d` (tag `v1.5.1`), built with
`LIBFPV_SPLIT_PROCESS=ON LIBFPV_KAMIKAZE=ON LIBFPV_KAMIKAZE_PROMOTE=OFF`.

The host and libfpv are built from source here; nothing in `vendor/` is a
build input except the MIT mod source extracted into `mod/`.
