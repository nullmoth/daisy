#!/bin/bash
# relink64.sh <name>: put the current Mac code (w64/) into an app that is already built; the program's own modules are assembled once and kept
n=$1; H=$(cd "$(dirname "$0")/.."; pwd); rsync -aL --delete "$H/w64/" daisy-host:pe2mac-run/app_$n/src/w64/
ssh daisy-host bash -s <<X
cd pe2mac-run/app_$n; mkdir -p o; for f in src/m*.s src/w64/*.s; do b=o/\$(basename \$f).o; [ \$b -nt \$f ] || clang -c -Wa,-Isrc -I src -o \$b \$f; done
for f in src/*.c src/*.m src/w64/*.c src/w64/*.m; do [ -f \$f ] || continue; (b=o/\$(echo \$f | tr / _).o; [ \$b -nt \$f ] && [ -z "\$(find src/w64 -name '*.h' -newer \$b)" ] || { rm -f \$b; clang -O1 -g -fdebug-prefix-map=\$PWD=. -ffile-prefix-map=\$PWD=. -Wno-everything -I src -c -o \$b \$f 2>&1 | grep error; }) & done; wait
clang -Wl,-oso_prefix,\$PWD/ -Wl,-no_pie -Wl,-no_fixup_chains -Wl,-w -Wl,-no_compact_unwind -Wl,-pagezero_size,0x1000 -Wl,-image_base,0x100000000 -framework Cocoa -framework Metal -framework MetalFX -framework QuartzCore -framework Carbon -framework AudioToolbox -framework GameController -o bin o/*.o \$(cat src/flags) 2>&1 | grep -E 'error|Undefined|"_' | head
cp bin $n.app/Contents/MacOS/$n && codesign -s - -f $n.app 2>/dev/null; ls -la $n.app/Contents/MacOS | tail -1 | cut -c20-80
X
