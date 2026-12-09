#!/bin/zsh
# Build Rota's drag-to-install disk image: a window with Rota on the left, an
# arrow, and Applications on the right, the way Mac apps are installed.
#
#   scripts/make-dmg.sh <Rota.app> <output.dmg> <volume name>
#
# The window layout (.DS_Store) is written by dmgbuild, pinned below, without
# scripting Finder, so it also works on a headless CI runner. It runs through
# uv when installed, else in a cached virtual environment (needs Python 3.10+).
set -euo pipefail

repo=${0:A:h:h}
dmgbuild_version=1.6.7
(( $# == 3 )) || { print -u2 -- "usage: ${0:t} <Rota.app> <output.dmg> <volume name>"; exit 2; }
app=${1:A} dmg=${2:A} volume=$3
[[ -d $app/Contents ]] || { print -u2 -- "make-dmg: not an app bundle: $app"; exit 1; }
icon=$app/Contents/Resources/Rota.icns
[[ -f $icon ]] || { print -u2 -- "make-dmg: missing $icon"; exit 1; }

work=$(mktemp -d "${TMPDIR:-/private/tmp}/rota-dmg.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swift "$repo/scripts/dmg-background.swift" "$work"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/background.tiff" >/dev/null 2>&1

if command -v uvx >/dev/null; then
  dmgbuild=(uvx --quiet --from "dmgbuild==$dmgbuild_version" dmgbuild)
else
  python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null \
    || { print -u2 -- "make-dmg: dmgbuild needs uv (brew install uv) or Python 3.10 or later"; exit 1; }
  venv=${ROTA_DMGBUILD_VENV:-$HOME/Library/Caches/rota-dmgbuild-$dmgbuild_version}
  if [[ ! -x $venv/bin/dmgbuild ]]; then
    python3 -m venv "$venv"
    "$venv/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==$dmgbuild_version"
  fi
  dmgbuild=("$venv/bin/dmgbuild")
fi

rm -f "$dmg"
"${dmgbuild[@]}" -s "$repo/scripts/dmg-settings.py" -D app="$app" -D icon="$icon" \
  -D background="$work/background.tiff" "$volume" "$dmg" >/dev/null
hdiutil verify -quiet "$dmg"
