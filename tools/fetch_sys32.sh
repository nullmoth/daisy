#!/bin/bash
# fetch_sys32.sh <out dir>: the 32-bit Windows system libraries older games use without shipping them, from
# Microsoft's own redistributable packages (the ones a game's installer would have run):
#   msvcr80/msvcp80 (Visual C++ 2005 SP1), msvcr90/msvcp90 (Visual C++ 2008 SP1), d3dx9_24 ... d3dx9_43 (DirectX June 2010)
# build.py rewrites one with the game when the game imports it and has no copy of its own (kit/sys/x86).
# The C runtimes are the "nosxs" builds: they load without the Windows side-by-side manifest check.
set -e
OUT="${1:?usage: fetch_sys32.sh <out dir>}"; mkdir -p "$OUT"
Z="${DAISY_7ZZ:-$(command -v 7zz || echo "$(dirname "$0")/../bin/7zz")}"
T=$(mktemp -d "${TMPDIR:-/tmp}/sys32.XXXXXX"); trap 'rm -rf "$T"' EXIT
get() { mkdir -p "$T/$1"; curl -fsSL -o "$T/$1/pkg.exe" "$2"; }
crt() {   # crt <version> <url>: the C runtime inside the redistributable (in a .cab, or a merge module in its MSI)
    get "$1" "$2"; "$Z" x -y -o"$T/$1/x" "$T/$1/pkg.exe" >/dev/null
    for k in 1 2 3; do   # unpack nested packages: exe -> msi/cab -> msm -> files
        find "$T/$1/x" \( -iname '*.msi' -o -iname '*.msm' -o -iname '*.cab' \) ! -iname '*policy*' | while IFS= read -r a; do
            [ -d "$a.x" ] || "$Z" x -y -o"$a.x" "$a" >/dev/null 2>&1 || true
        done
    done
    for d in msvcr msvcp; do
        f=$(find "$T/$1/x" -name "nosxs_${d}${1}.dll*" | head -1)
        [ -n "$f" ] || f=$(find "$T/$1/x" -name "${d}${1}.dll*" ! -name 'ul_*' | head -1)
        [ -n "$f" ] && cp "$f" "$OUT/${d}${1}.dll" && echo "$OUT/${d}${1}.dll"
    done
}
crt 80 "https://download.microsoft.com/download/8/B/4/8B42259F-5D70-43F4-AC2E-4B208FD8D66A/vcredist_x86.EXE"
crt 90 "https://download.microsoft.com/download/5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x86.exe"
get dx "https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe"
"$Z" x -y -o"$T/dx/x" "$T/dx/pkg.exe" '*d3dx9_*_x86.cab' >/dev/null
for c in "$T/dx/x"/*d3dx9_*_x86.cab; do "$Z" e -y -o"$T/dx/d" "$c" 'd3dx9_*.dll' >/dev/null; done
for f in "$T/dx/d"/d3dx9_*.dll; do cp "$f" "$OUT/"; echo "$OUT/$(basename "$f")"; done
