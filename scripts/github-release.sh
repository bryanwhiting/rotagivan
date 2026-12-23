#!/bin/zsh
# Create the GitHub release for a published tag, or finish one that is missing
# files. Safe to repeat. Used by scripts/tag-release.sh and release.yml.
#
#   scripts/github-release.sh v1.1.256 release/1.1.256-258
set -euo pipefail

(( $# == 2 )) || { print -u2 -- "usage: ${0:t} <tag> <package folder>"; exit 2; }
tag=$1 dir=${2:A}
cd "${0:A:h:h}"
files=("$dir"/Rota-*.dmg(N) "$dir"/Rota-*.zip(N) "$dir"/latest.json(N))
(( ${#files} == 3 )) || { print -u2 -- "github-release: $dir is not a finished package"; exit 1; }

if have=$(gh release view "$tag" --json assets -q '.assets[] | select(.state == "uploaded") | "\(.name) \(.size)"' 2>/dev/null); then
  missing=()
  for file in "${files[@]}"; do
    print -r -- "$have" | grep -qxF "${file:t} $(stat -f %z "$file")" || missing+=("$file")
  done
  (( ${#missing} == 0 )) || gh release upload "$tag" --clobber "${missing[@]}"
  gh release edit "$tag" --draft=false >/dev/null
  print -- "GitHub release $tag already existed (${#missing} files added)."
else
  notes=$(git tag -l --format='%(contents:body)' "$tag")
  gh release create "$tag" --verify-tag --title "Rota ${tag#v}" \
    --notes "${notes:-Rota ${tag#v}.}"$'\n\nDownload: https://rotahud.com/download/latest' "${files[@]}"
fi
