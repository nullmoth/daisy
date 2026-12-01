"""A small linker for 32-bit Windows COFF objects (clang -target i686-pc-windows-msvc -c): lays their sections out at
two fixed virtual addresses (code, data + bss) and applies DIR32 and REL32 relocations. The result is placed into the
game's exe as new sections (pe_sections.py), so the hook code lives at addresses known when DAISY converts the game."""
import struct
from collections import namedtuple

Linked = namedtuple('Linked', 'code data bss_size symbols')

SCN_CODE, SCN_UNINIT, SCN_EXEC = 0x20, 0x80, 0x20000000
SCN_LNK_INFO, SCN_LNK_REMOVE, SCN_LNK_COMDAT = 0x200, 0x800, 0x1000
REL_DIR32, REL_REL32, REL_ABSOLUTE = 0x06, 0x14, 0x00


class Obj:
    def __init__(self, path):
        b = self.b = open(path, 'rb').read()
        self.path = path
        mach, nsec, _, symptr, nsym, optsz, _ = struct.unpack_from('<HHIIIHH', b, 0)
        if mach != 0x14c: raise ValueError(f'{path}: not an i386 object')
        strtab = symptr + nsym * 18
        def cname(raw):
            if raw[:4] == b'\0\0\0\0':
                off = struct.unpack_from('<I', raw, 4)[0]; return b[strtab + off:b.index(b'\0', strtab + off)].decode()
            return raw.rstrip(b'\0').decode()
        self.sections = []
        for i in range(nsec):
            raw, vs, va, size, ptr, rptr, _, nrel, _, ch = struct.unpack_from('<8sIIIIIIHHI', b, 20 + optsz + 40 * i)
            name = raw.rstrip(b'\0').decode()
            if name.startswith('/'): name = b[strtab + int(name[1:]):b.index(b'\0', strtab + int(name[1:]))].decode()
            rels = [struct.unpack_from('<IIH', b, rptr + 10 * k) for k in range(nrel)]
            self.sections.append(dict(name=name, size=size, ptr=ptr, ch=ch, rels=rels,
                                      align=1 << (((ch >> 20) & 0xf) - 1) if (ch >> 20) & 0xf else 16))
        self.symbols, i = [], 0
        while i < nsym:
            raw = b[symptr + 18 * i:symptr + 18 * i + 8]
            value, secnum, typ, cls, naux = struct.unpack_from('<IhHBB', b, symptr + 18 * i + 8)
            self.symbols.append(dict(name=cname(raw), value=value, sec=secnum, cls=cls))
            self.symbols.extend([None] * naux); i += 1 + naux


def link(objs, code_va, data_va, externs):
    """Link the objects with code at code_va and data (then bss) at data_va. externs: symbol name -> address for
    anything the objects use but do not define. Raises KeyError(name) for an unresolved symbol."""
    objs = [Obj(p) for p in objs]
    keep = lambda s: not (s['ch'] & (SCN_LNK_INFO | SCN_LNK_REMOVE)) and not s['name'].startswith('.debug') and s['size']
    is_code = lambda s: bool(s['ch'] & (SCN_CODE | SCN_EXEC))
    # COMDAT sections (shared constants such as __real@3f800000) are kept once, by the name of their leader symbol
    comdat_seen = {}
    for oi, o in enumerate(objs):
        for si, s in enumerate(o.sections):
            s['skip'] = not keep(s)
            if s['ch'] & SCN_LNK_COMDAT and not s['skip']:
                leader = next((y['name'] for y in o.symbols if y and y['sec'] == si + 1 and y['cls'] == 2), None)
                if leader in comdat_seen: s['skip'] = True
                elif leader: comdat_seen[leader] = (oi, si)
    # layout: code, then initialised data, then bss
    addr = {}
    def place(start, pick):
        cur = start
        for oi, o in enumerate(objs):
            for si, s in enumerate(o.sections):
                if s['skip'] or not pick(s): continue
                a = max(s['align'], 4); cur = (cur + a - 1) & ~(a - 1)
                addr[(oi, si)] = cur; cur += s['size']
        return cur
    code_end = place(code_va, is_code)
    data_end = place(data_va, lambda s: not is_code(s) and not s['ch'] & SCN_UNINIT)
    bss_end = place(data_end, lambda s: not is_code(s) and s['ch'] & SCN_UNINIT)
    # symbols: externals are global; statics are found by name too (the hook functions stay static in upstream code)
    glob, local = dict(externs), {}
    for oi, o in enumerate(objs):
        for y in o.symbols:
            if not y or y['sec'] <= 0 or y['cls'] not in (2, 3): continue
            s = o.sections[y['sec'] - 1]
            if s['skip']:
                if s['ch'] & SCN_LNK_COMDAT and y['name'] in comdat_seen:
                    k = comdat_seen[y['name']]; glob.setdefault(y['name'], addr[k] + y['value'])
                continue
            v = addr[(oi, y['sec'] - 1)] + y['value']
            (glob if y['cls'] == 2 else local.setdefault(oi, {}))[y['name']] = v
    def resolve(oi, idx):
        y = objs[oi].symbols[idx]
        if y['sec'] == -1: return y['value']
        if y['sec'] > 0:
            s = objs[oi].sections[y['sec'] - 1]
            if not s['skip']: return addr[(oi, y['sec'] - 1)] + y['value']
        if y['cls'] == 3 and y['name'] in local.get(oi, {}): return local[oi][y['name']]
        if y['name'] in glob: return glob[y['name']]
        raise KeyError(y['name'])
    code = bytearray(code_end - code_va); data = bytearray(data_end - data_va)
    for oi, o in enumerate(objs):
        for si, s in enumerate(o.sections):
            if (oi, si) not in addr or s['ch'] & SCN_UNINIT: continue
            base = addr[(oi, si)]
            buf, off = (code, base - code_va) if is_code(s) else (data, base - data_va)
            buf[off:off + s['size']] = o.b[s['ptr']:s['ptr'] + s['size']]
            for r_va, r_sym, r_type in s['rels']:
                p = off + r_va; S = resolve(oi, r_sym); A = struct.unpack_from('<i', buf, p)[0]
                if r_type == REL_DIR32: struct.pack_into('<I', buf, p, (S + A) & 0xffffffff)
                elif r_type == REL_REL32: struct.pack_into('<I', buf, p, (S + A - (base + r_va + 4)) & 0xffffffff)
                elif r_type == REL_ABSOLUTE: pass
                else: raise ValueError(f'{o.path}: relocation type {r_type:#x} in {s["name"]}')
    syms = dict(glob)
    for oi in local:
        for n, v in local[oi].items(): syms.setdefault(n, v)
    for n in externs: syms.pop(n, None)
    return Linked(bytes(code), bytes(data), bss_end - data_end, syms)


def find(symbols, cname):
    """The address of a C function or variable by its source name, whatever the 32-bit Windows decoration
    (_name, _name@N for stdcall, @name@N for fastcall, name or name@N for thiscall), or None."""
    import re
    pat = re.compile(r'^[_@]?' + re.escape(cname) + r'(@\d+)?$')
    hits = [v for k, v in symbols.items() if pat.match(k)]
    return hits[0] if len(hits) == 1 else None
