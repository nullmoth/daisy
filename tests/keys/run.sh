#!/bin/bash
# Build and run the key-name test natively on this Mac.
cd "$(dirname "$0")/../.." || exit 1
B=build/keytest; mkdir -p "$B"
clang -O1 -fno-objc-arc -c runtime/keynames.m -o "$B/keynames.o" || exit 1
clang -O1 -fobjc-arc tests/keys/keytest.m "$B/keynames.o" -framework Carbon -framework Foundation -o "$B/keytest" || exit 1
"$B/keytest"
