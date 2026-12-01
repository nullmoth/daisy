#!/bin/bash
# Run the sage_fps tests with the kit's python (the one DAISY builds with; it has capstone, no unittest __main__).
cd "$(dirname "$0")/.." || exit 1
PY="${PY:-/Applications/DAISY.app/Contents/Resources/py/$(uname -m)/bin/python3}"
exec "$PY" -I -B -c 'import sys, unittest; sys.path.insert(0, "."); r = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.discover("tests", top_level_dir=".")); sys.exit(not r.wasSuccessful())' "$@"
