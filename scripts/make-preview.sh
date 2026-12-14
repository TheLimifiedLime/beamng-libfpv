#!/usr/bin/env bash
# Turn a screen recording into files a README can show.
#
#   scripts/make-preview.sh recording.mkv            -> preview.gif, preview.webm
#   scripts/make-preview.sh recording.mkv demo 12    -> demo.gif, demo.webm, first 12 s
#   scripts/make-preview.sh recording.mkv demo 12 5  -> the 12 s from 5 s in
#
# GitHub renders a GIF inline; a WebM is a link the reader can click. Both are
# scaled to 1280 px wide so the GIF stays under GitHub's image size limit.
#
# Needs ffmpeg: nix shell nixpkgs#ffmpeg -c scripts/make-preview.sh ...
set -euo pipefail

in=${1:?usage: make-preview.sh INPUT [name] [seconds] [start]}
name=${2:-preview}
seconds=${3:-20}
start=${4:-0}

# GIF: palette first, so the colours survive the 256-colour reduction.
ffmpeg -y -v error -ss "$start" -t "$seconds" -i "$in" \
    -vf "fps=15,scale=1280:-2:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=128[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3" \
    -loop 0 "$name.gif"

# WebM: the same clip at full frame rate, small enough to commit next to it.
ffmpeg -y -v error -ss "$start" -t "$seconds" -i "$in" \
    -vf "fps=30,scale=1280:-2:flags=lanczos" \
    -c:v libvpx-vp9 -b:v 0 -crf 34 -an "$name.webm"

gif=$(du -h "$name.gif" | cut -f1)
webm=$(du -h "$name.webm" | cut -f1)
echo "$name.gif $gif, $name.webm $webm"

# GitHub refuses images over 10 MiB; trimming the clip is the usual fix.
limit=$((10 * 1024 * 1024))
size=$(stat -c %s "$name.gif")
if (( size > limit )); then
    echo "warning: $name.gif is over 10 MiB; pass a shorter duration or crop" >&2
fi
