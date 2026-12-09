#!/bin/bash
# tests/app/check.sh: what convert.sh says when it cannot convert. A missing compiler and an incomplete DAISY.app need
# different things from the user, so they must not be reported as the same problem. Needs neither a Mac nor a built app:
# xcode-select, xcrun and DAISY's Python are stand-ins.
H="$(cd "$(dirname "$0")/../.." && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; pass=0; fail=0
mkdir "$T/bin" "$T/home" "$T/game"; cp "$H/app/convert.sh" "$T/"   # convert.sh looks in its own bin folder first
stub() { printf '#!/bin/bash\nexit %s\n' "$2" > "$1"; chmod +x "$1"; }
run() { HOME="$T/home" DAISY_APPS="$T/home" DAISY_PY="$T/python" /bin/bash "$T/convert.sh" "$1" 2>&1; }
say() { if [ "$1" = "$2" ]; then pass=$((pass + 1)); echo "ok    $3"; else fail=$((fail + 1)); echo "FAIL  $3: got '$1', want '$2'"; fi; }
TOOLS="FAILED: Apple's developer tools are not installed yet"
BROKEN="FAILED: this copy of DAISY is incomplete (its own Python or capstone is missing or does not start)"
# case_ <what> <xcode-select and xcrun exit> <python exit, or none> <--check exit> [what a conversion says]
case_() {
    stub "$T/bin/xcode-select" "$2"; stub "$T/bin/xcrun" "$2"
    rm -f "$T/python"; [ "$3" = none ] || stub "$T/python" "$3"
    run --check >/dev/null; say $? "$4" "$1: --check"
    [ -z "$5" ] || say "$(run "$T/game")" "$5" "$1: converting"
}
case_ "all there" 0 0 0
case_ "no compiler" 1 0 1 "$TOOLS"
# the negative control: Apple's tools are installed, so asking for them would be wrong
case_ "compiler there, no Python in the app" 0 none 2 "$BROKEN"
case_ "compiler there, Python without capstone" 0 1 2 "$BROKEN"
case_ "neither" 1 none 2 "$BROKEN"   # Apple's tools alone would not get this one going
echo "$pass passed, $fail failed"; [ $fail = 0 ]
