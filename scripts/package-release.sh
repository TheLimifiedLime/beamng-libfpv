#!/usr/bin/env bash
# Assemble the Linux release: the host, libfpv's runtime (lib, server, fonts,
# presets), the mod zip, the installer and a run.sh that starts the host
# through the bundled loader.
#
#   scripts/package-release.sh
#
# The archive is dist/beamng-drive-libfpv-linux-<arch>.tar.gz. The bundle is
# packed against the Nix build on purpose: the pinned libfpv and its ABI stay
# the source of truth, while the tarball carries the loader and libc so it does
# not depend on the host's glibc version.
set -euo pipefail

cd "$(dirname "$0")/.."

arch=$(uname -m)
case "$arch" in
    x86_64) loader="ld-linux-x86-64.so.2" ;;
    aarch64) loader="ld-linux-aarch64.so.1" ;;
    *)
        echo "unsupported architecture: $arch" >&2
        exit 1
        ;;
esac

name="beamng-drive-libfpv-linux-$arch"
out="dist/$name"

host=$(nix build .#host --no-link --print-out-paths)
libfpv=$(nix build .#libfpv --no-link --print-out-paths)
mod=$(nix build .#mod --no-link --print-out-paths)

if [ -e "$out" ]; then
    chmod -R u+w "$out"
    rm -rf "$out"
fi
mkdir -p "$out/lib" "$out/runtime"

cp "$host/bin/beamng-drive-libfpv-host" "$out/"
cp scripts/install-mod.sh "$out/"
cp "$mod/share/beamng/mods/libfpv.zip" "$out/libfpv-mod.zip"
cp -a "$libfpv/lib/libfpv-fonts" "$libfpv/lib/libfpv-presets" "$out/lib/"
cp "$libfpv/lib/libfpv.so.1.5.1" "$out/lib/"
ln -sf libfpv.so.1.5.1 "$out/lib/libfpv.so.0"
ln -sf libfpv.so.1.5.1 "$out/lib/libfpv.so"

# libfpv starts the server from beside libfpv.so; give it a wrapper that uses
# the bundled loader, since the Nix binary's own interpreter points into
# /nix/store.
cp "$libfpv/lib/libfpv-server" "$out/lib/libfpv-server.real"
sed "s|@LOADER@|$loader|" > "$out/lib/libfpv-server" <<'EOF'
#!/bin/sh
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "$here/../runtime/@LOADER@" --library-path "$here/../runtime" \
    "$here/libfpv-server.real" "$@"
EOF
chmod +x "$out/lib/libfpv-server"

# Every shared object the host, libfpv and the server need. The loader is not
# taken from here: on a build machine whose own ldd is not the Nix one, the
# interpreter line can name the system loader, which would not match the Nix
# libc. Copy it from the glibc that libc came from instead.
ldd "$out/beamng-drive-libfpv-host" "$out/lib/libfpv.so.1.5.1" "$out/lib/libfpv-server.real" \
    | awk '/=> \// && $3 !~ /-libfpv-/ && $3 !~ /ld-linux/ { print $3 }' \
    | sort -u | while read -r lib; do
    cp -L "$lib" "$out/runtime/"
done

libc=$(ldd "$out/beamng-drive-libfpv-host" | awk '/libc\.so\.6 => \// { print $3; exit }')
cp -L "$(dirname "$libc")/$loader" "$out/runtime/$loader"

# ALSA's config and plugin paths are compiled in, so the libasound copied above
# would look for them under /nix/store. Keep the matching config beside the
# host as a fallback; run.sh prefers the system's copy when it has one.
asound=$(ldd "$out/beamng-drive-libfpv-host" | awk '/libasound\.so\.2 => \// { print $3; exit }')
if [ -z "$asound" ]; then
    echo "error: libasound not found" >&2
    exit 1
fi
alsa_prefix=$(dirname "$(dirname "$asound")")
cp -a "$alsa_prefix/share/alsa" "$out/alsa"

sed "s|@LOADER@|$loader|" > "$out/run.sh" <<'EOF'
#!/bin/sh
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# The bundled libasound was built in Nix, so it looks for alsa.conf and its
# plugins under /nix/store. Prefer the running system's ALSA if it has one;
# otherwise fall back to the copy shipped beside the host.
if [ -z "${ALSA_CONFIG_PATH:-}" ]; then
    if [ -f /usr/share/alsa/alsa.conf ]; then
        ALSA_CONFIG_PATH=/usr/share/alsa/alsa.conf
        ALSA_CONFIG_DIR=/usr/share/alsa
    else
        ALSA_CONFIG_PATH="$here/alsa/alsa.conf"
        ALSA_CONFIG_DIR="$here/alsa"
    fi
    export ALSA_CONFIG_PATH ALSA_CONFIG_DIR
fi
if [ -z "${ALSA_PLUGIN_DIR:-}" ]; then
    for d in "/usr/lib/$(uname -m)-linux-gnu/alsa-lib" /usr/lib64/alsa-lib \
             /usr/lib/alsa-lib /usr/lib/*/alsa-lib; do
        if [ -d "$d" ]; then
            ALSA_PLUGIN_DIR="$d"
            export ALSA_PLUGIN_DIR
            break
        fi
    done
fi

exec "$here/runtime/@LOADER@" \
    --library-path "$here/runtime:$here/lib" "$here/beamng-drive-libfpv-host" "$@"
EOF
chmod +x "$out/run.sh"

# The bundle must start through its own loader, not the build machine's.
if ! "$out/run.sh" --help >/dev/null 2>&1; then
    echo "error: the packaged host does not start" >&2
    exit 1
fi
if ! "$out/install-mod.sh" --help >/dev/null 2>&1; then
    echo "error: the packaged mod installer does not run" >&2
    exit 1
fi
[ -f "$out/libfpv-mod.zip" ] || {
    echo "error: the mod zip is missing" >&2
    exit 1
}
[ -f "$out/alsa/alsa.conf" ] || {
    echo "error: the ALSA config is missing" >&2
    exit 1
}

cat > "$out/README.txt" <<EOF
beamng-drive-libfpv, the native Linux host for libfpv in BeamNG.drive.

Install the mod once, then run the host while the game is open:

    ./install-mod.sh libfpv-mod.zip
    ./run.sh

The mod zip is beside this file. It goes into BeamNG's mods folder; start the
game, enable libfpv in the Mod Manager, load a level and press F7.

Needs Linux on $arch and that is all: run.sh starts the host through the glibc
loader and libraries carried in runtime/, so the distribution's glibc is not
used and its version does not matter. Do not run ./beamng-drive-libfpv-host
directly; its interpreter points into the build machine's Nix store.

Sound uses the system's ALSA configuration when it has one, falling back to
the copy in alsa/. ALSA_CONFIG_PATH and ALSA_PLUGIN_DIR override both.

Options: ./run.sh --help (--port, --data-dir, --no-audio);
./install-mod.sh --help (copy, unpack or remove the mod).

Licence: GPL-3.0-or-later. The host links libfpv, which is GPL-3.0-or-later;
the source is the project this bundle came from.
EOF

chmod -R u+w "$out"

tar -C dist -czf "dist/$name.tar.gz" "$name"
echo "$out.tar.gz $(du -h "$out.tar.gz" | cut -f1)"
