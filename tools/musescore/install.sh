#!/bin/sh
set -eu
base=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
dest=${CODEX_HOME:-$HOME/.codex}/skills
mkdir -p "$dest"
for skill in pdf-to-musescore musescore-voicing; do
    if [ -L "$dest/$skill" ] && [ "$(readlink "$dest/$skill")" = "$base/$skill" ]; then
        continue
    fi
    if [ -e "$dest/$skill" ] || [ -L "$dest/$skill" ]; then
        echo "Skill location is occupied: $dest/$skill" >&2
        exit 1
    fi
    ln -s "$base/$skill" "$dest/$skill"
done
