#!/usr/bin/env python3
"""intake.py <installer, archive or folder> <output folder>: unpack a game the user owns and pick its program.
Prints one JSON line: {folder, exe, bits, top, engine}. Folders may be a Steam download (steamapps/common/<game>)."""
import sys; sys.dont_write_bytecode = True   # no .pyc cache: it records the folder the tools ran from
import sys, os, subprocess, json, glob, struct, shutil
src, out = sys.argv[1], sys.argv[2]; SKIP = ('unins', 'crash', 'redist', 'setup', 'vcredist', 'dxsetup', 'prereq', 'dotnet', 'launcher', 'config', 'updater', 'server', 'editor', 'helper', 'touchup', 'start_protected_game', 'easyanticheat', 'eac_', 'battleye', 'beservice', '_be.exe')
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import anticheat
def unpack(f, d, depth=0):
    os.makedirs(d, exist_ok=True); head = open(f, 'rb').read(4 << 20)
    if b'Inno Setup' in open(f, 'rb').read():
        r = subprocess.run([sys.executable, '-I', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'inno.py'), f, d], capture_output=True, text=True)
        if r.returncode: sys.exit((r.stderr or r.stdout).strip()[-300:])
        return
    for c in [['7zz', 'x', '-y', '-o' + d, f], ['/usr/bin/tar', '-xf', f, '-C', d], ['unshield', '-d', d, 'x', f]]:
        if not shutil.which(c[0]): continue
        shutil.rmtree(d); os.makedirs(d)
        if subprocess.run(c, capture_output=True).returncode == 0 and os.listdir(d): break
    else: sys.exit('cannot unpack ' + f)
    if depth < 2:   # an archive or a first-stage installer may hold the real one
        for g in glob.glob(d + '/**/*', recursive=True):
            if g.lower().endswith(('.msi', '.cab', '.7z', '.zip', '.rar')) and os.path.getsize(g) > 20e6 and not exes(d): unpack(g, g + '_x', depth + 1)
def pe(f):
    try:
        with open(f, 'rb') as h: b = h.read(4096)
        o = struct.unpack_from('<I', b, 60)[0]; return {0x8664: 64, 0x14c: 32}.get(struct.unpack_from('<H', b, o + 4)[0]) if b[:2] == b'MZ' and b[o:o+4] == b'PE\0\0' else None
    except Exception: return None
def exes(d):
    r = []
    for g in glob.glob(d + '/**/*.exe', recursive=True):
        n = os.path.basename(g).lower(); b = pe(g)
        if not b or any(k in n for k in SKIP): continue
        s = os.path.getsize(g); q = os.path.dirname(g); dat = glob.glob(glob.escape(g[:-4]) + '_Data')
        r.append((s + (1 << 40 if dat or 'shipping' in n else 0) + (b == 64) * (1 << 20), g, b))
    return sorted(r, reverse=True)
def sections(f):
    try:
        with open(f, 'rb') as h: b = h.read(4096)
        o = struct.unpack_from('<I', b, 60)[0]; n, opt = struct.unpack_from('<H', b, o + 6)[0], struct.unpack_from('<H', b, o + 20)[0]
        return [b[o + 24 + opt + 40 * i:o + 32 + opt + 40 * i].rstrip(b'\0').decode('latin-1').lower() for i in range(n)]
    except Exception: return []
def is_program(f):
    """a Windows program (not a library), whatever its extension"""
    try:
        with open(f, 'rb') as h: b = h.read(4096)
        o = struct.unpack_from('<I', b, 60)[0]
        return b[:2] == b'MZ' and b[o:o+4] == b'PE\0\0' and not struct.unpack_from('<H', b, o + 22)[0] & 0x2000
    except Exception: return False
def launched(g):
    """Many games start from a small launcher .exe that runs the real program, a Windows program kept under another
    extension. Returns (real program, its arguments) or None. Three forms are known:
      * a SkuDef beside the launcher (EA's SAGE games: C&C 3, Kane's Wrath, Red Alert 3, BFME 2) names it with
        "set-exe <path>"; the launcher passes "-config <full path of the SkuDef>" (%GAMEDIR%: the game folder, see main.c)
      * the launcher holds the program's file name (C&C Generals and BFME 1: game.dat)
      * the program has the launcher's name with another extension (SafeDisc: game.exe loads game.icd)"""
    d = os.path.dirname(g); stem = os.path.splitext(os.path.basename(g))[0].lower()
    skus = sorted(glob.glob(glob.escape(d) + '/*.[sS][kK][uU][dD][eE][fF]'), key=lambda k: ('english' not in k.lower(), k.lower()))
    for sku in skus:
        for ln in open(sku, 'rb').read().decode('latin-1').splitlines():
            ln = ln.strip()
            if ln.lower().startswith('set-exe '):
                rel = ln[8:].strip().strip('"').replace('\\', '/'); real = os.path.join(d, rel)
                if not os.path.isfile(real):                                    # names differ in case on a Mac disk
                    real = d
                    for part in rel.split('/'):
                        m = [x for x in os.listdir(real) if x.lower() == part.lower()] if os.path.isdir(real) else []
                        if not m: real = None; break
                        real = os.path.join(real, m[0])
                if real and is_program(real): return real, ['-config', '%GAMEDIR%\\' + os.path.basename(sku)]   # a full path: the game reads it from its own folder otherwise
    raw = open(g, 'rb').read().lower(); best = None
    for f in glob.glob(glob.escape(d) + '/**/*', recursive=True):
        n = os.path.basename(f).lower(); x = os.path.splitext(n)[1]
        if x in ('.exe', '.dll', '.sys', '.ocx', '.ax', '.cpl', '.drv', '.asi', '.flt', '.mui', '.tlb', '.scr') or not os.path.isfile(f): continue
        if f.count(os.sep) - d.count(os.sep) > 3 or os.path.getsize(f) <= os.path.getsize(g) or not is_program(f): continue
        if os.path.splitext(n)[0] == stem or n.encode() in raw or n.encode('utf-16le') in raw:
            if not best or os.path.getsize(f) > os.path.getsize(best): best = f
    return (best, []) if best else None
pick = None
if os.path.isdir(src): out = src
else:
    try: unpack(src, out)
    except SystemExit: pass
    if not exes(out) and pe(src):   # a game's own program dropped by itself (not an installer or archive): its folder is the game
        f0 = os.path.dirname(os.path.abspath(src)); home = os.path.expanduser('~')
        if f0 in ('/', home) or f0 in [os.path.join(home, x) for x in ('Downloads', 'Desktop', 'Documents')]:
            sys.exit("drop the game's whole folder, not only its program")
        out, pick = f0, os.path.abspath(src)
e = exes(out)
if pick: e = [x for x in e if x[1] == pick] or [(0, pick, pe(pick))]
if not e: sys.exit('no Windows program found')
if '.bind' in sections(e[0][1]): sys.exit("the game's program is locked by Steam's DRM (SteamStub), which DAISY cannot rewrite")
_, g, b = e[0]; f = os.path.dirname(g); top = f; eng = ''; args = []; launcher = ''
if b == 32 and (lr := launched(g)):                  # the program the launcher runs; the launcher's folder stays the game's
    launcher = os.path.basename(g); g, args = lr
exe = os.path.relpath(g, f)
if f.replace('\\', '/').endswith('Binaries/Win64'): top = os.path.dirname(os.path.dirname(os.path.dirname(f))); eng = 'Unreal'
elif os.path.exists(f + '/UnityPlayer.dll'): eng = 'Unity IL2CPP' if os.path.exists(f + '/GameAssembly.dll') else 'Unity Mono (makes code while running: not supported)'
print(json.dumps(dict(folder=f, exe=exe, bits=b, top=top, engine=eng, args=','.join(args), launcher=launcher, anticheat=anticheat.found(top), offline=bool(anticheat.found(top)))))
