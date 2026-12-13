"""Run with python3 -I -B tests/dlls/duplicates.py. Only the PE headers are needed."""
import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tools'))
import build


def library(root, name, machine):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b'MZ' + bytes(58) + struct.pack('<I4sH', 64, b'PE\0\0', machine))
    return path


def check(root):
    x86, x64 = 0x14c, 0x8664
    library(root, 'Core.dll', x64)
    valid = library(root, 'pkg/bin/CORE.DLL', x86)
    assert Path(build.find(str(root), 'core.dll')) == valid, 'x64 copy hid the x86 DLL'

    nearest = library(root, 'pkg/Core.dll', x86)
    build.lib_index.cache_clear()
    assert Path(build.find(str(root), 'Core.dll')) == nearest, 'nearest x86 DLL must win'

    # The walk visits the deeper x86 copy first here.
    first = library(root, 'a/lib/Reverse.dll', x86)
    library(root, 'z/Reverse.dll', x64)
    library(root, 'Other.dll', x64)
    (root / 'pkg/Other.dll').write_bytes(b'MZ')
    library(root, 'Unrelated.dll', x64)
    library(root, 'x64/Unrelated.dll', x86)
    build.lib_index.cache_clear()
    assert Path(build.find(str(root), 'reverse.dll')) == first, 'later x64 DLL displaced x86'
    assert Path(build.find(str(root), 'other.dll')) == root / 'Other.dll', 'accepted a truncated header'
    assert Path(build.find(str(root), 'unrelated.dll')) == root / 'Unrelated.dll', 'searched an excluded folder'


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as d:
        check(Path(d))
    print('DLL selection passed')
