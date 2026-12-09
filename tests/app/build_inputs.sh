#!/bin/bash
# tests/app/build_inputs.sh: app/build_app.sh checks all of its inputs before it builds anything. One run names every
# missing input, and a run that stops leaves no half-built app and keeps the DAISY.app already there. The inputs are
# stand-ins (empty files), so this needs none of the real ones and builds nothing.
H="$(cd "$(dirname "$0")/../.." && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; pass=0; fail=0
say() { if [ "$1" = "$2" ]; then pass=$((pass + 1)); echo "ok    $3"; else fail=$((fail + 1)); echo "FAIL  $3: got '$1', want '$2'"; fi; }
mkdir -p "$T/bin"; printf '#!/bin/bash\n' > "$T/bin/ld.lld"; chmod +x "$T/bin/ld.lld"   # the real one may not be installed
run() { DAISY_SYS="$T/in/sys" DAISY_SYS32="$T/in/sys32" DAISY_NET="$T/in/net" DAISY_SC="$T/in/sc" DAISY_BUNDLE="$T/in/py" \
        PATH="$T/bin:$PATH" /bin/bash "$H/app/build_app.sh" "$@" 2>&1; }
put() { mkdir -p "$(dirname "$T/in/$1")"; : > "$T/in/$1"; [ -z "$2" ] || chmod +x "$T/in/$1"; }
all() {
    rm -rf "$T/in"; mkdir -p "$T/in/sys" "$T/in/sys32"
    put net/bin/netfix x; put net/bin/DAISY.Compat.dll; put sc/bin/conv12 x
    for f in inst/cpython-3.12.14-macos-x86_64-none/bin/python3 inst/cpython-3.12.14-macos-aarch64-none/bin/python3 7z/7zz 7z/License.txt \
             moltenvk/libMoltenVK.dylib moltenvk/LICENSE sdl2/libSDL2-2.0.0.dylib sdl2/LICENSE.txt yarax/yr yarax/LICENSE \
             yararules/daisy.yarc yararules/LICENSE zstd/zstd zstd/LICENSE upx/upx upx/LICENSE upx/COPYING vkd3d/hlslc vkd3d/hlslc-LICENSE.txt \
             wheels/capstone-5.0.7-py3-none-macosx_10_9_x86_64.whl wheels/capstone-5.0.7-py3-none-macosx_11_0_arm64.whl; do put py/$f; done
}

all; out=$(run --check-inputs); say "$?:$out" "0:build_app: every input is there" "every input there: --check-inputs passes"

rm -rf "$T/in"; mkdir -p "$T/out/DAISY.app"; : > "$T/out/DAISY.app/keep"
out=$(run "$T/out"); rc=$?; say $rc 1 "nothing there: the build stops"
n=0; for v in DAISY_SYS DAISY_SYS32 DAISY_NET DAISY_SC DAISY_BUNDLE; do printf '%s\n' "$out" | grep -q "^  $v " && n=$((n + 1)); done
say $n 5 "nothing there: one run names all five inputs"
say "$([ -e "$T/out/DAISY.app.building" ] && echo left || echo none)" none "nothing there: no half-built app is left"
say "$([ -e "$T/out/DAISY.app/keep" ] && echo kept || echo gone)" kept "nothing there: the DAISY.app already there is kept"

# the negative control: one file of the bundle missing, and only that one is named
all; rm "$T/in/py/vkd3d/hlslc"; out=$(run --check-inputs); rc=$?
say "$rc:$(printf '%s\n' "$out" | grep -c '^  ')" "1:1" "one bundle file missing: the check fails and names one input"
say "$(printf '%s\n' "$out" | grep -c "vkd3d/hlslc\$")" 1 "one bundle file missing: it is the one named"
all; rm "$T/in/py/wheels/"*arm64.whl; out=$(run --check-inputs)
say "$?:$(printf '%s\n' "$out" | grep -c 'capstone-\*arm64.whl')" "1:1" "the arm64 capstone wheel missing: named"
all; chmod -x "$T/in/sc/bin/conv12"; out=$(run --check-inputs)
say "$?:$(printf '%s\n' "$out" | grep -c '^  DAISY_SC ')" "1:1" "conv12 not executable: DAISY_SC named"
echo "$pass passed, $fail failed"; [ $fail = 0 ]
