#!/bin/zsh
# Render the Show & Tell icon with Icon Composer's ictool.
# Usage: Design/tools/render.sh [outdir]   (default: Design/renders)
IC="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
D=${0:A:h:h}
OUT=${1:-$D/renders}
mkdir -p $OUT
for r in Default Dark ClearLight ClearDark TintedLight TintedDark; do
  "$IC" $D/ShowAndTell.icon --export-image --output-file $OUT/$r.png --platform macOS --rendition $r --width 1024 --height 1024 --scale 1
done
for s in 256 128 64 32; do
  "$IC" $D/ShowAndTell.icon --export-image --output-file $OUT/Default-$s.png --platform macOS --rendition Default --width $s --height $s --scale 1
done
