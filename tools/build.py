# Rewrite a program's PE modules and link them with the runtime into one native macOS executable.
#   build.py <gamedir> <outdir> <exe> <dll> ...
#   build.py <gamedir> <outdir> <plugin.dll> --auto --plugin   a VST 2 plug-in DLL: the helper a converted plug-in's
#                                                              shim starts (runtime/plughost.c), with the window layer
#   --args a,b,...   arguments the program gets when the app is opened without any (what its own launcher passes)
#   --data <dir>     the program's folder in the app: system libraries DAISY carries (kit/sys/x86) that the program
#                    needs and does not ship are copied there, beside its own
# <exe> may sit in a sub-folder of <gamedir> (RetailExe/1.9/cnc3game.dat); <gamedir> stays the program's folder (cwd).
import os, re, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CC = ['clang', '-target', 'x86_64-apple-macos13']
SYS32 = os.path.join(HERE, 'sys', 'x86')   # Windows system libraries a game may use without shipping them (msvcr80, d3dx9_NN)

def find(gamedir, name):
    d = gamedir
    for part in name.replace('\\', '/').split('/')[:-1]:      # a program in a sub-folder; names differ in case on a Mac disk
        m = [f for f in os.listdir(d) if f.lower() == part.lower()]
        if not m: raise SystemExit(f'{name} not in {gamedir}')
        d = os.path.join(d, m[0])
    base = os.path.basename(name.replace('\\', '/'))
    for f in os.listdir(d):
        if f.lower() == base.lower(): return os.path.join(d, f)
    if os.path.isdir(SYS32):
        for f in os.listdir(SYS32):
            if f.lower() == base.lower(): return os.path.join(SYS32, f)
    raise SystemExit(f'{name} not in {gamedir}')

def prefix(name): return 'm_' + re.sub(r'[^a-z0-9]', '_', name.lower())

def one(job):
    path, pfx, base, out = job
    s = out + '.s'
    rw = os.path.join(HERE, 'pe2mac', 'rewrite.py')
    if os.path.exists(out + '.o') and os.path.exists(out + '.base') and open(out + '.base').read() == hex(base) \
            and os.path.getmtime(out + '.o') > max(os.path.getmtime(rw), os.path.getmtime(path)):
        return f'{os.path.basename(path)}: up to date'
    r = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'pe2mac', 'rewrite.py'), path, pfx, s, '--base', hex(base)],
                       capture_output=True, text=True)
    if r.returncode:
        if os.path.exists(out + '.o'): os.remove(out + '.o')   # a stale object from an older rewrite must not be linked
        return f'REWRITE FAILED {path}\n{r.stderr}'
    c = subprocess.run(CC + ['-c', s, '-o', out + '.o'], capture_output=True, text=True)
    if c.returncode:
        if os.path.exists(out + '.o'): os.remove(out + '.o')
        return f'ASSEMBLE FAILED {path}\n{c.stderr[:3000]}'
    open(out + '.base', 'w').write(hex(base))
    return r.stdout.strip()

def auto_modules(gamedir, exe):
    """The program's own libraries: those its modules import, and those named in a module's bytes (loaded by name while
    running). Returns (needed, optional): a library that is only named may fail to rewrite without stopping the build."""
    sys.path.insert(0, HERE); from pe2mac.rewrite import PE
    import struct
    idx = {f.lower(): os.path.join(gamedir, f) for f in os.listdir(gamedir) if f.lower().endswith(('.dll', '.exe'))}
    idx[exe.lower()] = find(gamedir, exe)
    ship = set(idx)
    if os.path.isdir(SYS32):                 # the game's own copy wins; DAISY's only fills in what it lacks
        for f in os.listdir(SYS32):
            if f.lower().endswith('.dll') and f.lower() not in idx: idx[f.lower()] = os.path.join(SYS32, f)
    def is32(p):
        b = open(p, 'rb').read(4096)
        try: return b[:2] == b'MZ' and struct.unpack_from('<H', b, struct.unpack_from('<I', b, 0x3c)[0] + 4)[0] == 0x14c
        except struct.error: return False
    def imports(p):
        pe = PE(p); out = []; rva = pe.dirs[1][0]
        while rva:
            _, _, _, nm, _ = struct.unpack_from('<IIIII', pe.b, pe.off(rva)); rva += 20
            if not nm: break
            out.append(pe.b[pe.off(nm):].split(b'\0')[0].decode('latin1').lower())
        return out
    need, opt, q = [], [], [exe.lower()]; seen = set(q)
    while q:
        k = q.pop(0); raw = open(idx[k], 'rb').read().lower()
        for d in imports(idx[k]):
            # the system msvcrt.dll is served by a versioned C runtime built in (runtime/loader.c crt_for_msvcrt);
            # with none shipped, DAISY's msvcr80
            if d == 'msvcrt.dll' and not seen & {'msvcr71.dll', 'msvcr80.dll', 'msvcr90.dll'} and 'msvcr71.dll' not in idx:
                d = 'msvcr80.dll'
            if d in idx and d not in seen and d != 'dbghelp.dll' and is32(idx[d]): seen.add(d); need.append(d); q.append(d)
        for d in sorted(ship):
            if d.endswith('.dll') and d not in seen and d != 'dbghelp.dll' and is32(idx[d]) and (d.encode() in raw or d.encode('utf-16le') in raw or d[:-4].encode() + b'\0' in raw):
                seen.add(d); opt.append(d); q.append(d)
    return need, opt

def os_imports(paths):
    """{dll: set(names)} the given modules import by name"""
    sys.path.insert(0, HERE); from pe2mac.rewrite import PE
    import struct
    out = {}
    for p in paths:
        pe = PE(p); rva = pe.dirs[1][0]
        while rva:
            oft, _, _, nm, ft = struct.unpack_from('<IIIII', pe.b, pe.off(rva)); rva += 20
            if not nm: break
            dll = pe.b[pe.off(nm):].split(b'\0')[0].decode('latin1').lower(); t = oft or ft
            while True:
                e = pe.u32(t); t += 4
                if not e: break
                if not e & 0x80000000: out.setdefault(dll, set()).add(pe.b[pe.off(e) + 2:].split(b'\0')[0].decode('latin1'))
    return out

def gui_mode(paths):
    """A program with a real window interface (common controls, common dialogs, or many window and drawing functions
    the classic game runtime does not have) is built with the full 32-bit window layer (runtime/gui32*.m). Games keep
    the classic runtime (runtime/user32.m). DAISY_GUI32=1/0 forces the choice."""
    f = os.environ.get('DAISY_GUI32')
    if f in ('0', '1'): return f == '1', 'forced by DAISY_GUI32'
    imp = os_imports(paths)
    if 'comctl32.dll' in imp or 'comdlg32.dll' in imp: return True, 'imports common controls or dialogs'
    rt = os.path.join(HERE, 'runtime'); have = set()
    for fn, dll in (('user32.m', 'user32'), ('client_misc.c', 'gdi32')):
        for m in re.finditer(r'^\s*(?:NATIVE|CDECL)\(' + dll + r', *([A-Za-z0-9_]+)', open(os.path.join(rt, fn)).read(), re.M): have.add((dll + '.dll', m.group(1)))
    lack = sorted(n for d in ('user32.dll', 'gdi32.dll') for n in imp.get(d, ()) if (d, n) not in have)
    if len(lack) >= 8: return True, f'{len(lack)} window or drawing functions the game runtime lacks'
    return False, (f'game runtime ({len(lack)} lacking: ' + ' '.join(lack) + ')') if lack else 'game runtime'

def sage_fps_exe(path, gamedir, datadir):
    """C&C 3 Tiberium Wars and Kane's Wrath (SAGE engine): the FPS patch in games/sage_fps (60 fps drawing, game logic
    unchanged) is baked into the exe. The loader builds the game's image from the exe in its folder when the game runs,
    so the baked exe must be that file: with --data it goes into the app's copy (the folder built from is left alone);
    without, the folder is DAISY's own copy and its exe is replaced, the original kept beside it as <exe>.orig (the
    input of later builds). Returns the file to rewrite. Any other program is left alone. DAISY_SAGE_FPS=off restores
    the original; 45|60|75|90 picks the rate (60)."""
    import shutil
    want = os.environ.get('DAISY_SAGE_FPS', '60')
    tool = os.path.join(HERE, 'games', 'sage_fps', 'sage_fps.py')
    target = os.path.join(datadir, os.path.relpath(path, gamedir)) if datadir else path
    orig = path + '.orig' if os.path.exists(path + '.orig') else None   # a folder DAISY baked before: start from the original
    if want == 'off' or not os.path.exists(tool):
        if datadir: shutil.copy2(orig or path, target)
        elif orig: os.replace(orig, path)
        return target
    os.makedirs(os.path.dirname(target), exist_ok=True)
    out = os.path.join(os.path.dirname(target), '.sage_fps.tmp')
    r = subprocess.run([sys.executable, '-I', '-B', tool, 'bake', orig or path, out, '--fps', want], capture_output=True, text=True)
    if r.returncode:
        if r.returncode != 2: print('sage_fps: not applied, the game keeps 30 fps:', (r.stderr or r.stdout).strip()[-600:])
        if datadir and orig: shutil.copy2(orig, target)
        elif orig: os.replace(orig, path)         # no longer bakes: the original comes back
        if os.path.exists(out): os.remove(out)
        return target
    print(r.stdout.strip())
    if os.path.exists(target) and open(target, 'rb').read() == open(out, 'rb').read():
        os.remove(out); return target            # unchanged: keep its time (the rewrite is cached by it)
    if not datadir and not orig: shutil.copy2(path, path + '.orig')
    os.replace(out, target)
    return target


def main():
    plugin = '--plugin' in sys.argv
    rest, args, datadir = [a for a in sys.argv[4:] if a != '--plugin'], [], None
    for opt in ('--args', '--data'):
        if opt in rest:
            i = rest.index(opt); v = rest[i + 1]; del rest[i:i + 2]
            if opt == '--args': args = [x for x in v.split(',') if x]
            else: datadir = v
    gamedir, outdir, exe, dlls = sys.argv[1], sys.argv[2], sys.argv[3], rest
    os.makedirs(outdir, exist_ok=True); optional = set()
    if dlls == ['--auto']:
        need, opt = auto_modules(gamedir, exe); dlls = need + opt; optional = {prefix(d) for d in opt}
        print('modules:', ' '.join(dlls))
    jobs, regs, base = [], [], 0x01000000
    for name in [exe] + dlls:
        path = find(gamedir, name)
        if name == exe and not plugin: path = sage_fps_exe(path, gamedir, datadir)
        import struct
        b = open(path, 'rb').read(4096); pe = struct.unpack_from('<I', b, 0x3c)[0]
        size = struct.unpack_from('<I', b, pe + 24 + 56)[0]
        if name == exe:
            mb = struct.unpack_from('<I', b, pe + 24 + 28)[0]
        else:
            mb = base; base = (base + size + 0xffff) & ~0xffff
        jobs.append((path, prefix(name), mb, os.path.join(outdir, prefix(name))))
        regs.append((os.path.basename(path), prefix(name), size))
    if base > 0x1f000000: raise SystemExit('modules do not fit below 0x1f000000')
    with ProcessPoolExecutor(max_workers=os.cpu_count() or 6) as ex:
        done = 0; tot = sum(os.path.getsize(j[0]) for j in jobs)
        for j, r in zip(jobs, ex.map(one, jobs)):
            print(r); done += os.path.getsize(j[0]); print('@P rewrite %.4f' % (done / tot), flush=True)
    bad = [j for j in jobs if not os.path.exists(j[3] + '.o')]
    if any(j[1] not in optional for j in bad): raise SystemExit('a needed module was not rewritten: ' + ' '.join(os.path.basename(j[0]) for j in bad if j[1] not in optional))
    for j in bad: print('left out (did not rewrite):', os.path.basename(j[0]))
    jobs = [j for j in jobs if j not in bad]; regs = [r for r in regs if r[1] not in {j[1] for j in bad}]
    import shutil
    for j in jobs:                           # DAISY's system libraries the program uses go beside its own files
        if os.path.dirname(j[0]) == SYS32:
            print('system library from DAISY:', os.path.basename(j[0]))
            if datadir: shutil.copy2(j[0], os.path.join(datadir, os.path.basename(j[0])))
    cq = lambda v: '"' + v.replace('\\', '\\\\').replace('"', '\\"') + '"'
    sub = os.path.dirname(exe.replace('\\', '/')).replace('/', '\\')
    with open(os.path.join(outdir, 'modules.c'), 'w') as f:
        f.write('#include "pe2.h"\n')
        for _, p, _s in regs: f.write(f'extern const pe2_moddesc {p}_mod;\n')
        f.write('const pe2_modreg pe2_modules[] = {\n')
        for n, p, sz in regs: f.write(f'    {{"{n}", &{p}_mod, {sz:#x}}},\n')
        f.write('    {0, 0, 0}};\n')
        f.write(f'const char *pe2_program_exe = "{os.path.basename(find(gamedir, exe))}";\n')
        # the program's sub-folder (Windows separators, "" for the game folder itself) and its default arguments
        f.write(f'const char *pe2_program_dir = {cq(sub)};\n')
        f.write('const char *pe2_program_args[] = {' + ''.join(cq(a) + ', ' for a in args) + '0};\n')
        if args: print('arguments:', ' '.join(args))
    rt = os.path.join(HERE, 'runtime')
    gui, why = gui_mode([j[0] for j in jobs])
    if plugin: gui, why = True, 'a plug-in (its editor is a window)'
    print('window layer:', 'full (32-bit GUI)' if gui else 'classic', '-', why)
    guifiles = {'gui32.m', 'gui32_font.m', 'w32glue.m'}
    srcs = [os.path.join(rt, f) for f in sorted(os.listdir(rt)) if f.endswith(('.c', '.s', '.m'))
            and (f not in guifiles if not gui else f != 'user32.m')]
    objs = [j[3] + '.o' for j in jobs]
    exe_out = os.path.join(outdir, os.path.splitext(os.path.basename(exe))[0].lower())
    cmd = CC + ['-O1', '-g', '-w'] + (['-DPE2_GUI32'] if gui else []) + (['-DPE2_PLUGIN'] if plugin else []) + ['-I', rt, f'-ffile-prefix-map={HERE}=.', f'-ffile-prefix-map={os.path.abspath(outdir)}=.', '-o', exe_out] + srcs + [os.path.join(outdir, 'modules.c')] + objs + \
          ['-Wl,-U,_pe2_layer_trace', '-Wl,-U,_pe2_present_surface',   # weak hooks of the 64-bit layer (w64/d9glue.m): absent here, so 0
           '-Wl,-pagezero_size,0x1000', '-Wl,-image_base,0xa0000000', '-Wl,-no_pie', '-Wl,-no_fixup_chains', '-Wl,-w',   # without -no_fixup_chains a newer linker ignores the load address
          
           '-framework', 'Cocoa', '-framework', 'Metal', '-framework', 'MetalFX', '-framework', 'QuartzCore', '-framework', 'Carbon', '-framework', 'CoreGraphics', '-framework', 'ImageIO', '-framework', 'CoreServices', '-framework', 'AudioToolbox', '-framework', 'Security'] + (['-framework', 'CoreText'] if gui else [])
    r = subprocess.run(cmd, capture_output=True, text=True)
    print('@P compile 1.0', flush=True); print(r.stderr[-4000:] if r.returncode else 'linked ' + exe_out)
    sys.exit(r.returncode)

if __name__ == '__main__':
    main()
