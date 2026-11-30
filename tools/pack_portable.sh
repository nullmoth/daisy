#!/bin/bash
# pack_portable.sh <installed game .app> <destination folder> [--zip]
# Makes a converted game portable: a folder holding the .app beside the game's own files, which can be copied to
# another Mac (Apple silicon with Rosetta, or Intel) or an external drive and run from there.
#
# An installed app names the folder with its files (game data, saves, learned shaders, registry) in
# Contents/Resources/daisy-root, under ~/Library/Application Support/DAISY/Games/<title>. Without that file the
# runtime looks for them next to the .app (runtime/loader.c), so the portable form is:
#     <destination>/<title>/<title>.app          (no daisy-root)
#     <destination>/<title>/data, learn, Documents and Settings, registry.txt, ...
# Saves and settings then live in that folder too, so it must be writable where it is run.
# registry.txt holds what the game keeps in the registry, CD keys included: share the folder only with whom may have them.
# The app is signed ad hoc (no Apple identity): on another Mac, open it the first time with right-click > Open, or
# remove the quarantine flag (xattr -dr com.apple.quarantine <folder>).
set -euo pipefail
[ $# -ge 2 ] || { sed -n '2,3p' "$0"; exit 64; }
APP="${1%/}"; DEST="${2%/}"; ZIP="${3:-}"
[ -d "$APP/Contents/MacOS" ] || { echo "not an app: $APP" >&2; exit 1; }
ROOTF="$APP/Contents/Resources/daisy-root"
[ -f "$ROOTF" ] || { echo "$APP has no daisy-root: it is already portable (its files sit next to it)" >&2; exit 1; }
ROOT="$(head -n 1 "$ROOTF")"
[ -d "$ROOT/data" ] || { echo "the game's files are missing: $ROOT/data" >&2; exit 1; }
TITLE="$(basename "$APP" .app)"; OUT="$DEST/$TITLE"
[ -e "$OUT" ] && { echo "already exists: $OUT" >&2; exit 1; }

need=$(du -sk "$ROOT" "$APP" | awk '{s += $1} END {print s}')
mkdir -p "$DEST"; free=$(df -k "$DEST" | awk 'NR == 2 {print $4}')
[ "$free" -gt "$need" ] || { echo "not enough space in $DEST: need $((need / 1048576)) GB, $((free / 1048576)) GB free" >&2; exit 1; }

echo "packing $TITLE ($((need / 1048576)) GB) into $OUT"
mkdir -p "$OUT"
# the game's files: everything in its folder but the converter's own logs
rsync -a --info=progress2 --exclude 'build*.log' "$ROOT/" "$OUT/" 2>/dev/null || rsync -a --exclude 'build*.log' "$ROOT/" "$OUT/"
ditto "$APP" "$OUT/$TITLE.app"
rm -f "$OUT/$TITLE.app/Contents/Resources/daisy-root"
codesign -s - -f --deep "$OUT/$TITLE.app" >/dev/null 2>&1 || codesign -s - -f "$OUT/$TITLE.app" >/dev/null
cat > "$OUT/README.txt" <<EOF
$TITLE, converted for the Mac by DAISY.
Open $TITLE.app. Keep it in this folder: the game's files, saves and settings are the folders beside it.
The first time on another Mac: right-click $TITLE.app > Open (it is not signed with an Apple identity).
Run from an external drive, macOS asks once whether $TITLE may access files on a removable volume: click Allow
(the game waits for that answer; without it nothing appears).
EOF
if [ "$ZIP" = --zip ]; then
    echo "compressing"; (cd "$DEST" && ditto -c -k --keepParent "$TITLE" "$TITLE.zip"); echo "DONE $DEST/$TITLE.zip"
else
    echo "DONE $OUT"
fi
