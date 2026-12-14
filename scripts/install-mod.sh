#!/usr/bin/env bash
# Install the libfpv mod into BeamNG's user folder.
#
# This only moves a zip you already have. Build it with Nix or download the
# release asset yourself, then pass the path here. The game folder defaults to
# ~/.local/share/BeamNG/BeamNG.drive/current and can be overridden with
# BEAMNG_USER_DIR.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname -- "$SCRIPT_DIR")"
me=$0

mode="zip"
zip_path=""
force=0
marker=".libfpv-installer"

usage() {
    cat <<EOF
Install the libfpv mod into BeamNG's user folder.

  $me PATH             copy the zip into mods/
  $me --unpacked PATH  extract the zip into mods/unpacked/
  $me --unpacked       symlink mod/ (source checkout only)
  $me --remove         remove the zip or the unpacked copy

Examples:
  nix build .#mod
  $me result/share/beamng/mods/libfpv.zip
  $me ~/Downloads/libfpv-mod.zip
  $me --unpacked ~/Downloads/libfpv-mod.zip

The game folder defaults to ~/.local/share/BeamNG/BeamNG.drive/current;
override it with BEAMNG_USER_DIR. --remove undoes what this script installed;
a directory it did not create needs --force.
EOF
}

while (($#)); do
    case "$1" in
        --unpacked) mode="unpacked" ;;
        --remove) mode="remove" ;;
        --zip) zip_path="${2:?--zip needs a path}"; shift ;;
        --force) force=1 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
        *) zip_path="$1" ;;
    esac
    shift
done

user_dir="${BEAMNG_USER_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/BeamNG/BeamNG.drive/current}"
mods_dir="$user_dir/mods"
unpacked_dir="$mods_dir/unpacked/libfpv"

remove_unpacked() {
    chmod -R u+w "$unpacked_dir" 2>/dev/null || true
    rm -rf "$unpacked_dir"
}

note_duplicate() {
    echo "note: $1 also exists; remove one copy to avoid loading the mod twice" >&2
}

case "$mode" in
    remove)
        removed=0
        if [[ -f "$mods_dir/libfpv.zip" ]]; then
            rm -f "$mods_dir/libfpv.zip"
            echo "removed $mods_dir/libfpv.zip"
            removed=1
        fi
        if [[ -L "$unpacked_dir" ]]; then
            rm -f "$unpacked_dir"
            echo "removed $unpacked_dir (symlink)"
            removed=1
        elif [[ -e "$unpacked_dir" ]]; then
            if ((force)) || [[ -f "$unpacked_dir/$marker" ]]; then
                remove_unpacked
                echo "removed $unpacked_dir"
                removed=1
            else
                echo "refusing to remove $unpacked_dir: not a symlink (use --force)" >&2
                exit 1
            fi
        fi
        ((removed)) || echo "nothing installed in $user_dir"
        ;;
    unpacked)
        if [[ -n "$zip_path" ]]; then
            if [[ ! -f "$zip_path" ]]; then
                echo "no such file: $zip_path" >&2
                exit 1
            fi
            if ! command -v unzip >/dev/null 2>&1; then
                echo "unzip not found; copy the zip instead" >&2
                exit 1
            fi
            if [[ -e "$unpacked_dir" ]]; then
                if ((force)) || [[ -f "$unpacked_dir/$marker" ]]; then
                    remove_unpacked
                else
                    echo "refusing to replace $unpacked_dir (use --force)" >&2
                    exit 1
                fi
            fi
            mkdir -p "$mods_dir/unpacked"
            unzip -q "$zip_path" -d "$unpacked_dir"
            chmod -R u+w "$unpacked_dir"
            : > "$unpacked_dir/$marker"
            echo "unpacked $zip_path -> $unpacked_dir"
            if [[ -f "$mods_dir/libfpv.zip" ]]; then
                note_duplicate "$mods_dir/libfpv.zip"
            fi
        else
            if [[ ! -d "$REPO_ROOT/mod" ]]; then
                echo "no mod/ next to this script; pass a zip with --unpacked" >&2
                exit 1
            fi
            # BeamNG loads a directory under mods/unpacked/ as an unpacked mod,
            # so the game sees edits in mod/ as soon as Lua is reloaded.
            mkdir -p "$mods_dir/unpacked"
            if [[ -L "$unpacked_dir" ]]; then
                ln -sfn "$REPO_ROOT/mod" "$unpacked_dir"
            elif [[ -d "$unpacked_dir" ]]; then
                if ((force)) || [[ -f "$unpacked_dir/$marker" ]]; then
                    remove_unpacked
                    ln -sfn "$REPO_ROOT/mod" "$unpacked_dir"
                else
                    echo "refusing to replace the directory $unpacked_dir (use --force)" >&2
                    exit 1
                fi
            elif [[ -e "$unpacked_dir" ]]; then
                echo "refusing to replace $unpacked_dir: not a directory" >&2
                exit 1
            else
                ln -s "$REPO_ROOT/mod" "$unpacked_dir"
            fi
            echo "linked $unpacked_dir -> $REPO_ROOT/mod"
            echo "reload Lua in BeamNG to pick up edits (no re-zip needed)"
            if [[ -f "$mods_dir/libfpv.zip" ]]; then
                note_duplicate "$mods_dir/libfpv.zip"
            fi
        fi
        ;;
    zip)
        if [[ -z "$zip_path" ]]; then
            echo "no mod zip given" >&2
            usage >&2
            exit 2
        fi
        if [[ ! -f "$zip_path" ]]; then
            echo "no such file: $zip_path" >&2
            exit 1
        fi
        mkdir -p "$mods_dir"
        cp -f "$zip_path" "$mods_dir/libfpv.zip"
        echo "installed $zip_path -> $mods_dir/libfpv.zip"
        if [[ -e "$unpacked_dir" ]]; then
            note_duplicate "$unpacked_dir"
        fi
        ;;
esac

echo "user folder: $user_dir"
