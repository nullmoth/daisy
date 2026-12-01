#!/bin/bash
# Build and run the post-process test natively on this Mac.
cd "$(dirname "$0")/../.." || exit 1
B=build/posttest; mkdir -p "$B"
clang -O1 -fno-objc-arc -c runtime/d3d9_post.m -o "$B/post.o" || exit 1
clang -O1 -fobjc-arc tests/post/posttest.m "$B/post.o" -framework Metal -framework MetalFX -framework Foundation -o "$B/posttest" || exit 1
MTL_DEBUG_LAYER=1 "$B/posttest"   # Metal validation: a wrong format or usage fails here, not silently
