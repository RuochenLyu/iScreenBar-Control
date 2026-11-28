#!/bin/sh
# Render the app icon SVGs into AppIcon.appiconset and AppIcon.icns.
# Requires rsvg-convert (brew install librsvg) and iconutil (macOS).
set -eu
cd "$(dirname "$0")/.."
python3 scripts/gen-app-icon.py assets
SET=assets/AppIcon.appiconset
TMP=$(mktemp -d)/AppIcon.iconset
rm -rf "$SET"; mkdir -p "$SET" "$TMP"
render() { # <pixels> <source svg> <name>
  rsvg-convert -w "$1" -h "$1" "assets/$2" -o "$SET/$3.png"
  cp "$SET/$3.png" "$TMP/$3.png"
}
render 16   app-icon-16.svg icon_16x16
render 32   app-icon-32.svg icon_16x16@2x
render 32   app-icon-32.svg icon_32x32
render 64   app-icon.svg    icon_32x32@2x
render 128  app-icon.svg    icon_128x128
render 256  app-icon.svg    icon_128x128@2x
render 256  app-icon.svg    icon_256x256
render 512  app-icon.svg    icon_256x256@2x
render 512  app-icon.svg    icon_512x512
render 1024 app-icon.svg    icon_512x512@2x
{
  printf '{\n  "images" : [\n'
  sep=''
  for s in 16 32 128 256 512; do for x in 1 2; do
    [ "$x" = 1 ] && f="icon_${s}x${s}.png" || f="icon_${s}x${s}@2x.png"
    printf '%s    { "filename" : "%s", "idiom" : "mac", "scale" : "%sx", "size" : "%sx%s" }' "$sep" "$f" "$x" "$s" "$s"
    sep=',
'
  done; done
  printf '\n  ],\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n'
} > "$SET/Contents.json"
iconutil -c icns "$TMP" -o assets/AppIcon.icns
echo "Wrote $SET and assets/AppIcon.icns"
