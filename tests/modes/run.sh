#!/bin/bash
cd "$(dirname "$0")/../.." && mkdir -p build && clang -O1 -include string.h tests/modes/modetest.c -o build/modetest && build/modetest
