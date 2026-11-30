# missing32.py <gamedir> <exe> [dll ...] [--binary <converted app's program>]: the Windows functions a 32-bit program and its own libraries import that
# DAISY's runtime does not implement (runtime/*: NATIVE, CDECL and NATIVE_ORD). A call to one stops the program with
# "game called unimplemented <dll>!<name>", so this lists, before a run, what a conversion still lacks.
# Functions fetched with GetProcAddress at run time are not imports and are not seen here.
import sys; sys.dont_write_bytecode = True
import os, re, struct
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE); sys.path.insert(0, os.path.join(HERE, 'tools'))
from pe2mac.rewrite import PE
from build import find, auto_modules

def imports(p):
    pe = PE(p); out = {}; rva = pe.dirs[1][0]
    while rva:
        oft, _, _, nm, ft = struct.unpack_from('<IIIII', pe.b, pe.off(rva)); rva += 20
        if not nm: break
        dll = pe.b[pe.off(nm):].split(b'\0')[0].decode('latin1').lower(); t = oft or ft
        while (e := pe.u32(t)):
            out.setdefault(dll, set()).add(('#', e & 0xffff) if e & 0x80000000 else pe.b[pe.off(e) + 2:].split(b'\0')[0].decode('latin1'))
            t += 4
    return out

def natives(binary=None):
    """(dll, name) and (dll, ordinal) the runtime implements: read from a converted app's table of natives
    (__DATA,pe2nat, one pe2_native each) when one is given, which also holds the ones macros generate"""
    have, ords = set(), set()
    if binary:
        b = open(binary, 'rb').read()
        ncmds = struct.unpack_from('<I', b, 16)[0]; o = 32; segs = []; sect = None
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', b, o)
            if cmd == 0x19:                                   # LC_SEGMENT_64
                vm, vs, fo = struct.unpack_from('<QQQ', b, o + 24); segs.append((vm, vs, fo))
                for k in range(struct.unpack_from('<I', b, o + 64)[0]):
                    so = o + 72 + 80 * k
                    if b[so:so + 16].rstrip(b'\0') == b'pe2nat': sect = struct.unpack_from('<QQ', b, so + 32)
            o += size
        def at(va):
            for vm, vs, fo in segs:
                if vm <= va < vm + vs: return fo + va - vm
        def cstr(va): f = at(va); return b[f:b.index(b'\0', f)].decode('latin1')
        addr, size = sect
        for e in range(addr, addr + size, 40):
            dp, np_, fn, argb, ordn, fl = struct.unpack_from('<QQQIII', b, at(e))
            dll = cstr(dp).lower(); have.add((dll, cstr(np_)))
            if ordn: ords.add((dll, ordn))
        return have, ords
    rt = os.path.join(HERE, 'runtime')
    for f in os.listdir(rt):
        if not f.endswith(('.c', '.m')): continue
        src = open(os.path.join(rt, f), errors='ignore').read()
        for m in re.finditer(r'\b(NATIVE|CDECL|NATIVE_ORD)\(\s*(\w+)\s*,\s*(\w+)\s*(?:,\s*(\w+))?', src):
            dll, nm = m.group(2).lower() + '.dll', m.group(3)
            have.add((dll, nm))
            if m.group(1) == 'NATIVE_ORD' and m.group(4).isdigit(): ords.add((dll, int(m.group(4))))
    return have, ords

def main():
    args = sys.argv[1:]; binary = None
    if '--binary' in args: i = args.index('--binary'); binary = args[i + 1]; del args[i:i + 2]
    gamedir, exe = args[0], args[1]
    dlls = args[2:] or sum(auto_modules(gamedir, exe), [])
    mods = {os.path.basename(exe.replace('\\', '/')).lower(): find(gamedir, exe)} | {d.lower(): find(gamedir, d) for d in dlls}
    crt = next((c for c in ('msvcr71.dll', 'msvcr80.dll', 'msvcr90.dll') if c in mods), None)
    have, ords = natives(binary); missing = {}
    for who, p in mods.items():
        for dll, names in imports(p).items():
            if dll in mods or (dll == 'msvcrt.dll' and crt): continue      # served by a rewritten module
            for n in names:
                ok = (dll, n[1]) in ords if isinstance(n, tuple) else (dll, n) in have
                if not ok: missing.setdefault(dll, {}).setdefault(n if isinstance(n, str) else f'#{n[1]}', set()).add(who)
    total = sum(len(v) for v in missing.values())
    print(f'modules: {" ".join(mods)}')
    for dll in sorted(missing):
        print(f'{dll} ({len(missing[dll])}): ' + ' '.join(sorted(missing[dll])))
    print(f'missing total: {total}')

if __name__ == '__main__':
    main()
